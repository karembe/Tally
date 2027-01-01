<div align="center">

# Tally

### A ledger you can give root to and still not lose a cent.

![Status](https://img.shields.io/badge/status-in%20development-D97706)

</div>

## What it is

Tally is a small double-entry ledger (Java 21, Spring Boot, PostgreSQL) wrapped in a delivery chain
where no single insider can change money or code without being blocked or detected.

Developer, dependency, CI pipeline, cluster admin, DBA: assume any one of them is compromised.
Every change to code or money must also carry a proof that actor can't forge: a signature, an admission
policy, or a signed hash anchored outside their reach. An independent verifier checks the proofs continuously.

The demo: hand over cluster-admin and the database password, ask someone to steal one euro, and watch
the attempt get blocked or named within seconds.

## Status

Nothing below is claimed until its checkpoint is green. See [ROADMAP](docs/ROADMAP.md).

| Capability | Status |
|---|---|
| Idempotent, concurrency-safe double-entry transfers | Phase 1 complete |
| Append-only, hash-chained event log | Phase 1 complete |
| Signed Merkle checkpoints anchored in S3 Object Lock | planned |
| Independent Go verifier and `tally` CLI | planned |
| Secure pipeline (secrets, SAST, dependencies, SBOM, image scan, cosign) | Phase 3 complete |
| Signed-image admission (Kyverno) and Pod Security `restricted` | planned |
| Backup, restore and verified recovery drill | planned |
| Scripted attack suite with evidence report | planned |

## Repository

```
app/          Spring Boot ledger
deploy/       Helm chart, CloudNativePG, k3d profile
infra/        notes on Ansible node bootstrap
attacks/      scripted attacks and expected outcomes
load/         k6 load tests
scripts/      pipeline, signing and local cluster scripts
security/     public signing key, scan rules and exceptions
docs/         roadmap, architecture, security, runbook, ADRs
```

## Docs

With Docker running and the [local signing key provisioned](docs/RUNBOOK.md#image-signing), run
`make check`. The phase 3 run passed all 12 app tests, published the `main` image and verified
its signature and SBOM attestation by digest. Both attacks were blocked (2/2).
`gitleaks` caught A01 and `trivy-fs` caught A03.

- [Roadmap](docs/ROADMAP.md)
- [Security and threat model](docs/SECURITY.md)
- [Architecture](docs/ARCHITECTURE.md)
- [Decisions](docs/adr/)
- [Runbook](docs/RUNBOOK.md)
