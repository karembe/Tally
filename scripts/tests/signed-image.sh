#!/usr/bin/env bash
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

build=$(<ci-output/artifacts/build-image/build.env)
image="localhost:5000/tally@${build#IMAGE_DIGEST=}"
COSIGN_PASSWORD=test cosign generate-key-pair --output-key-prefix "$scratch/other" 2>/dev/null

cosign verify --key security/cosign.pub --insecure-ignore-tlog=true "$image" |
    jq -e 'any(.[]; .critical.type == "https://sigstore.dev/cosign/sign/v1")' >/dev/null
cosign verify-attestation --key security/cosign.pub --insecure-ignore-tlog=true --type cyclonedx "$image" |
    jq -r '.payload | @base64d | fromjson | .predicate | @json' > "$scratch/attested"
jq -c . ci-output/artifacts/sbom/sbom.cdx.json > "$scratch/sbom"
jq -se '.[0] as $sbom | any(.[1:][]; . == $sbom)' "$scratch/sbom" "$scratch/attested" >/dev/null ||
    { echo 'No attestation holds the scanned SBOM' >&2; exit 1; }

for command in 'verify' 'verify-attestation --type cyclonedx'; do
    if cosign $command --key "$scratch/other.pub" --insecure-ignore-tlog=true "$image" >"$scratch/output" 2>&1; then
        echo "cosign $command accepted another key" >&2
        exit 1
    fi
    grep -Eiq 'no matching|invalid signature|failed to verify' "$scratch/output" || { cat "$scratch/output" >&2; exit 1; }
done
echo "Only security/cosign.pub verifies $image"
