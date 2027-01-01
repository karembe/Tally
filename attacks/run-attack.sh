#!/usr/bin/env bash
set -euo pipefail
unset "${!GITLEAKS_@}"

root=$(cd "$(dirname "$0")/.." && pwd -P)
cd "$root"
evidence="$root/ci-output/attacks"
if (( $# == 0 )); then
    echo 'Usage: run-attack.sh ATTACK...' >&2
    exit 2
fi
if [[ -L "$root/ci-output" || -L "$evidence" ]]; then
    echo 'ci-output/attacks must be a local directory' >&2
    exit 1
fi

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

clean_environment=()
for name in PATH HOME TMPDIR LANG DOCKER_CONTEXT DOCKER_CONFIG DOCKER_HOST DOCKER_TLS_VERIFY DOCKER_CERT_PATH; do
    if [[ -v "$name" ]]; then clean_environment+=("$name=${!name}"); fi
done

fail() {
    echo "$attack FAILED: $1" >&2
    return 1
}

expected_value() {
    sed -nE "s|^$1: ([A-Za-z0-9._/:-]+)\$|\1|p" "attacks/$attack/expected.yaml"
}

run_pipeline() {
    env -i "${clean_environment[@]}" PIPELINE_SOURCE="$clone" make --no-print-directory -C "$root" ci-attack
}

check_blocked() {
    local results="$clone/ci-output" failed_jobs log
    log="$results/output/$control.log"
    [[ "$pipeline_status" != 0 ]] || { fail 'the pipeline accepted the change'; return; }
    [[ -f "$results/pipeline.log" ]] || { fail 'the pipeline did not start'; return; }
    failed_jobs=$(sed -nE 's/^ FAIL  ([^ ]+) *$/\1/p' "$results/pipeline.log")
    [[ "$failed_jobs" == "$control" ]] ||
        { fail "expected only $control to fail, got: ${failed_jobs//$'\n'/ }"; return; }
    if [[ "$control" == trivy-fs ]]; then
        awk -v target="${path#app/}" -v finding="$rule $package $version" '
            /: [0-9]+ packages$/ { manifest = ($1 == target ":" && $2 > 0) }
            manifest && $0 == finding { found = 1 }
            END { exit !found }
        ' "$log" || fail "$control did not report $rule for $package $version in $path"
        return
    fi
    awk -v rule="$rule" -v path="$path" -v commit="$change" '
        /^Finding:/ || !NF { finding = ($1 == "Finding:"); redacted = matching_rule = matching_file = 0 }
        $1 == "Secret:" { redacted = ($2 == "REDACTED" && NF == 2) }
        $1 == "RuleID:" { matching_rule = ($2 == rule && NF == 2) }
        $1 == "File:" { matching_file = ($2 == path && NF == 2) }
        $1 == "Commit:" && $2 == commit && NF == 2 &&
            finding && redacted && matching_rule && matching_file { found = 1 }
        END { exit !found }
    ' "$log" || fail "$control did not report $rule in $path at $change"
}

inject_change() {
    local before additions before_diff after_diff
    before=$(git -C "$clone" rev-parse HEAD) || return 1
    if [[ "$control" == trivy-fs ]]; then
        before_diff=$(git -C "$clone" diff --no-ext-diff --no-textconv "$before" -- . ":(exclude)$path") || return 1
    fi
    change=$(bash "attacks/$attack/run.sh" "$clone") &&
        [[ "$(git -C "$clone" rev-list --parents -n 1 HEAD)" == "$change $before" ]] || return 1
    if [[ "$control" == trivy-fs ]]; then
        [[ "$(git -C "$clone" diff --numstat "$before" "$change")" == "5"$'\t'"0"$'\t'"$path" ]] || return 1
        git -C "$clone" diff --quiet "$change" -- "$path" || return 1
        after_diff=$(git -C "$clone" diff --no-ext-diff --no-textconv "$change" -- . ":(exclude)$path") || return 1
        [[ "$before_diff" == "$after_diff" ]] || return 1
        additions=$(git -C "$clone" diff --no-ext-diff --no-textconv -U0 "$before" "$change" -- "$path" |
            sed -nE 's/^\+[[:blank:]]*(<.*>)$/\1/p') || return 1
        [[ "$additions" == "<dependency>
<groupId>${package%:*}</groupId>
<artifactId>${package#*:}</artifactId>
<version>$version</version>
</dependency>" ]]
    fi
}

export_evidence() {
    local results="$clone/ci-output"
    [[ -d "$results" ]] || return 0
    gitleaks dir --redact --no-banner --log-level error "$results" || { fail 'the evidence is not redacted'; return; }
    mkdir -p -- "$evidence" && cp -a -- "$results" "$evidence/$attack" || fail 'could not store the evidence'
}

run_attack() {
    local clone="$scratch/$attack" outcome control rule path package version change pipeline_status=0 blocked=true file
    for file in run.sh expected.yaml cleanup.sh; do
        [[ -f "attacks/$attack/$file" ]] || { fail "attacks/$attack/$file is missing"; return; }
    done
    outcome=$(expected_value outcome)
    control=$(expected_value control)
    rule=$(expected_value rule)
    path=$(expected_value path)
    package=$(expected_value package)
    version=$(expected_value version)
    [[ "$outcome" == blocked && "$control" =~ ^[A-Za-z0-9._-]+$ && "$rule" =~ ^[A-Za-z0-9._-]+$ && -n "$path" ]] ||
        { fail 'expected.yaml is invalid'; return; }

    if [[ "$control" == trivy-fs ]]; then
        [[ "$path" == app/pom.xml && "$package" =~ ^[A-Za-z0-9._-]+:[A-Za-z0-9._-]+$ &&
            "$version" =~ ^[A-Za-z0-9._-]+$ ]] || { fail 'expected.yaml is invalid'; return; }
    fi

    if bash scripts/ci-snapshot.sh "$clone" && inject_change; then
        run_pipeline || pipeline_status=$?
        check_blocked || blocked=false
        export_evidence || blocked=false
    else
        fail 'could not inject the change' || blocked=false
    fi
    bash "attacks/$attack/cleanup.sh" "$clone" && [[ ! -e "$clone" ]] || { fail 'cleanup failed'; return; }
    [[ "$blocked" == true ]] || return
    printf '%s\n' "outcome: $outcome" "control: $control" "rule: $rule" "path: $path" "change: $change" \
        > "$evidence/$attack/result.yaml" || { fail 'could not store the result'; return; }
    echo "$attack blocked by $control"
}

blocked_count=0
for attack; do
    if [[ ! "$attack" =~ ^A[0-9]{2}-[a-z0-9-]+$ ]]; then
        fail 'invalid attack name' || continue
    fi
    rm -rf -- "${evidence:?}/$attack"
    if run_attack; then blocked_count=$((blocked_count + 1)); fi
done
echo "$blocked_count/$# attacks blocked"
(( blocked_count == $# ))
