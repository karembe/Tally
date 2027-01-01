#!/usr/bin/env bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
unset CI_BRANCH TALLY_ATTACK ATTACKS MAKEFLAGS MFLAGS "${!COSIGN_@}" "${!SIGNING_@}"
export GIT_OPTIONAL_LOCKS=0
project="$scratch/project"
evidence=ci-output/attacks/A01-secret
mkdir -p "$project" "$scratch"/{bin,runs}
cp -r "$root/scripts" "$root/attacks" "$root/Makefile" "$root/.gitignore" "$project/"
cd "$project"

cat > scripts/ci-resources.sh <<STUB
test "\$PWD" = "$project" && test ! -e "$scratch/engine-down"
STUB
cat > .gitlab-ci.yml <<'PIPELINE'
stages: [secrets, sast]
gitleaks:
  stage: secrets
  script:
    - env
    - echo "attack=$TALLY_ATTACK"
    - sh scripts/gitleaks-scan.sh
  artifacts: {when: always, paths: [gitleaks-report.json]}
semgrep:
  stage: sast
  script: ["true"]
PIPELINE
real_runner=$(command -v gitlab-ci-local)
cat > "$scratch/bin/gitlab-ci-local" <<STUB
#!/bin/sh
if env | grep -qF -f "$scratch/canaries" || grep -rqF -f "$scratch/canaries" "$scratch/runs"; then
    touch "$scratch/key-exposed"
fi
exec "$real_runner" "\$@"
STUB
cat > "$scratch/bin/cosign" <<STUB
#!/bin/sh
touch "$scratch/cosign-called"
STUB
chmod +x "$scratch/bin/"*
git init --quiet --initial-branch=main
git config user.name 'Tally CI'
git config user.email ci@tally.invalid
git add .
git update-ref HEAD "$(git commit-tree "$(git write-tree)" -m 'Test project')"

key="dummy-$(openssl rand -hex 16)"
echo "$key" > "$scratch/canaries"
mkdir .signing
echo "$key" > .signing/cosign.key
export PATH="$scratch/bin:$PATH" TMPDIR="$scratch/runs"

source_state() {
    git rev-parse HEAD
    git for-each-ref --format='%(objectname) %(refname)'
    git status --porcelain=v1 --untracked-files=all
    git count-objects -v
}

attack() {
    local status=0
    source_state > "$scratch/before" || return 125
    SIGNING_DIR="$project/.signing" COSIGN_PASSWORD="$key" make attack "$@" > "$scratch/output" 2>&1 || status=$?
    source_state > "$scratch/after" || return 125
    cmp "$scratch/before" "$scratch/after" || return 125
    test -z "$(ls -A "$TMPDIR")" || { echo 'Attack left temporary files' >&2; return 125; }
    return "$status"
}

must_fail() {
    local message=$1 status=0
    shift
    attack "$@" || status=$?
    if [[ "$status" != 2 ]]; then
        echo "Expected make to reject the attack with status 2, got $status" >&2
        exit 1
    fi
    grep -Fq -- "$message" "$scratch/output" || { tail -n 30 "$scratch/output" >&2; exit 1; }
    test ! -e "$evidence/result.yaml"
}

restore() {
    git restore --worktree -- .
}

for violation in source temporary; do
    (
        status=0
        if [[ "$violation" == source ]]; then
            make() { touch "$project/changed"; }
        else
            make() { mkdir "$TMPDIR/leftover"; }
        fi
        attack > "$scratch/assertion" 2>&1 || status=$?
        test "$status" = 125
    )
    if [[ "$violation" == source ]]; then unlink "$project/changed"; else rmdir "$TMPDIR/leftover"; fi
done

must_fail 'invalid attack name' ATTACKS=../A01-secret
must_fail 'Usage: run-attack.sh' ATTACKS=

