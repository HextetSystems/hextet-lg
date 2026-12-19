# Testing

The default test suite uses mock backends and does not require a running OpenBGPD service or external network access. Gitea Actions is the sole CI platform. It runs the standard checks below, builds and smoke-tests the linux/amd64 Distroless image, and validates the release asset scripts. Release-tag builds keep standalone linux/amd64 and linux/arm64 archives, then verify the container executable matches the amd64 release archive byte-for-byte.

## Standard checks

From the repository root:

```sh
go fmt ./...
go mod verify
go vet ./...
go build ./cmd/hextet-lg
go test ./...
go test -race ./...
node --test internal/web/testdata/*.test.js
```

Tests are organized by package and feature. HTTP tests use local mock backends; fixtures that represent backend responses are sanitized to documentation addresses, private ASNs, and placeholder descriptions. Do not commit real backend responses or production data.

## Container runtime test

`scripts/container-test.sh IMAGE` runs in Gitea CI. It needs Docker, `openssl` and the `curlimages/curl` and `python` images (`PROBE_IMAGE`, `FIXTURE_IMAGE`). With `cap_drop: ALL`, `no-new-privileges` and a read-only root it uses isolated networks and local fixtures (a TLS bgplgd stand-in signed by a throwaway CA, and a Cymru-style DNS responder) and checks:

- UID/GID, `CapEff`, `CapBnd`, `NoNewPrivs` and the read-only root from `/proc`;
- the native health check, `healthcheck --ready`, `healthcheck --backends`, `/healthz` and `/readyz` over IPv4 and IPv6 with the shipped default listener, loopback-only listeners, and an IPv4-only network;
- routes from IPv4 and IPv6 HTTPS backends through a private CA (`SSL_CERT_DIR`), and a reported failure without it;
- ASN metadata over IPv4 and IPv6 DNS, and the persisted ASN cache on a fresh volume;
- restart, `SIGTERM` exit 0, and cleanup.

It contacts no public service and does not cover rootless Docker. The runtime uses Debian 13 Distroless `static:nonroot`; it has no shell or external networking utilities. The application uses Go's static resolver, standard HTTP/TLS stack and native healthcheck executable. The cache directory is owned by UID 65532 in the image so fresh volumes can be initialized by Docker.

## Optional browser checks

The browser regression and security tests use Playwright with Chromium. Playwright is not a project dependency; install it outside the repository:

```sh
export PLAYWRIGHT_DIR=/path/outside/the/repository
npm install --prefix "$PLAYWRIGHT_DIR" playwright
npx --prefix "$PLAYWRIGHT_DIR" playwright install chromium
NODE_PATH="$PLAYWRIGHT_DIR/node_modules" HEXTET_LG_BROWSER=1 \
  go test -v ./internal/web -run Browser
```

These tests start the application in-process with mock backends. They cover browser history, search controls, responsive layouts, themes, disclosures, and security behavior without contacting a live router. Without `HEXTET_LG_BROWSER=1` or a usable Playwright installation, the browser tests are skipped; report skips as skips, not passes.

## Optional live compatibility check

The live check can compare the application with a configured OpenBGPD backend. Run it only against a backend you are authorized to query. It sends read-only `GET` requests; route probes are sent only when you explicitly provide them, so choose a small number of known, bounded queries.

```sh
HEXTET_LG_LIVE=1 \
HEXTET_LG_LIVE_CONFIG=/path/to/config.yaml \
go test ./internal/web -run TestLiveOpenBGPD -count=1 -v
```

Optionally set `HEXTET_LG_LIVE_PREFIXES` or `HEXTET_LG_LIVE_ASNS` to provide route probes, and `HEXTET_LG_LIVE_EXPECT_VERSION` to select the expected OpenBGPD release. The test loads the named configuration without writing it and disables optional enrichment and metrics in memory. It reports unavailable or unsupported backend behavior as a limitation, and does not log backend addresses or response bodies.
