#!/usr/bin/env bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export PATH="$scratch:$PATH"
cp -r "$root/scripts" "$root/security" "$scratch/"
cd "$scratch"
image=tally-registry:5000/tally@sha256:$(printf '%064d' 1)

must_fail() {
    local message=$1
    shift
    if "$@" >output 2>&1; then
        echo "Accepted: $message" >&2
        exit 1
    fi
    grep -Fq "$message" output || { cat output >&2; exit 1; }
}

cat > syft <<'STUB'
#!/bin/sh
set -eu
test "$SYFT_REGISTRY_INSECURE_USE_HTTP" = true
test "$1 $2 $3" = "scan registry:$EXPECTED_IMAGE --output"
printf '{"components":[%s]}\n' "$COMPONENTS" > "${4#cyclonedx-json=}"
STUB
cat > trivy <<'STUB'
#!/bin/sh
set -eu
for argument; do
    if test "${previous:-}" = --output; then report=$argument; fi
    previous=$argument
done
case "$1" in
    clean) echo "$2" >> cleaned; if test "${REPAIR:-yes}" = yes; then rm -f "broken$2"; fi ;;
    sbom) if test -e broken--vuln-db; then exit 1; fi; echo '"CVE-2021-44228"' > "$report" ;;
    rootfs) if test -e broken--java-db; then echo '{}'; else echo '"javax.inject:javax.inject"'; fi > "$report" ;;
    image) echo "$*" > scanned; echo '{}' > "$report" ;;
    convert) printf '%b' "$SUMMARY" ;;
    fs) touch fs-scanned ;;
esac
STUB
chmod +x syft trivy

export EXPECTED_IMAGE=$image
os='{"purl":"pkg:deb/debian/libc6@2"}' java='{"purl":"pkg:maven/a/b@1"}'
COMPONENTS="$os,$java" sh scripts/sbom.sh "$image" >/dev/null
COMPONENTS="$java" must_fail 'no pkg:deb/ packages' sh scripts/sbom.sh "$image"
COMPONENTS="$os" must_fail 'no pkg:maven/ packages' sh scripts/sbom.sh "$image"
for tag in tally-registry:5000/tally:main tally-registry:5000/tally@ "${image}0"; do
    must_fail 'needs an image digest' sh scripts/sbom.sh "$tag"
    must_fail 'needs an image digest' sh scripts/trivy-image.sh "$tag"
done

export SUMMARY='OS packages: 2\nJava packages: 3\n'
sh scripts/trivy-image.sh "$image" >/dev/null
grep -Fxq "Image: $image" trivy-image.txt
grep -q -- "--insecure=true .* $image\$" scanned
test ! -e cleaned
SUMMARY='OS packages: 0\nJava packages: 3\n' must_fail 'no OS packages' sh scripts/trivy-image.sh "$image"
SUMMARY='OS packages: 2\nJava packages: 0\n' must_fail 'no Java packages' sh scripts/trivy-image.sh "$image"
SUMMARY="${SUMMARY}CRITICAL CVE-2021-44228 log4j 2\n" \
    must_fail 'Image has critical vulnerabilities' sh scripts/trivy-image.sh "$image"

for database in vuln java; do
    rm -f cleaned
    touch "broken--$database-db"
    sh scripts/trivy-image.sh "$image" >/dev/null 2>&1
    test "$(cat cleaned)" = "--$database-db"
    touch "broken--$database-db"
    rm scanned
    REPAIR=no must_fail "Trivy $database database is unusable" sh scripts/trivy-image.sh "$image"
    test ! -e scanned
    rm "broken--$database-db"
done
touch broken--vuln-db
REPAIR=no must_fail 'Trivy vuln database is unusable' sh scripts/trivy-deps.sh
test ! -e fs-scanned
