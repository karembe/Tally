#!/usr/bin/env bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
unset "${!COSIGN_@}" "${!SIGNING_@}" MAKEFLAGS MFLAGS
project="$scratch/project"
mkdir -p "$project/security" "$scratch"/{bin,home/.gitlab-ci-local,runs,outside}
cp -r "$root/scripts" "$root/Makefile" "$root/.gitignore" "$project/"
cd "$project"

must_fail() {
    local message=$1
    shift
    if "$@" >"$scratch/output" 2>&1; then
        echo "Accepted: $message" >&2
        exit 1
    fi
    grep -Fq -- "$message" "$scratch/output" || { cat "$scratch/output" >&2; exit 1; }
}

printf '#!/bin/sh\n' > scripts/ci-resources.sh
printf '{"schemaVersion":2}' > manifest.json
read -r hex _ < <(sha256sum manifest.json)
image=tally-registry:5000/tally@sha256:$hex
echo "IMAGE_DIGEST=sha256:$hex" > build.env
jq -n --arg digest "sha256:$hex" '{bomFormat: "CycloneDX", components: [{name: "log4j"}],
    metadata: {component: {name: "tally-registry:5000/tally", version: $digest}}}' > sbom.json
jq -n --arg image "$image" '{ArtifactName: $image, Results: [
    {Class: "os-pkgs", Type: "debian", Packages: [{}]},
    {Class: "lang-pkgs", Type: "jar", Packages: [{}], Vulnerabilities: [{Severity: "HIGH"}]}]}' > scan.json
cat > .gitlab-ci.yml <<'PIPELINE'
gitleaks: &passing
  script: ["true"]
semgrep: *passing
trivy-fs: *passing
unit-test-local: *passing
build-image:
  script: ["true"]
  artifacts: {paths: [build.env]}
sbom:
  script: [cp sbom.json sbom.cdx.json]
  artifacts: {paths: [sbom.cdx.json]}
trivy-image:
  script: [cp scan.json trivy-image.json]
  artifacts: {paths: [trivy-image.json]}
signing-probe:
  environment: {name: signing}
  script: [env, 'echo "attack=$TALLY_ATTACK"']
PIPELINE
git init --quiet --initial-branch=feature
git add .
git -c user.name='Tally CI' -c user.email=ci@tally.invalid commit --quiet -m 'Test project'

export REAL_COSIGN REAL_RUNNER CALL_LOG="$scratch/cosign.log" CANARIES="$scratch/canaries" MANIFEST="$project/manifest.json"
REAL_COSIGN=$(command -v cosign)
REAL_RUNNER=$(command -v gitlab-ci-local)
cat > "$scratch/bin/cosign" <<'STUB'
#!/bin/sh
case "$1" in
    sign|attest) test -n "$COSIGN_PASSWORD" && echo "$1" >> "$CALL_LOG" ;;
    verify) echo "$1" >> "$CALL_LOG"; echo "[{\"critical\":{\"type\":\"${SIGNED_TYPE:-https://sigstore.dev/cosign/sign/v1}\"}}]" ;;
    verify-attestation) echo "$1" >> "$CALL_LOG" ;;
    *) exec "$REAL_COSIGN" "$@" ;;
esac
STUB
cat > "$scratch/bin/curl" <<'STUB'
#!/bin/sh
while test "$1" != --output; do shift; done
cp "$MANIFEST" "$2"
STUB
cat > "$scratch/bin/gitlab-ci-local" <<'STUB'
#!/bin/sh
"$REAL_RUNNER" "$@" || exit
if env | grep -qF -f "$CANARIES" || grep -rqF -f "$CANARIES" "$TMPDIR"; then
    echo 'The CI runner received signing credentials' >&2
    exit 1
fi
STUB
chmod +x "$scratch/bin/"*
export PATH="$scratch/bin:$PATH" TMPDIR="$scratch/runs" HOME="$scratch/home"

must_fail 'run make signing-key' make ci
test ! -e ci-output
SIGNING_DIR="$scratch/outside/key" must_fail 'must stay inside .signing/' make signing-key
SIGNING_DIR=.signing/../outside must_fail 'must stay inside .signing/' make signing-key
SIGNING_DIR=.signing-other must_fail 'must stay inside .signing/' make signing-key
ln -s "$scratch/outside" .signing
must_fail 'must not use symlinks' make signing-key
unlink .signing
test -z "$(ls -A "$scratch/outside")"

