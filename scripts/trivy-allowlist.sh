#!/bin/sh
set -eu

today=$(date -u +%F)
awk -v today="$today" '
function reject(reason) {
    print FILENAME ":" FNR ": " reason > "/dev/stderr"
    failed = 1
    exit 1
}
/^[[:space:]]*(#.*)?$/ { next }
$0 == "[]" && !entries && !empty { empty = 1; next }
/^- id: CVE-[0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9]*$/ && !id && !empty {
    entries++
    id = $3
    next
}
/^  expires: [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/ && id {
    date = $2
    split(date, parts, "-")
    y = parts[1] + 0
    m = parts[2] + 0
    d = parts[3] + 0
    leap = y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)
    days = m == 2 ? 28 + leap : (m == 4 || m == 6 || m == 9 || m == 11 ? 30 : 31)
    if (m < 1 || m > 12 || d < 1 || d > days) reject("invalid expiry date")
    if (date <= today) reject(id " expired on " date " UTC")
    print id
    id = ""
    next
}
{ reject("expected a CVE id and an expiry date") }
END {
    if (!failed && (id || (!empty && !entries))) reject("incomplete allow-list")
}
' "${1:-security/allowlist.yaml}"
