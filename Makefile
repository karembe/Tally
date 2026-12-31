SHELL := /bin/bash

export DOCKER_CONTEXT ?= default

REGISTRY_IMAGE := registry:2.8.3@sha256:a3d8aaa63ed8681a604f1dea0aa03f100d5895b6a58ace528858a7b332415373

TOOLS := java mvn go docker kubectl helm k3d terraform ansible gitleaks semgrep trivy syft cosign \
         kyverno argocd k6 pre-commit gitlab-ci-local awslocal

.PHONY: help check-tools check check-teardown check-deploy-context ci hooks db run test registry cluster cluster-down up down smoke load deploy demo

help:
	@echo "Tally"
	@echo "  make check-tools  Verify local prerequisites"
	@echo "  make hooks        Install pre-commit hooks"
	@echo "  make ci           Run the GitLab pipeline locally"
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

check: check-teardown check-deploy-context ci

check-teardown:
	@set -e; stub=$$(mktemp -d); trap 'rm -rf "$$stub"' EXIT; \
		printf '%s\n' '#!/bin/sh' 'exit 19' > "$$stub/k3d"; chmod +x "$$stub/k3d"; \
		if PATH="$$stub:$$PATH" LC_ALL=C $(MAKE) --no-print-directory down > "$$stub/output" 2>&1; then \
			echo "make down accepted a k3d failure" >&2; exit 1; \
		fi; \
		grep -Fq 'Error 19' "$$stub/output" || { cat "$$stub/output"; exit 1; }

check-deploy-context:
	@bash scripts/tests/deploy-context.sh

ci:
	gitlab-ci-local --privileged --shell-executor-no-image --shell-isolation --variable TALLY_LOCAL_CI=true --variable "DOCKER_CONTEXT=$$DOCKER_CONTEXT"

db:
	docker compose up -d --wait db

run: db
	./app/mvnw -f app spring-boot:run -Dspring-boot.run.profiles=dev

test:
	@host=$$(docker context inspect "$$DOCKER_CONTEXT" --format '{{.Endpoints.docker.Host}}') && \
		DOCKER_HOST="$$host" ./app/mvnw -f app verify

registry:
	@docker container inspect tally-registry >/dev/null 2>&1 || docker run -d --name tally-registry --restart unless-stopped \
		-p 127.0.0.1:5000:5000 -v tally-registry:/var/lib/registry $(REGISTRY_IMAGE) >/dev/null
	@docker start tally-registry >/dev/null
	@timeout 20s bash -c 'until docker exec tally-registry wget -q -T 2 -O /dev/null http://127.0.0.1:5000/v2/; do sleep 1; done' || \
		{ echo "tally-registry did not become ready" >&2; exit 1; }
	@echo "registry up on localhost:5000"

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
