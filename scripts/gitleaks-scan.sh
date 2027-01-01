#!/bin/sh
set -eu

export GIT_NO_REPLACE_OBJECTS=1
repository=${1:-.}
report=${2:-gitleaks-report.json}

if [ "$(git -C "$repository" rev-parse --is-shallow-repository)" != false ]; then
    echo 'Gitleaks requires a full Git history' >&2
    exit 1
fi
git -C "$repository" rev-parse --verify 'HEAD^{commit}' >/dev/null
git -C "$repository" rev-list --objects --all HEAD >/dev/null

log=$(mktemp)
trap 'rm -f -- "$log"' EXIT
status=0
gitleaks git --redact --no-color --verbose --report-format json --report-path "$report" \
    --log-opts='--all --full-history -m' "$repository" >"$log" 2>&1 || status=$?
cat "$log"
if grep -Eq '(^|[[:space:]])(ERR|FTL|error:|fatal:)([[:space:]]|$)' "$log" ||
   ! grep -Eq '[[:space:]]INF[[:space:]]+[1-9][0-9]* commits? scanned\.?$' "$log"; then
    echo 'Gitleaks did not complete a nonempty Git scan' >&2
    exit 1
fi
exit "$status"
