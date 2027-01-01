#!/bin/sh
set -eu

image=${1:?image digest reference required}
rm -f trivy-image.json trivy-image.txt
if ! printf '%s\n' "$image" | grep -Eq '^[^@]+@sha256:[0-9a-f]{64}$'; then
    echo 'Image scan needs an image digest reference' >&2
    exit 1
fi
insecure=false
case "$image" in
    tally-registry:5000/*) insecure=true ;;
esac

ignore=$(mktemp)
trap 'rm -f "$ignore"' EXIT
sh scripts/trivy-allowlist.sh > "$ignore"
sh scripts/trivy-db.sh vuln java

trivy image --image-src remote --insecure="$insecure" --skip-db-update --skip-java-db-update \
    --cache-backend "${TRIVY_CACHE_BACKEND:-memory}" --scanners vuln --ignorefile "$ignore" --show-suppressed \
    --format json --output trivy-image.json "$image"
{
    echo "Image: $image"
    trivy convert --format template --template '{{ $os := 0 }}{{ $java := 0 }}{{ range . }}{{ if eq .Class "os-pkgs" }}{{ $os = add $os (len .Packages) }}{{ end }}{{ if eq .Type "jar" }}{{ $java = add $java (len .Packages) }}{{ end }}{{ end }}OS packages: {{ $os }}{{ "\n" }}Java packages: {{ $java }}{{ "\n" }}{{ range . }}{{ range .Vulnerabilities }}{{ if eq .Severity "CRITICAL" }}CRITICAL {{ .VulnerabilityID }} {{ .PkgName }} {{ .InstalledVersion }}{{ "\n" }}{{ end }}{{ end }}{{ end }}' trivy-image.json
} > trivy-image.txt
cat trivy-image.txt

for inventory in OS Java; do
    if ! grep -q "^$inventory packages: [1-9]" trivy-image.txt; then
        echo "Image scan found no $inventory packages" >&2
        exit 1
    fi
done
if grep -q '^CRITICAL ' trivy-image.txt; then
    echo 'Image has critical vulnerabilities' >&2
    exit 1
fi
