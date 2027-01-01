#!/bin/sh
set -eu

image=${1:?image digest reference required}
rm -f sbom.cdx.json
if ! printf '%s\n' "$image" | grep -Eq '^[^@]+@sha256:[0-9a-f]{64}$'; then
    echo 'SBOM needs an image digest reference' >&2
    exit 1
fi
case "$image" in
    tally-registry:5000/*) export SYFT_REGISTRY_INSECURE_USE_HTTP=true ;;
esac

PATH="$PATH:/" SYFT_CHECK_FOR_APP_UPDATE=false syft scan "registry:$image" --output cyclonedx-json=sbom.cdx.json
for inventory in pkg:deb/ pkg:maven/; do
    if ! grep -Fq "\"purl\":\"$inventory" sbom.cdx.json; then
        echo "SBOM has no $inventory packages" >&2
        exit 1
    fi
done
echo "SBOM written for $image"