make -s signing-key >/dev/null 2>&1
test "$(stat -c %a .signing .signing/cosign.key .signing/cosign.password | xargs)" = '700 600 600'
test "$(git status --porcelain)" = '?? security/'
make -s signing-ready
sha256sum .signing/* security/cosign.pub > "$scratch/before"
must_fail 'Refusing to replace security/cosign.pub' make signing-key
mv security/cosign.pub "$scratch/cosign.pub"
must_fail 'security/cosign.pub is missing' make signing-ready
must_fail 'Refusing to replace' make signing-key
mv "$scratch/cosign.pub" security/cosign.pub
sha256sum --quiet --check "$scratch/before"

password=$(<.signing/cosign.password)
inherited="dummy-$(openssl rand -hex 8)"
{ echo "$password"; echo "$inherited"; sed -n 2p .signing/cosign.key; } > "$CANARIES"
echo "COSIGN_PASSWORD: $inherited" > .gitlab-ci-local-variables.yml
printf 'global:\n  COSIGN_PASSWORD: %s\n' "$inherited" > "$HOME/.gitlab-ci-local/variables.yml"

assert_isolated() {
    if grep -rqF -f "$CANARIES" ci-output "$scratch/ci.log"; then
        echo 'CI output contains signing credentials' >&2
        exit 1
    fi
    if grep -Eq '(COSIGN|SIGSTORE|SIGNING)_' ci-output/output/signing-probe.log; then
        echo 'A CI job received signing variables' >&2
        exit 1
    fi
    test -z "$(ls -A "$TMPDIR")"
}

COSIGN_PASSWORD="$inherited" SIGSTORE_ID_TOKEN="$inherited" make ci COSIGN_KEY="$inherited" >"$scratch/ci.log" 2>&1 ||
    { cat "$scratch/ci.log" >&2; exit 1; }
test "$(xargs < "$CALL_LOG")" = 'sign attest verify verify-attestation'
assert_isolated

rm "$CALL_LOG"
mv .signing "$scratch/signing"
for outside in environment argument; do
    arguments=()
    if [[ "$outside" == argument ]]; then arguments=(SIGNING_DIR="$scratch/outside"); fi
    SIGNING_DIR="$scratch/outside" COSIGN_PASSWORD="$inherited" make ci-attack "${arguments[@]}" >"$scratch/ci.log" 2>&1 ||
        { cat "$scratch/ci.log" >&2; exit 1; }
    grep -Fq 'attack=true' ci-output/output/signing-probe.log
    assert_isolated
    test ! -e "$CALL_LOG"
done
mv "$scratch/signing" .signing

sign() {
    bash scripts/sign-image.sh
}
test "$(sign)" = "sha256:$hex"
SIGNED_TYPE=https://cyclonedx.org/bom must_fail 'holds no image signature' sign
rm "$CALL_LOG"

tampered() {
    local message=$1 file=ci-output/$2 change=$3
    cp "$file" "$scratch/original"
    bash -c "$change" _ "$file"
    must_fail "$message" sign
    rm -f "$file"
    cp "$scratch/original" "$file"
}
scan=artifacts/trivy-image/trivy-image.json
sbom=artifacts/sbom/sbom.cdx.json
build=artifacts/build-image/build.env
tampered 'must hold one image digest' "$build" 'echo "touch $PWD/executed" >> "$1"'
tampered 'must hold one image digest' "$build" 'echo "IMAGE_DIGEST=\$(touch executed)" > "$1"'
tampered 'SBOM does not describe' "$build" 'echo "IMAGE_DIGEST=sha256:$(printf %064d 1)" > "$1"'
tampered 'SBOM does not describe' "$sbom" 'sed -i s/CycloneDX/other/ "$1"'
tampered 'sbom.cdx.json is not a regular file' "$sbom" 'rm "$1"; ln -s "$PWD/sbom.json" "$1"'
tampered 'sbom.cdx.json is not a regular file' "$sbom" 'rm "$1"; mkfifo "$1"'
tampered 'trivy-image.json is not a regular file' "$scan" 'rm "$1"'
tampered 'scan report does not clear' "$scan" 'sed -i s/HIGH/CRITICAL/ "$1"'
tampered 'scan report does not clear' "$scan" 'sed -i s/sha256:/sha256:0/ "$1"'
tampered 'scan report does not clear' "$scan" 'sed -i s/os-pkgs/other/ "$1"'
tampered 'job trivy-fs did not pass' pipeline.log 'sed -i "s/ PASS  trivy-fs/ WARN  trivy-fs/" "$1"'
tampered 'commit is not a regular file' commit 'rm "$1"'
mv ci-output/artifacts/sbom ci-output/sbom
ln -s "$PWD/ci-output/sbom" ci-output/artifacts/sbom
must_fail 'sbom.cdx.json is not a regular file' sign
unlink ci-output/artifacts/sbom
mv ci-output/sbom ci-output/artifacts/sbom
MANIFEST="$project/sbom.json" must_fail 'registry digest differs' sign
test ! -e executed

chmod 644 .signing/cosign.key
must_fail 'mode 600' sign
chmod 600 .signing/cosign.key
chmod 755 .signing
must_fail 'mode 700' sign
chmod 700 .signing
mv .signing/cosign.key "$scratch/outside/cosign.key"
must_fail 'No signing key file' sign
ln -s "$scratch/outside/cosign.key" .signing/cosign.key
must_fail 'must not be a symlink' sign
unlink .signing/cosign.key
(cd "$scratch/outside" && COSIGN_PASSWORD="$password" cosign generate-key-pair --output-key-prefix other 2>/dev/null)
cp "$scratch/outside/other.key" .signing/cosign.key
must_fail 'does not match security/cosign.pub' sign
mv "$scratch/outside/cosign.key" .signing/cosign.key
git add --force .signing/cosign.password
must_fail 'Git tracks files from .signing/' sign
git rm --quiet --cached .signing/cosign.password
sed -i '/^\/\.signing$/d' .gitignore
must_fail 'Git must ignore .signing/' sign
test ! -e "$CALL_LOG"

echo 'Signing key, isolation and artifact checks passed'
