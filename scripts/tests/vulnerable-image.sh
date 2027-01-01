#!/usr/bin/env bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
output=$(mktemp)
trap 'rm -f "$output"' EXIT
trivy_image=$(awk '/name: aquasec\/trivy:/ {print $2; exit}' "$root/.gitlab-ci.yml")
alpine_image=$(awk '/^  image: alpine:/ {print $2}' "$root/.gitlab-ci.yml")
vulnerable_image=ghcr.io/christophetd/log4shell-vulnerable-app@sha256:6f88430688108e512f7405ac3c73d47f5c370780b94182854ea2cddc6bd59929
empty_image=hello-world@sha256:8c1bdbe92e92a6c632bd8ece95b3547a40c7607df1e44fd91f649a030a4abdd1

must_reject() {
    local image=$1
    shift
    if docker run --rm --name tally-image-check --label project=tally --entrypoint sh --workdir /work \
        --volume "$root/scripts:/work/scripts:ro" --volume "$root/security:/work/security:ro" \
        --volume tally-ci-cache:/tally-ci-cache --env TRIVY_CACHE_DIR=/tally-ci-cache/trivy \
        --env TRIVY_CACHE_BACKEND=fs --env TRIVY_TIMEOUT=3h --env TRIVY_NO_PROGRESS=true \
        "$trivy_image" scripts/trivy-image.sh "$image" >"$output" 2>&1; then
        echo "Image scan accepted $image" >&2
        exit 1
    fi
    local expected
    for expected in "$@"; do
        grep -Fq "$expected" "$output" || { tail -n 20 "$output" >&2; exit 1; }
    done
}

must_reject "$vulnerable_image" 'CRITICAL CVE-2021-44228' 'Image has critical vulnerabilities'
must_reject "$empty_image" 'found no OS packages'
must_reject "$alpine_image" 'found no Java packages'
echo 'Image scan rejects Log4Shell and empty inventories'
