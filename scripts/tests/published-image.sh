#!/usr/bin/env bash
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
scratch=$(mktemp -d)
previous=

main_digest() {
    bash scripts/registry-manifest.sh get main "$1" 2>/dev/null || true
}

restore() {
    if [[ -n "$previous" ]]; then
        bash scripts/registry-manifest.sh put main "$scratch/previous"
    fi
    rm -rf -- "$scratch"
}

source_state() {
    git symbolic-ref HEAD || true
    git rev-parse HEAD
    git status --porcelain=v1 --untracked-files=all
}

previous=$(main_digest "$scratch/previous")
trap restore EXIT
source_state > "$scratch/before"

make --no-print-directory ci CI_BRANCH=feature-x
test "$(main_digest "$scratch/current")" = "$previous" || { echo 'feature-x changed tally:main' >&2; exit 1; }
test ! -e ci-output/deploy

make --no-print-directory ci CI_BRANCH=main
build=$(<ci-output/artifacts/build-image/build.env)
digest=${build#IMAGE_DIGEST=}
test "$(main_digest "$scratch/current")" = "$digest" || { echo 'tally:main is not the built image' >&2; exit 1; }
helm template tally deploy/helm/tally -f ci-output/deploy/helm/tally/values-image.yaml > "$scratch/rendered"
test "$(grep -Fc "image: localhost:5000/tally@$digest" "$scratch/rendered")" = 2

source_state | diff "$scratch/before" -
echo "Only main published $digest"