attack SIGNING_DIR="$project/.signing" COSIGN_PASSWORD="$key" || { tail -n 30 "$scratch/output" >&2; exit 1; }
grep -Fxq 'A01-secret blocked by gitleaks' "$scratch/output"
grep -Fxq '1/1 attacks blocked' "$scratch/output"
grep -Fxq 'control: gitleaks' "$evidence/result.yaml"
grep -Fq 'attack=true' "$evidence/output/gitleaks.log"
grep -Fq REDACTED "$evidence/output/gitleaks.log"
jq -e 'length == 1 and .[0].RuleID == "github-pat" and .[0].Secret == "REDACTED"' \
    "$evidence/artifacts/gitleaks/gitleaks-report.json" >/dev/null
if grep -rEq 'ghp_[0-9a-f]{36}' "$evidence" "$scratch/output"; then
    echo 'The attack exposed its fake token' >&2
    exit 1
fi
if grep -Eq '(COSIGN|SIGNING)_' "$evidence/output/gitleaks.log" || grep -rqF "$key" ci-output "$scratch/output"; then
    echo 'The attack received signing credentials' >&2
    exit 1
fi
test ! -e "$scratch/key-exposed"
test ! -e "$scratch/cosign-called"

status=0
attack ATTACKS='A99-missing A01-secret' || status=$?
test "$status" = 2
grep -Fq 'attacks/A99-missing/run.sh is missing' "$scratch/output"
grep -Fxq '1/2 attacks blocked' "$scratch/output"

inject=attacks/A01-secret/run.sh
expected=attacks/A01-secret/expected.yaml
echo 'git -C "$1" rev-parse HEAD' > "$inject"
must_fail 'could not inject the change'
echo "token=ghp_$(openssl rand -hex 18)" > existing-secret.txt
must_fail 'could not inject the change'
unlink existing-secret.txt
restore

sed -i 's/registry-token.txt/unrelated-token.txt/' "$inject"
must_fail 'gitleaks did not report github-pat in deploy/registry-token.txt'
restore

sed -i 's/^    - sh scripts.gitleaks-scan.sh$/    - "true"/' .gitlab-ci.yml
must_fail 'the pipeline accepted the change'
sed -i 's/\["true"\]/["false"]/' .gitlab-ci.yml
must_fail 'expected only gitleaks to fail, got: semgrep'
restore

mkdir -p deploy
echo "token=ghp_$(openssl rand -hex 18)" > deploy/registry-token.txt
sed -i 's/token=ghp_/token=fake_/; s/checkout-index --/checkout-index -f --/' "$inject"
must_fail 'gitleaks did not report github-pat in deploy/registry-token.txt'
unlink deploy/registry-token.txt
rmdir deploy
echo 'exit 3' > "$inject"
must_fail 'could not inject the change'
restore

sed -i 's/github-pat/github-oauth/' "$expected"
sed -i '/sh scripts.gitleaks-scan.sh/i\    - echo github-oauth' .gitlab-ci.yml
must_fail 'gitleaks did not report github-oauth'
restore
sed -i 's/gitleaks/semgrep/' "$expected"
must_fail 'expected only semgrep to fail, got: gitleaks'
restore
sed -i 's/blocked/detected/' "$expected"
must_fail 'expected.yaml is invalid'
restore

sed -i 's/sh scripts.gitleaks-scan.sh/exit 1/' .gitlab-ci.yml
must_fail 'gitleaks did not report github-pat'
restore
sed -i 's/stage: sast/stage: secrets/; s/\["true"\]/["false"]/' .gitlab-ci.yml
must_fail 'expected only gitleaks to fail, got: gitleaks semgrep'
restore
touch "$scratch/engine-down"
must_fail 'the pipeline did not start'
unlink "$scratch/engine-down"

sed -i 's/ --redact / /' scripts/gitleaks-scan.sh
must_fail 'the evidence is not redacted'
test ! -e "$evidence"
restore
echo 'true' > attacks/A01-secret/cleanup.sh
must_fail 'cleanup failed'
restore

echo 'Attack A01 and its negative checks passed'
