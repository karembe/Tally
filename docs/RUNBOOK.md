# Runbook

## CI integration tests

Start Rancher Desktop with the moby engine and run `make ci`. The local test job runs the Maven wrapper on the host and connects Testcontainers to `~/.rd/docker.sock`. Surefire writes JUnit XML under `app/target/surefire-reports/`.

The GitLab test job uses a Docker-in-Docker service with mutual TLS. Its Docker runner needs privileged DinD and a per-job shared volume at `/certs/client` in the job and service containers. The DinD service generates the client certificate in that volume at startup.

Planned sections:

- Local startup and shutdown
- Kubernetes deployment and rollback
- Database recovery
- Event-log verification and reconciliation
- Alert investigation
- SLOs and error-budget handling
- AWS validation environment creation and teardown
