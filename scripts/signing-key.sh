#!/usr/bin/env bash
set -euo pipefail
umask 077

root=$(cd "$(dirname "$0")/.." && pwd -P)
cd "$root"
public_key="$root/security/cosign.pub"

fail() {
    echo "$1" >&2
    exit 1
}

find_directory() {
    directory=$(realpath -ms -- "${SIGNING_DIR:-.signing}")
    case "$directory" in
        "$root/.signing"|"$root/.signing/"*) ;;
        *) fail 'SIGNING_DIR must stay inside .signing/' ;;
    esac
    [[ $(realpath -m -- "$directory") == "$directory" ]] || fail 'The signing directory must not use symlinks'
    [[ $(realpath -m -- "$public_key") == "$public_key" ]] || fail 'security/cosign.pub must not use symlinks'

    local committed staged
    staged=$(git ls-files -- .signing)
    committed=$(git log --all --max-count=1 --format=%h -- .signing)
    [[ -z "$staged$committed" ]] || fail 'Git tracks files from .signing/, replace the exposed key'
    git check-ignore --quiet -- "$directory/cosign.password" || fail 'Git must ignore .signing/'
}

check_mode() {
    [[ $(stat -c '%u %a' -- "$1") == "$EUID $2" ]] || fail "$1 must belong to you with mode $2"
}

check_directories() {
    local parent=$1
    while [[ "$parent" != "$root" ]]; do
        [[ -d "$parent" ]] || fail "No signing directory at $parent, run make signing-key"
        check_mode "$parent" 700
        parent=${parent%/*}
    done
}

check_key() {
    local name file expected
    check_directories "$directory"
    for name in cosign.key cosign.password; do
        file="$directory/$name"
        [[ ! -L "$file" ]] || fail "$file must not be a symlink"
        [[ -f "$file" ]] || fail "No signing key file at $file"
        check_mode "$file" 600
    done
    [[ -f "$public_key" ]] || fail 'security/cosign.pub is missing'
    expected=$(COSIGN_PASSWORD=$(<"$directory/cosign.password") cosign public-key --key "$directory/cosign.key") ||
        fail 'The signing key does not open with its password'
    [[ "$expected" == "$(<"$public_key")" ]] || fail 'The signing key does not match security/cosign.pub'
}

create_key() {
    [[ ! -e "$public_key" ]] || fail 'Refusing to replace security/cosign.pub'
    [[ ! -e "$directory" ]] || fail "Refusing to replace $directory"
    mkdir -p -- "${directory%/*}"
    check_directories "${directory%/*}"
    mkdir -- "$directory"
    trap 'rm -rf -- "$directory"' EXIT
    openssl rand -hex 32 > "$directory/cosign.password"
    COSIGN_PASSWORD=$(<"$directory/cosign.password") \
        cosign generate-key-pair --output-key-prefix "$directory/cosign"
    (set -o noclobber; cat "$directory/cosign.pub" > "$public_key")
    trap - EXIT
    rm -- "$directory/cosign.pub"
    chmod 644 "$public_key"
    echo "Private key in $directory, commit only security/cosign.pub"
}

unset "${!COSIGN_@}" "${!SIGSTORE_@}"
find_directory
case "${1:-}" in
    create) create_key ;;
    check)
        check_key
        printf '%s\n' "$directory"
        ;;
    *)
        echo 'Usage: signing-key.sh create|check' >&2
        exit 2
        ;;
esac
