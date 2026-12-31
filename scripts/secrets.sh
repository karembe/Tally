#!/usr/bin/env bash
set -euo pipefail
ns=${1:-tally}
kubectl --context k3d-tally get namespace "$ns" >/dev/null 2>&1 || kubectl --context k3d-tally create namespace "$ns" >/dev/null
rand() { head -c 24 /dev/urandom | base64 | tr -d '/+=' | head -c 24; }
if ! kubectl --context k3d-tally -n "$ns" get secret tally-db-owner >/dev/null 2>&1; then
  kubectl --context k3d-tally -n "$ns" create secret generic tally-db-owner --type=kubernetes.io/basic-auth \
    --from-literal=username=tally --from-literal=password="$(rand)" >/dev/null
fi
if ! kubectl --context k3d-tally -n "$ns" get secret tally-db-passwords >/dev/null 2>&1; then
  kubectl --context k3d-tally -n "$ns" create secret generic tally-db-passwords \
    --from-literal=app="$(rand)" --from-literal=verifier="$(rand)" >/dev/null
fi
if ! kubectl --context k3d-tally -n "$ns" get secret tally-admin >/dev/null 2>&1; then
  kubectl --context k3d-tally -n "$ns" create secret generic tally-admin --from-literal=token="$(rand)" >/dev/null
fi
echo "secrets ready in namespace $ns"
