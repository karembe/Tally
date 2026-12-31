# Runbook

## CI integration tests

Start the default Docker engine and run `make ci`. Set `DOCKER_CONTEXT` to use a different context. The local test job gets the endpoint from `docker context inspect` and passes it to Testcontainers as `DOCKER_HOST`. Surefire writes JUnit XML under `app/target/surefire-reports/`. Run `make check` to also verify teardown failure handling.

The GitLab test job uses a Docker-in-Docker service with mutual TLS. Its Docker runner needs privileged DinD and a per-job shared volume at `/certs/client` in the job and service containers. The DinD service generates the client certificate in that volume at startup.

## Local cluster

Run `make up` to deploy to the `tally` k3d cluster. Local deployment and checks explicitly use the `k3d-tally` Kubernetes context. Run `make down` to delete that cluster and its network. The `tally-registry` container and volume keep the images for subsequent runs.

Use `tally-*` names for project resources. Remove only resources Tally owns, including its own k3d cluster. Never prune the shared engine.

## Planned sections

- Kubernetes deployment and rollback
- Database recovery
- Event-log verification and reconciliation
- Alert investigation
- SLOs and error-budget handling
- AWS validation environment creation and teardown
