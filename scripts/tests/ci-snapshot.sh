#!/usr/bin/env bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export GIT_OPTIONAL_LOCKS=0

source_state() {
    git rev-parse HEAD
    git for-each-ref --format='%(objectname) %(refname)'
    git status --porcelain=v1 --untracked-files=all
}

source_state > "$scratch/before"
expected=$(git rev-list --count --no-merges --exclude=refs/stash --all HEAD)
bash scripts/ci-snapshot.sh "$scratch/source"
sh scripts/gitleaks-scan.sh "$scratch/source" "$scratch/clean.json" > "$scratch/clean.log" 2>&1 ||
    { cat "$scratch/clean.log"; exit 1; }
scanned=$(awk '/ INF [0-9]+ commits? scanned/ { count = $3 } END { print count + 0 }' "$scratch/clean.log")
if (( scanned < expected )); then
    echo "Gitleaks scanned $scanned commits, expected at least $expected" >&2
    exit 1
fi
echo "Gitleaks scanned $scanned commits (expected at least $expected)"
source_state > "$scratch/after"
cmp "$scratch/before" "$scratch/after"

mkdir "$scratch/bin" "$scratch/runs"
cat > "$scratch/bin/gitlab-ci-local" <<'RUNNER'
#!/usr/bin/env bash
set -euo pipefail
[[ $(git remote get-url origin) == git@gitlab.com:karembe/tally.git ]]
git show-ref --verify --quiet refs/tally-source/notes/snapshot-test
if git show-ref --verify --quiet refs/tally-source/stash; then exit 2; fi
for hidden in .signing .hq ci-output .gitlab-ci-local-env deleted-file symlink; do
    test ! -e "$hidden" && test ! -L "$hidden"
done
mkdir -p .gitlab-ci-local/{artifacts/gitleaks,output}
status=0
sh scripts/gitleaks-scan.sh . .gitlab-ci-local/artifacts/gitleaks/report.json \
    > .gitlab-ci-local/output/gitleaks.log 2>&1 || status=$?
if [[ "$status" == 1 ]]; then exit 19; fi
exit "$status"
RUNNER
chmod +x "$scratch/bin/gitlab-ci-local"

cd "$scratch/source"
git update-ref refs/notes/snapshot-test HEAD
git update-ref refs/stash HEAD
mkdir .signing .hq
touch .signing/ignored .hq/ignored .gitlab-ci-local-env deleted-file
git update-index --add deleted-file
unlink deleted-file
ln -s Makefile symlink

run_ci() {
    TMPDIR="$scratch/runs" PATH="$scratch/bin:$PATH" bash "$root/scripts/ci.sh"
}
run_ci
test -z "$(ls -A "$scratch/runs")"
test -s ci-output/output/gitleaks.log
touch ci-output/artifacts/stale

canary="ghp_$(openssl rand -hex 18)"
assert_secret_blocked() {
    local path=$1 status=0
    run_ci || status=$?
    if [[ "$status" -ne 19 ]]; then
        echo "Expected gitleaks to block $path, got CI exit status $status" >&2
        exit 1
    fi
    test -z "$(ls -A "$scratch/runs")"
    grep -q REDACTED ci-output/output/gitleaks.log
    grep -q REDACTED ci-output/artifacts/gitleaks/report.json
    grep -qF "$path" ci-output/artifacts/gitleaks/report.json
    if grep -qF "$canary" ci-output/{output/gitleaks.log,artifacts/gitleaks/report.json}; then
        echo 'Gitleaks exposed the test secret' >&2
        exit 1
    fi
}

printf 'token=%s\n' "$canary" > test-secret.txt
assert_secret_blocked test-secret.txt
test ! -e ci-output/artifacts/stale
unlink test-secret.txt

blob=$(printf 'token=%s\n' "$canary" | git hash-object -w --stdin)
tree=$(printf '100644 blob %s\tref-secret.txt\n' "$blob" | git mktree)
commit=$(git -c user.name='Tally CI' -c user.email=ci@tally.invalid \
    commit-tree "$tree" -p HEAD -m 'Test secret on a separate ref')
git update-ref refs/notes/secret-scan-test "$commit"
assert_secret_blocked ref-secret.txt
grep -qF "$commit" ci-output/artifacts/gitleaks/report.json

git init --quiet "$scratch/empty"
git clone --quiet --depth 1 "file://$scratch/source" "$scratch/shallow"
mkdir "$scratch/broken"
printf 'gitdir: missing\n' > "$scratch/broken/.git"
for invalid in empty shallow broken; do
    if sh "$root/scripts/gitleaks-scan.sh" "$scratch/$invalid" "$scratch/invalid.json" > "$scratch/invalid.log" 2>&1; then
        echo "Gitleaks accepted $invalid history" >&2
        exit 1
    fi
done

for count in missing zero; do
    cat > "$scratch/bin/gitleaks" <<'SCANNER'
#!/bin/sh
if [ "$SCAN_COUNT" = zero ]; then
    echo '00:00 INF 0 commits scanned.'
fi
SCANNER
    chmod +x "$scratch/bin/gitleaks"
    if SCAN_COUNT="$count" PATH="$scratch/bin:$PATH" sh "$root/scripts/gitleaks-scan.sh" > "$scratch/invalid.log" 2>&1; then
        echo "Gitleaks accepted a $count scan count" >&2
        exit 1
    fi
done

echo 'CI snapshot and secret scan checks passed'
