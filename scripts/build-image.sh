#!/bin/sh
set -eu

rm -f build.env
: "${BUILDKIT_HOST:?Set BUILDKIT_HOST to the rootless builder endpoint}"
: "${TALLY_REGISTRY:?Set TALLY_REGISTRY to the image registry}"
: "${CI_COMMIT_SHA:?CI_COMMIT_SHA is required}"
case "$TALLY_REGISTRY" in
    *[!a-zA-Z0-9.:-]*) echo 'Invalid TALLY_REGISTRY' >&2; exit 1 ;;
esac
case "$CI_COMMIT_SHA" in
    *[!0-9a-f]*) echo 'Invalid CI_COMMIT_SHA' >&2; exit 1 ;;
esac

metadata=$(mktemp)
trap 'rm -f "$metadata"' EXIT
output="type=image,name=$TALLY_REGISTRY/tally:$CI_COMMIT_SHA,push=true"
if [ "$TALLY_REGISTRY" = tally-registry:5000 ]; then
    output="$output,registry.insecure=true"
fi

buildctl build --frontend dockerfile.v0 \
    --local context=app --local dockerfile=app \
    --output "$output" --metadata-file "$metadata"

digest=$(sed -n 's/^[[:blank:]]*"containerimage.digest":[[:blank:]]*"\([^"]*\)"[,]\{0,1\}[[:blank:]]*$/\1/p' "$metadata")
hex=${digest#sha256:}
case "$hex" in
    *[!0-9a-f]*) hex= ;;
esac
if [ "$digest" = "$hex" ] || [ "${#hex}" -ne 64 ]; then
    echo 'BuildKit metadata did not contain a valid SHA-256 image digest' >&2
    exit 1
fi
printf 'IMAGE_DIGEST=%s\n' "$digest" > build.env
