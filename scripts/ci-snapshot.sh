#!/usr/bin/env bash
set -euo pipefail

source_dir=$(git rev-parse --show-toplevel)
snapshot=${1:?snapshot directory required}
export GIT_NO_REPLACE_OBJECTS=1

if [[ $(git rev-parse --is-shallow-repository) != false ]]; then
    echo 'CI requires a full Git history' >&2
    exit 1
fi

head=$(git rev-parse --verify 'HEAD^{commit}')
branch=refs/heads/$(bash "${0%/*}/ci-branch.sh")
git clone --quiet --no-local --no-checkout --no-tags -- "$source_dir" "$snapshot"
git -C "$snapshot" fetch --quiet --no-tags origin \
    '+refs/*:refs/tally-source/*' '^refs/stash' '+HEAD:refs/tally-source/HEAD'

git -C "$source_dir" ls-files -z -co --exclude-standard | sort -zu |
    while IFS= read -r -d '' path; do
        case "$path" in
            .signing|.signing/*|.hq|.hq/*|ci-output|ci-output/*|.gitlab-ci-local*) continue ;;
        esac
        file="$source_dir/$path"
        [[ -f "$file" && -r "$file" && ! -L "$file" ]] || continue
        IFS= read -r -d '' resolved < <(realpath -ez -- "$file") || exit 1
        [[ "$resolved" == "$file" ]] || continue
        target="$snapshot/$path"
        mkdir -p -- "${target%/*}"
        cp -p -- "$file" "$target"
        blob=$(git -C "$snapshot" hash-object -w --no-filters -- "$path")
        mode=100644
        if [[ $(stat -c %A -- "$file") == ???[xs]* ]]; then
            mode=100755
        fi
        printf '%s %s\t%s\0' "$mode" "$blob" "$path"
    done | git -C "$snapshot" update-index -z --index-info

tree=$(git -C "$snapshot" write-tree)
export GIT_AUTHOR_NAME='Tally CI' GIT_COMMITTER_NAME='Tally CI'
export GIT_AUTHOR_EMAIL='ci@tally.invalid' GIT_COMMITTER_EMAIL='ci@tally.invalid'
git -C "$snapshot" config user.name "$GIT_AUTHOR_NAME"
git -C "$snapshot" config user.email "$GIT_AUTHOR_EMAIL"
commit=$head
if [[ "$tree" != "$(git -C "$snapshot" rev-parse "$head^{tree}")" ]]; then
    commit=$(git -C "$snapshot" commit-tree "$tree" -p "$head" -m 'Snapshot working tree')
fi

git -C "$snapshot" for-each-ref --format='delete %(refname)' refs/heads | git -C "$snapshot" update-ref --stdin
git -C "$snapshot" update-ref "$branch" "$commit"
git -C "$snapshot" symbolic-ref HEAD "$branch"
if ! git -C "$snapshot" show-ref --verify --quiet refs/remotes/origin/main; then
    git -C "$snapshot" update-ref refs/remotes/origin/main "$head"
fi
git -C "$snapshot" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
git -C "$snapshot" remote set-url origin git@gitlab.com:karembe/tally.git
