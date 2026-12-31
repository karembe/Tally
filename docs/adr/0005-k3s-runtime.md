# 0005 — k3d on the default Docker engine

**Status:** accepted
**Date:** 2026-11-09

## Context
The project needs a local cluster for daily work and throwaway clusters for the attack suite and Cilium.

## Decision
Use k3d for local and disposable clusters and k3s on EC2 for the AWS run. Local commands use the Docker `default` context unless `DOCKER_CONTEXT` selects another engine.

## Consequences
The Docker engine is shared. Tally owns resources named `tally-*` and the resources k3d creates for the named `tally` cluster. Remove only Tally resources and never prune the engine. k3d can disable flannel for Cilium.
