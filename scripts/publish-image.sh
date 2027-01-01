#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
branch=${1:?branch required}
digest=${2:?verified image digest required}
values=ci-output/deploy/helm/tally/values-image.yaml

fail() {
    echo "Image not published: $1" >&2
    exit 1
}

if [[ "$branch" != main || "${TALLY_ATTACK:-}" == true ]]; then
    echo "Skipped publishing: only main is published, this run is for $branch"
    exit 0
fi
[[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || fail 'the image digest is invalid'

manifest=$(mktemp)
trap 'rm -f -- "$manifest"' EXIT
stored=$(bash scripts/registry-manifest.sh get "$digest" "$manifest") || fail 'the registry has no verified image'
[[ "$stored" == "$digest" ]] || fail 'the registry returned another image'
bash scripts/registry-manifest.sh put main "$manifest" || fail 'the registry refused the main tag'
published=$(bash scripts/registry-manifest.sh get main "$manifest") || fail 'the registry has no main tag'
[[ "$published" == "$digest" ]] || fail 'the main tag points to another image'

mkdir -p -- "${values%/*}"
printf 'image:\n  digest: %s\n' "$digest" > "$values"
echo "Published localhost:5000/tally:main at $digest, Helm values in $values"
