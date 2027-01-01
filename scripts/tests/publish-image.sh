#!/usr/bin/env bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
unset CI_BRANCH TALLY_ATTACK MAKEFLAGS MFLAGS
export REGISTRY="$scratch/registry" LC_ALL=C
project="$scratch/project"
values=ci-output/deploy/helm/tally/values-image.yaml
mkdir -p "$project" "$REGISTRY" "$scratch/bin"
cp -r "$root/scripts" "$root/Makefile" "$root/.gitignore" "$project/"
cd "$project"

printf '#!/bin/sh\n' | tee scripts/ci-resources.sh > scripts/signing-key.sh
cat > scripts/sign-image.sh <<'STUB'
test "${FAILURE:-}" != verification || { echo 'verification failed' >&2; exit 1; }
echo "$DIGEST"
STUB
cat > "$scratch/bin/gitlab-ci-local" <<'STUB'
#!/bin/sh
git symbolic-ref HEAD > "$REGISTRY/../branch"
mkdir -p .gitlab-ci-local/artifacts/build-image
echo 'CI_BRANCH=main' > .gitlab-ci-local/artifacts/build-image/build.env
test "${FAILURE:-}" != gate
STUB
cat > "$scratch/bin/curl" <<'STUB'
#!/bin/bash
for url; do :; done
stored="$REGISTRY/${url##*/}"
upload= output=
while (( $# )); do
    case "$1" in
        --upload-file) upload=$2 ;;
        --output) output=$2 ;;
    esac
    shift
done
if [[ -n "$upload" ]]; then
    [[ "${FAILURE:-}" == push ]] || cp "$upload" "$stored"
else
    cp "$stored" "$output"
fi
STUB
chmod +x "$scratch/bin/"*
export PATH="$scratch/bin:$PATH"

echo '{"mediaType":"application/vnd.oci.image.manifest.v1+json"}' > "$scratch/manifest"
read -r hex _ < <(sha256sum "$scratch/manifest")
export DIGEST="sha256:$hex"
cp "$scratch/manifest" "$REGISTRY/$DIGEST"

git init --quiet --initial-branch=topic
git add .
git -c user.name='Tally CI' -c user.email=ci@tally.invalid commit --quiet -m 'Test project'
echo draft > draft.txt

source_state() {
    git symbolic-ref --quiet HEAD || echo detached
    git rev-parse HEAD
    git for-each-ref
    git status --porcelain=v1
}

run_ci() {
    local expected=$1 status=0
    shift
    echo old > "$REGISTRY/main"
    source_state > "$scratch/before"
    env "$@" make ci > "$scratch/output" 2>&1 || status=$?
    source_state | diff "$scratch/before" -
    if [[ "$expected" == passes && "$status" != 0 ]] || [[ "$expected" == fails && "$status" == 0 ]]; then
        cat "$scratch/output" >&2
        echo "make ci exited with $status for: $*" >&2
        exit 1
    fi
}

ran_as() {
    test "$(<"$scratch/branch")" = "refs/heads/$1"
}

published() {
    cmp "$scratch/manifest" "$REGISTRY/main"
    test "$(helm template tally "$root/deploy/helm/tally" -f "$values" |
        grep -Fc "image: localhost:5000/tally@$DIGEST")" = 2
}

not_published() {
    test "$(<"$REGISTRY/main")" = old
    test ! -e "$values"
}

run_ci passes CI_BRANCH=main
ran_as main
published

for branch in feature-x topic/child main/child refs/heads/main Main; do
    run_ci passes CI_BRANCH="$branch"
    ran_as "$branch"
    not_published
done
run_ci passes
ran_as topic
not_published
run_ci passes CI_BRANCH=main TALLY_ATTACK=true
not_published

for failure in gate verification push; do
    run_ci fails CI_BRANCH=main FAILURE="$failure"
    not_published
done
grep -Fq 'the main tag points to another image' "$scratch/output"
run_ci fails CI_BRANCH=main DIGEST=latest
not_published
run_ci fails CI_BRANCH=main DIGEST="sha256:$(printf %064d 1)"
not_published
run_ci fails CI_BRANCH='bad..name'
grep -Fq 'Invalid CI branch' "$scratch/output"
not_published

git checkout --quiet --detach
run_ci passes
ran_as tally-snapshot
not_published
git checkout --quiet -b main
run_ci passes
ran_as main
published

echo old > "$REGISTRY/main"
make -n ci >/dev/null
test "$(<"$REGISTRY/main")" = old

echo 'Branch selection, publishing and Helm rendering checks passed'
