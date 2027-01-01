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

### Image signing

Run `make signing-key` once. It writes the private key and a random password to `.signing/`, which Git ignores, and the public key to `security/cosign.pub`. Commit only the public key. The command never replaces an existing key. Back up `.signing/` somewhere safe and copy it to each checkout that signs, keeping mode 700 on the directory and 600 on the files. To rotate the key, remove both `.signing/` and `security/cosign.pub`, then run it again. Older signatures stop verifying.

`SIGNING_DIR` can select another directory inside `.signing/`. Every other path is refused.

`make ci` checks the key, runs the pipeline, then runs `scripts/sign-image.sh` from your checkout. The script requires every security, test and image job to have passed, and the digest to match in `build.env`, the SBOM, the scan report and the registry. It then signs the digest, attests the SBOM and verifies both. Nothing is sent to a public transparency log, so verification needs `--insecure-ignore-tlog=true`.

```sh
. ci-output/artifacts/build-image/build.env
cosign verify --key security/cosign.pub --insecure-ignore-tlog=true "localhost:5000/tally@$IMAGE_DIGEST"
cosign verify-attestation --key security/cosign.pub --insecure-ignore-tlog=true --type cyclonedx "localhost:5000/tally@$IMAGE_DIGEST"
```

`cosign verify` also accepts an attestation. A real image signature has the type `https://sigstore.dev/cosign/sign/v1` in its output.

`make ci-attack` runs the same pipeline for attack drills. It needs no key, ignores `SIGNING_DIR`, and never signs or publishes.

CI jobs receive no signing variables or files. The local test job still runs as your user with Docker access, so it could read `.signing/` by its path. Run `make ci` and `make ci-attack` only on project code you trust.

### Attacks

`make attack` runs every attack in the `ATTACKS` list and prints how many were blocked. Each one adds a bad change to a temporary clone, runs `make ci-attack` on it with a clean environment, and passes only if the job in `expected.yaml` is the single failed job and its log reports the expected rule on that change. Your checkout does not change.

A01 commits a random fake GitHub token, and gitleaks must block it. Redacted logs, reports and `result.yaml` are kept in `ci-output/attacks/A01-secret/`.

To add an attack, create `attacks/<name>/` with `run.sh`, `expected.yaml` and `cleanup.sh`, then add the name to `ATTACKS` in the `Makefile`. `run.sh` receives the clone path and prints text that identifies its change in the job log.

### Image publishing

Signing and publishing run on your machine after the pipeline, not as CI jobs. `make ci` reads the current branch before the pipeline starts. On `main`, once the signature and the attestation verify, `scripts/publish-image.sh` tags the same manifest as `tally:main` without a rebuild, checks the digest in the registry and writes `ci-output/deploy/helm/tally/values-image.yaml`. Every other branch, and a detached HEAD, is signed but not published. A failed job or verification stops before publishing.

Set `CI_BRANCH` to run the pipeline as another branch. It names a branch in the temporary snapshot only, your checkout does not change. `CI_BRANCH=main` publishes whatever is in your checkout.

```sh
CI_BRANCH=feature-x make ci
CI_BRANCH=main make ci
helm template tally deploy/helm/tally -f ci-output/deploy/helm/tally/values-image.yaml | grep image:
```

The values file stays in the ignored `ci-output/` directory. `make check` runs the pipeline as `feature-x` and as `main`, then puts back the `tally:main` tag it found. If there was none, the new tag stays.

### GitLab runners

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
