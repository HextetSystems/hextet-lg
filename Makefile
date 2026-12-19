GO ?= go
BINARY ?= hextet-lg
BUILD_DIR ?= build
# renovate: datasource=go depName=golang.org/x/vuln
GOVULNCHECK_VERSION ?= v1.10.0

.PHONY: all build run test coverage vet fmt fmt-check tidy verify race govulncheck release-binary-check github-release-check clean help docker release-check snapshot

all: build

build:
	$(GO) build -o $(BUILD_DIR)/$(BINARY) ./cmd/hextet-lg

run:
	$(GO) run ./cmd/hextet-lg

test:
	$(GO) test ./...

race:
	$(GO) test -race ./...

coverage:
	$(GO) test -coverprofile=coverage.out ./...
	$(GO) tool cover -func=coverage.out

vet:
	$(GO) vet ./...

fmt:
	$(GO) fmt ./...

fmt-check:
	@test -z "$$($(GO) fmt ./...)" || { echo 'Go files need formatting; run make fmt'; exit 1; }

tidy:
	$(GO) mod tidy

verify:
	@test -z "$$($(GO) fmt ./...)" || { echo 'Go files need formatting; run make fmt'; exit 1; }
	$(GO) mod tidy -diff
	$(GO) mod verify

govulncheck:
	$(GO) run golang.org/x/vuln/cmd/govulncheck@$(GOVULNCHECK_VERSION) ./...

release-binary-check:
	scripts/test-fetch-release-binary.sh

github-release-check:
	scripts/test-github-release.sh

docker: ## build the local development image hextet-lg:local (version "dev")
	docker build --target source-image --build-arg REVISION=$$(git rev-parse HEAD 2>/dev/null || echo unknown) --build-arg CREATED=$$(date -u +%Y-%m-%dT%H:%M:%SZ) -t hextet-lg:local .

release-check: ## validate .goreleaser.yaml
	goreleaser check

snapshot: ## local GoReleaser build into dist/; publishes nothing
	goreleaser release --snapshot --clean

clean:
	rm -rf $(BUILD_DIR) dist coverage.out

help:
	@awk 'BEGIN {FS = ":.*##"} /^[a-zA-Z0-9_-]+:.*##/ {printf "%-12s %s\n", $$1, $$2}' $(MAKEFILE_LIST)
