#!/usr/bin/env bash
set -euo pipefail
unset "${!COSIGN_@}" "${!SIGSTORE_@}" "${!SIGNING_@}" MAKEFLAGS MFLAGS MAKEOVERRIDES

root=$(git rev-parse --show-toplevel)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

output="$root/ci-output"
if [[ -L "$output" ]]; then
    echo 'ci-output must be a local directory' >&2
    exit 1
fi
mkdir -p -- "$output"
rm -rf -- "$output/artifacts" "$output/output" "$output/pipeline.log" "$output/commit" "$output/deploy"

snapshot="$scratch/snapshot"
bash "$root/scripts/ci-snapshot.sh" "$snapshot"
commit=$(git -C "$snapshot" rev-parse HEAD)

status=0
(
    cd "$snapshot"
    gitlab-ci-local --no-umask --shell-executor-no-image --shell-isolation \
        --home "$scratch" --state-dir .gitlab-ci-local --no-artifacts-to-source \
        --variable TALLY_LOCAL_CI=true --variable "DOCKER_CONTEXT=${DOCKER_CONTEXT:-default}" "$@"
) | tee -- "$output/pipeline.log" || status=$?

for directory in artifacts output; do
    if [[ -d "$snapshot/.gitlab-ci-local/$directory" ]]; then
        cp -a -- "$snapshot/.gitlab-ci-local/$directory" "$output/" || {
            echo "Could not export CI $directory" >&2
            if [[ "$status" == 0 ]]; then status=1; fi
        }
    fi
done
if [[ "$status" == 0 ]]; then
    printf '%s\n' "$commit" > "$output/commit"
fi
exit "$status"
