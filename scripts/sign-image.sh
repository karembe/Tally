#!/usr/bin/env bash
set -euo pipefail
umask 077

root=$(cd "$(dirname "$0")/.." && pwd -P)
cd "$root"
unset "${!COSIGN_@}" "${!SIGSTORE_@}"
required_jobs=(gitleaks semgrep trivy-fs unit-test-local build-image sbom trivy-image)

fail() {
    echo "Image not trusted: $1" >&2
    exit 1
}

signing_dir=$(bash scripts/signing-key.sh check)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

take_file() {
    local file="$root/ci-output/$1"
    [[ -f "$file" && $(realpath -e -- "$file") == "$file" ]] || fail "$1 is not a regular file"
    cp -- "$file" "$scratch/${1##*/}"
}

take_file commit
take_file pipeline.log
take_file artifacts/build-image/build.env
take_file artifacts/sbom/sbom.cdx.json
take_file artifacts/trivy-image/trivy-image.json

for job in "${required_jobs[@]}"; do
    grep -Eq "^ PASS  $job *\$" "$scratch/pipeline.log" || fail "job $job did not pass"
done

commit=$(<"$scratch/commit")
[[ "$commit" =~ ^[0-9a-f]{40}$ ]] || fail 'the pipeline commit is invalid'
build=$(<"$scratch/build.env")
[[ "$build" =~ ^IMAGE_DIGEST=(sha256:[0-9a-f]{64})$ ]] || fail 'build.env must hold one image digest'
digest=${BASH_REMATCH[1]}

jq -se --arg digest "$digest" 'length == 1 and (.[0]
    | .bomFormat == "CycloneDX"
    and .metadata.component.name == "tally-registry:5000/tally"
    and .metadata.component.version == $digest
    and (.components | length) > 0)' "$scratch/sbom.cdx.json" >/dev/null ||
    fail 'the SBOM does not describe the built image'
jq -se --arg image "tally-registry:5000/tally@$digest" 'length == 1 and (.[0]
    | .ArtifactName == $image
    and any(.Results[]; .Class == "os-pkgs" and (.Packages | length) > 0)
    and any(.Results[]; .Type == "jar" and (.Packages | length) > 0)
    and all(.Results[].Vulnerabilities[]?; .Severity != "CRITICAL"))' "$scratch/trivy-image.json" >/dev/null ||
    fail 'the scan report does not clear the built image'

curl --noproxy '*' --fail --silent --show-error --max-time 20 \
    --header 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json' \
    --header 'Accept: application/vnd.docker.distribution.manifest.v2+json' \
    --output "$scratch/manifest" "http://localhost:5000/v2/tally/manifests/$commit" ||
    fail 'the registry has no image for this commit'
pushed=$(sha256sum < "$scratch/manifest")
[[ "sha256:${pushed%% *}" == "$digest" ]] || fail 'the registry digest differs from the built image'

image="localhost:5000/tally@$digest"
key=(--key "$signing_dir/cosign.key" --signing-config "$scratch/offline.json")
trust=(--key security/cosign.pub --insecure-ignore-tlog=true)
password=$(<"$signing_dir/cosign.password")
cosign signing-config create --out "$scratch/offline.json"
COSIGN_PASSWORD="$password" cosign sign "${key[@]}" "$image"
COSIGN_PASSWORD="$password" cosign attest "${key[@]}" --type cyclonedx --predicate "$scratch/sbom.cdx.json" "$image"
cosign verify "${trust[@]}" "$image" |
    jq -e 'any(.[]; .critical.type == "https://sigstore.dev/cosign/sign/v1")' >/dev/null ||
    fail 'the registry holds no image signature from this key'
cosign verify-attestation "${trust[@]}" --type cyclonedx "$image" >/dev/null
echo "Signed and verified $image"
