#!/bin/sh
set -eu

ignore=$(mktemp)
trap 'rm -f "$ignore"' EXIT
sh scripts/trivy-allowlist.sh > "$ignore"
sh scripts/trivy-db.sh vuln

scan() {
    trivy fs --skip-db-update --scanners vuln --severity CRITICAL --exit-code 1 --ignorefile "$ignore" \
        --skip-dirs target --format template \
        --template '{{ $found := false }}{{ range . }}{{ if and (eq .Target "'"$2"'") .Packages }}{{ $found = true }}{{ end }}{{ .Target }}: {{ len .Packages }} packages{{ "\n" }}{{ range .Vulnerabilities }}{{ .VulnerabilityID }} {{ .PkgName }} {{ .InstalledVersion }}{{ "\n" }}{{ end }}{{ end }}{{ if not $found }}{{ fail "dependency manifest yielded no packages" }}{{ end }}' \
        "$1"
}

scan app pom.xml
if [ -f verifier/go.mod ]; then
    scan verifier go.mod
fi
