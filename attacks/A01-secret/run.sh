#!/usr/bin/env bash
set -euo pipefail

clone=${1:?attack clone required}
path=deploy/registry-token.txt

token=$(openssl rand -hex 18)
blob=$(printf 'token=ghp_%s\n' "$token" | git -C "$clone" hash-object -w --stdin)
git -C "$clone" update-index --add --cacheinfo "100644,$blob,$path"
git -C "$clone" checkout-index -- "$path"
tree=$(git -C "$clone" write-tree)
commit=$(git -C "$clone" commit-tree "$tree" -p HEAD -m 'Add registry token')
git -C "$clone" update-ref HEAD "$commit"
printf '%s\n' "$commit"
