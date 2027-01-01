# Runbook

## CI integration tests

Start the default Docker engine and run `make ci`. Set `DOCKER_CONTEXT` to use a different context. The local test job gets the endpoint from `docker context inspect` and passes it to Testcontainers as `DOCKER_HOST`. Surefire writes JUnit XML under `app/target/surefire-reports/`. Run `make check` to also verify teardown failure handling.

`make ci` runs `make buildkit` to start the local registry and rootless BuildKit. The Docker host needs the `rootlesskit` AppArmor profile loaded. BuildKit listens on the `tally-ci` Docker network without a published port and uses a cache with a 3 GB garbage collection target. Use this network for trusted local jobs.

The build job pushes `tally-registry:5000/tally:$CI_COMMIT_SHA` and exports the digest in `ci-output/artifacts/build-image/build.env`. To check the pushed manifest from the host, load the digest and send a HEAD request.

```sh
. ci-output/artifacts/build-image/build.env
curl --fail --head -H 'Accept: application/vnd.oci.image.manifest.v1+json, application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
  "http://localhost:5000/v2/tally/manifests/$IMAGE_DIGEST"
```

The `sbom` and `trivy-image` jobs read that same digest from the registry. Their reports are in `ci-output/artifacts/`.

- `sbom/sbom.cdx.json` is the CycloneDX inventory.
- `trivy-image/trivy-image.json` is the full vulnerability report.
- `trivy-image/trivy-image.txt` lists the scanned digest, the OS and Java package counts, and any critical findings.

An empty OS or Java inventory fails both jobs. A critical finding fails the image scan unless `security/allowlist.yaml` has an entry that has not expired.

Both Trivy jobs share the `tally-ci-cache` volume. Trivy refreshes the vulnerability database daily and the Java database every three days. Before each scan, `scripts/trivy-db.sh` checks that the databases recognise a known vulnerable package and a known jar. If not, it downloads them again, and the job fails if they still do not work. The first image scan downloads about 1 GB for the Java database.

On GitLab, set `TALLY_REGISTRY` and `BUILDKIT_HOST` to endpoints the build runner can reach. The image jobs run only when `TALLY_REGISTRY` is set.

Run `make ci-clean` to remove the builder, its cache and the Trivy databases. The registry, stored images, and network remain available. Startup refuses an existing registry, builder, cache volume, or CI network without the `project=tally` label. It also refuses a builder whose configuration differs from the script, for example one created from another checkout: run `make ci-clean`, then `make buildkit`. If an older setup left an unlabelled resource behind, check who owns it before migrating it.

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
