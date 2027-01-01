#!/bin/sh
set -eu

canary=security/trivy-canary
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

database_works() {
    case "$1" in
        vuln)
            expected=CVE-2021-44228
            trivy sbom --cache-backend memory --scanners vuln --format json --output "$scratch/report" \
                "$canary/log4j.cdx.json" || return 1
            ;;
        java)
            expected=javax.inject:javax.inject
            mkdir -p "$scratch/jar"
            base64 -d "$canary/javax.inject-1.jar.b64" > "$scratch/jar/canary.jar"
            trivy rootfs --cache-backend memory --scanners vuln --format json --output "$scratch/report" \
                "$scratch/jar" || return 1
            ;;
        *) echo 'Usage: trivy-db.sh vuln|java...' >&2; exit 2 ;;
    esac
    grep -Fq "\"$expected\"" "$scratch/report"
}

for database in "$@"; do
    if ! database_works "$database"; then
        echo "Trivy $database database is missing or damaged, downloading it again" >&2
        trivy clean "--$database-db"
        database_works "$database" || { echo "Trivy $database database is unusable" >&2; exit 1; }
    fi
done
