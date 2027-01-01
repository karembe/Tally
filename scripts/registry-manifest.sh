#!/usr/bin/env bash
set -euo pipefail

action=${1:-}
reference=${2:?manifest tag or digest required}
file=${3:?manifest file required}
url="http://localhost:5000/v2/tally/manifests/$reference"
options=(--noproxy '*' --fail --silent --show-error --max-time 20)

case "$action" in
    get)
        curl "${options[@]}" \
            --header 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json' \
            --header 'Accept: application/vnd.docker.distribution.manifest.v2+json' \
            --output "$file" "$url"
        digest=$(sha256sum < "$file")
        echo "sha256:${digest%% *}"
        ;;
    put)
        type=$(jq -er .mediaType "$file")
        curl "${options[@]}" --header "Content-Type: $type" --upload-file "$file" --output /dev/null "$url"
        ;;
    *)
        echo 'Usage: registry-manifest.sh get|put REFERENCE FILE' >&2
        exit 2
        ;;
esac
