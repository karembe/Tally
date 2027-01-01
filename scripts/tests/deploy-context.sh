#!/usr/bin/env bash
set -euo pipefail

export STUB_DIR
STUB_DIR=$(mktemp -d)
trap 'rm -rf "$STUB_DIR"' EXIT
export PATH="$STUB_DIR:$PATH"

cat > "$STUB_DIR/docker" <<'STUB'
#!/bin/sh
case "$1 $2" in
  'context inspect') echo unix:///var/run/docker.sock ;;
  'network inspect') echo tally-registry ;;
  'build -q') echo other-cluster > "$STUB_DIR/current-context" ;;
  'image inspect') echo 'localhost:5000/tally@sha256:0123456789abcdef' ;;
  'container ls'|'volume ls') echo tally-registry ;;
  'container inspect'|'volume inspect') echo 'project=tally tally-registry' ;;
  'start tally-registry'|'exec tally-registry'|'push -q') ;;
  *) exit 1 ;;
esac
STUB

cat > "$STUB_DIR/k3d" <<'STUB'
#!/bin/sh
case "$1 $2" in
  'cluster list') ;;
  'cluster create')
    case " $* " in
      *' --kubeconfig-switch-context=false '*) ;;
      *) echo 'Cluster creation switches the current context' >&2; exit 1 ;;
    esac
    ;;
  *) exit 1 ;;
esac
STUB

cat > "$STUB_DIR/kubectl" <<'STUB'
#!/bin/sh
tool=${0##*/}
if [ "$1 $2" = 'config use-context' ]; then
  echo "$3" > "$STUB_DIR/current-context"
fi
case "$tool:$1" in
  kubectl:--context|helm:--kube-context)
    context=$2
    shift 2
    ;;
  *) context=$(cat "$STUB_DIR/current-context") ;;
esac
printf '%s %s %s\n' "$tool" "$context" "$1" >> "$STUB_DIR/calls"
case "$*" in
  'get namespace tally'|'-n tally get secret '*) exit 1 ;;
esac
STUB

ln -s kubectl "$STUB_DIR/helm"
chmod +x "$STUB_DIR/"{docker,k3d,kubectl}
echo other-cluster > "$STUB_DIR/current-context"

make --no-print-directory up >/dev/null
test -s "$STUB_DIR/calls"
if grep -vE '^(helm|kubectl) k3d-tally ' "$STUB_DIR/calls" || grep -F 'kubectl k3d-tally config' "$STUB_DIR/calls"; then
  echo 'Deployment used the shared Kubernetes context' >&2
  exit 1
fi
