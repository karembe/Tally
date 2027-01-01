SHELL := /bin/bash

export DOCKER_CONTEXT ?= default

TOOLS := java mvn go docker kubectl helm k3d terraform ansible gitleaks jq semgrep trivy syft cosign \
         kyverno argocd k6 pre-commit gitlab-ci-local awslocal

ATTACKS := A01-secret A03-cve

RUN_PIPELINE = bash '$(CURDIR)/scripts/ci.sh' --network tally-ci \
	--volume tally-ci-cache:/tally-ci-cache --variable TRIVY_CACHE_DIR=/tally-ci-cache/trivy \
	--variable TALLY_REGISTRY=tally-registry:5000 --variable BUILDKIT_HOST=tcp://tally-buildkit:1234 \
	--variable TALLY_ATTACK=$(TALLY_ATTACK)

.PHONY: help check-tools check check-teardown check-deploy-context check-ci-snapshot check-build-image check-image-reports check-signing check-publish check-published-image check-signed-image check-vulnerable-image check-attack attack ci ci-run ci-attack signing-key signing-ready buildkit ci-cache ci-clean hooks db run test registry cluster cluster-down up down smoke load deploy demo

help:
	@echo "Tally"
	@echo "  make check-tools  Verify local prerequisites"
	@echo "  make hooks        Install pre-commit hooks"
	@echo "  make ci           Run the GitLab pipeline locally, sign the image, publish it on main"
	@echo "  make ci-attack    Run the pipeline for an attack drill, without a signing key"
	@echo "  make attack       Run the attacks and check that the right job blocks each one"
	@echo "  make signing-key  Create the local image signing key"
	@echo "  make buildkit     Start the rootless CI builder and registry"
	@echo "  make ci-clean     Remove the CI builder and the CI caches"
	@echo "  make check        Check local scripts and run local CI"
	@echo "  make db           Start local Postgres (127.0.0.1:5433)"
	@echo "  make run          Run the app with demo data on :8181"
	@echo "  make test         Run all app tests (Testcontainers)"
	@echo "  make registry     Start the local image registry (localhost:5000)"
	@echo "  make cluster      Create the Tally k3d cluster"
	@echo "  make cluster-down Delete the k3d cluster"
	@echo "  make up           Build, push and deploy Tally"
	@echo "  make down         Remove the Tally cluster and its network"
	@echo "  make smoke        End-to-end check against the cluster"
	@echo "  make load         k6 load test: 50 VUs, 2 min of random transfers"
	@echo "  make demo         Available after phase 5"

check-tools:
	@missing=0; for cmd in $(TOOLS); do \
		if command -v $$cmd >/dev/null 2>&1; then printf "  %-16s OK\n" $$cmd; \
		else printf "  %-16s MISSING\n" $$cmd; missing=1; fi; \
	done; exit $$missing

hooks:
	pre-commit install

check:
	@! grep -niE 'awaiting Docker|is pending|Pending full|stopped during injection|sandbox run stopped' README.md docs/{ROADMAP,SECURITY,RUNBOOK}.md
	@grep -qiE '(remove|delete|move).*\.signing/.*security/cosign\.pub.*make signing-key' docs/RUNBOOK.md
	@for target in check-teardown check-deploy-context check-ci-snapshot check-build-image \
		check-image-reports check-signing check-publish check-attack check-published-image \
		check-signed-image check-vulnerable-image attack; do \
		$(MAKE) --no-print-directory "$$target" || exit $$?; \
	done

check-teardown:
	@set -e; stub=$$(mktemp -d); trap 'rm -rf "$$stub"' EXIT; \
		printf '%s\n' '#!/bin/sh' 'exit 19' > "$$stub/k3d"; chmod +x "$$stub/k3d"; \
		if PATH="$$stub:$$PATH" LC_ALL=C $(MAKE) --no-print-directory down > "$$stub/output" 2>&1; then \
			echo "make down accepted a k3d failure" >&2; exit 1; \
		fi; \
		grep -Fq 'Error 19' "$$stub/output" || { cat "$$stub/output"; exit 1; }

