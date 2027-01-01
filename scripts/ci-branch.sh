#!/usr/bin/env bash
set -euo pipefail

if [[ -n "${CI_BRANCH:-}" ]]; then
    ref=refs/heads/$CI_BRANCH
else
    ref=$(git symbolic-ref --quiet HEAD || test "$?" -eq 1)
    ref=${ref:-refs/heads/tally-snapshot}
fi
git check-ref-format "$ref" || {
    echo "Invalid CI branch: ${CI_BRANCH:-$ref}" >&2
    exit 1
}
printf '%s\n' "${ref#refs/heads/}"