check-deploy-context:
	@bash scripts/tests/deploy-context.sh

check-ci-snapshot:
	@bash scripts/tests/ci-snapshot.sh

check-build-image:
	@bash scripts/tests/build-image.sh

check-image-reports:
	@bash scripts/tests/image-reports.sh

check-vulnerable-image: ci-cache
	@bash scripts/tests/vulnerable-image.sh

check-signing:
	@bash scripts/tests/signing.sh

check-signed-image:
	@bash scripts/tests/signed-image.sh

check-publish:
	@bash scripts/tests/publish-image.sh

check-published-image: registry
	@bash scripts/tests/published-image.sh

check-attack:
	@bash scripts/tests/attack.sh

attack:
	@bash attacks/run-attack.sh $(ATTACKS)

signing-key:
	@bash scripts/signing-key.sh create

signing-ready:
	@bash scripts/signing-key.sh check >/dev/null

ci: signing-ready buildkit ci-cache
	@set -e; CI_BRANCH=$$(bash scripts/ci-branch.sh); export CI_BRANCH; \
		$(RUN_PIPELINE); \
		digest=$$(bash scripts/sign-image.sh); \
		bash scripts/publish-image.sh "$$CI_BRANCH" "$$digest"

ci-attack: MAKEOVERRIDES =
ci-attack:
	@unset $${!COSIGN_@} $${!SIGSTORE_@} $${!SIGNING_@}; $(MAKE) --no-print-directory ci-run TALLY_ATTACK=true

ci-run: buildkit ci-cache
	cd -- "$${PIPELINE_SOURCE:-.}" && $(RUN_PIPELINE)

buildkit:
	@bash scripts/ci-resources.sh buildkit

ci-cache:
	@bash scripts/ci-resources.sh cache

ci-clean:
	@bash scripts/ci-resources.sh clean

db:
	docker compose up -d --wait db

run: db
	./app/mvnw -f app spring-boot:run -Dspring-boot.run.profiles=dev

test:
	@host=$$(docker context inspect "$$DOCKER_CONTEXT" --format '{{.Endpoints.docker.Host}}') && \
		DOCKER_HOST="$$host" ./app/mvnw -f app verify

registry:
	@bash scripts/ci-resources.sh registry

cluster: registry
	@docker network inspect tally-net >/dev/null 2>&1 || docker network create tally-net >/dev/null
	@members=$$(docker network inspect tally-net --format '{{range .Containers}}{{println .Name}}{{end}}') && \
		{ grep -qx tally-registry <<< "$$members" || docker network connect tally-net tally-registry; }
	@host=$$(docker context inspect "$$DOCKER_CONTEXT" --format '{{.Endpoints.docker.Host}}') && export DOCKER_HOST="$$host" && \
		clusters=$$(k3d cluster list --no-headers) && \
		{ grep -q '^tally[[:space:]]' <<< "$$clusters" || k3d cluster create --config deploy/k3d/cluster.yaml --kubeconfig-switch-context=false --wait; }
	@kubectl --context k3d-tally cluster-info

cluster-down:
	@host=$$(docker context inspect "$$DOCKER_CONTEXT" --format '{{.Endpoints.docker.Host}}') && \
		DOCKER_HOST="$$host" k3d cluster delete tally
	@networks=$$(docker network ls --filter 'name=^tally-net$$' --format '{{.Name}}') && \
		if [ "$$networks" = tally-net ]; then \
			members=$$(docker network inspect tally-net --format '{{range .Containers}}{{println .Name}}{{end}}') || exit $$?; \
			if grep -qx tally-registry <<< "$$members"; then docker network disconnect tally-net tally-registry || exit $$?; fi; \
			docker network rm tally-net >/dev/null; \
		fi

up:
	@./scripts/up.sh

down:
	@./scripts/down.sh

smoke:
	@./scripts/smoke.sh

load:
	@./scripts/load.sh

deploy demo:
	@echo "Not implemented yet."
	@exit 1
