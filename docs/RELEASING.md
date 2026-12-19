# Releasing and deploying Hextet LG

Releases are produced by **GoReleaser Community Edition** (`.goreleaser.yaml`) and run only by **Gitea Actions**. Gitea hosts source, release archives and the primary container image. The workflow copies verified release assets to GitHub Releases and publishes the same amd64 image to GHCR. See [Gitea Actions operations](../.gitea/GITEA.md) for runner, credential, acceptance and production migration details.

## Versioning

Versions are [Semantic Versions](https://semver.org) and **Git tags are the only source of the build version**: `vMAJOR.MINOR.PATCH` for a stable release, `vMAJOR.MINOR.PATCH-rc.1` (any `-prerelease` suffix) for a prerelease. GoReleaser generates release notes from Git commits since the previous tag using the sorting and filters in `.goreleaser.yaml`. The manually maintained `CHANGELOG.md` is informational and is not a release gate.

| Build | How | `hextet-lg version` | Image |
|---|---|---|---|
| Development | `go build`, `go run`, `make build` | `dev`, with the commit and time Go embeds when built inside a Git checkout (`-dirty` if modified), else `unknown` | – |
| Local image | `docker compose build`, `make docker` | `dev` with the commit passed by `make docker` | `hextet-lg:local` (mutable, never a release) |
| Snapshot | `make snapshot` / `goreleaser release --snapshot --clean` | snapshot version derived from the current Git state | local only; no image is pushed |
| Prerelease | tag `vX.Y.Z-rc.1` | `vX.Y.Z-rc.1` | matching version and `:sha-<commit>`; **never** `:latest`; GitHub Release marked *pre-release* |
| Stable | tag `vX.Y.Z` | `vX.Y.Z` | matching version and `:sha-<commit>`; newest stable release also advances `X.Y`, `X` and `latest` |

`hextet-lg version` prints:

```text
hextet-lg vX.Y.Z
commit: abc1234
built: 2026-11-10T00:00:00Z
go: go1.27.5
```

The same values appear in the `listening` log record, the `org.opencontainers.image.*` labels (`version`, `revision` = full commit, `created`) and the `hextet_lg_build_info{version,revision,go_version} 1` metric (one series). The `go:` line is the toolchain that built the binary.

## Building

Requirements: Go 1.27.5 (the version in `go.mod`). Docker with Buildx is needed for image builds; GoReleaser v2 (CI pins `v2.20.6`) for release builds and snapshots.

```sh
go build ./cmd/hextet-lg && ./hextet-lg version   # development binary
make docker                                       # local image hextet-lg:local (development version)
goreleaser check                                  # validate .goreleaser.yaml
make snapshot                                     # local release build into dist/; publishes nothing, needs no credentials
```

A snapshot produces, in `dist/`:

```text
hextet-lg_<version>_linux_amd64.tar.gz
hextet-lg_<version>_linux_arm64.tar.gz
checksums.txt                        # SHA-256, verify with: cd dist && sha256sum -c checksums.txt
```

Snapshots build standalone archives locally and publish nothing. Each release executable embeds the example YAML, printable with `hextet-lg --print-config`; archives also include `README.md`, `INSTALL.md`, `examples/config.example.yaml`, the public operator guides, community examples and any `LICENSE*` file. Architecture, release-process, testing and Compose examples remain in the repository and are not packaged. Runtime configuration is never packaged: the archive file list is an explicit allow-list. The archive version omits the leading `v` (for example, `vX.Y.Z` becomes `hextet-lg_X.Y.Z_linux_amd64.tar.gz`). `dist/` is ignored by Git.

Binaries are static (`CGO_ENABLED=0`, `-trimpath`) for linux/amd64 and linux/arm64. Version, commit and build time are injected by GoReleaser with linker flags (`internal/version`).
The build date is an input, so builds with different dates are not expected to be byte-identical. Compare checksums from the same published release rather than assuming independently timed builds match.

## Container image

One `Dockerfile` defines a Debian 13 Distroless `static:nonroot` runtime with the public CA bundle, UID/GID 65532, native `HEALTHCHECK`, port 8080 and `--config /etc/hextet-lg/config.yaml`. The builder and runtime images are digest-pinned. Runtime compatibility is covered by the container test in [Testing](TESTING.md): the app uses Go's static resolver and HTTP/TLS implementation and invokes no external commands. The image contains no shell or networking utilities.

* `source-image`: built from checked-out source, used by Compose, `make docker` and CI.
* `release-image`: copies the verified amd64 executable from the GoReleaser archive. CI verifies its SHA-256, so the release image contains the **same binary** as the release archive.

Only one linux/amd64 container is published; standalone archives remain available for linux/amd64 and linux/arm64. Buildx builds on the native runner without QEMU. The image is pushed to `git.hextet.net/hextetsystems/hextet-lg` and `ghcr.io/hextetsystems/hextet-lg` from the same local image ID.

| Tag | Meaning | Mutable? |
|---|---|---|
| `git.hextet.net/hextetsystems/hextet-lg:X.Y.Z` and `ghcr.io/hextetsystems/hextet-lg:X.Y.Z` | release | treat as stable, but a registry tag can be re-pushed |
| `…:sha-<7 hex>` | the exact commit | built once per commit |
| `…:latest` | newest **stable** release | moves; never use for production or rollback |
| `…@sha256:<digest>` | one exact manifest | **immutable; use this in production** |

Labels: `org.opencontainers.image.{title,description,source,url,documentation,licenses,version,revision,created}`. The `licenses` label is `BSD-2-Clause`.

## CI/CD

**`.gitea/workflows/ci.yml`** is the sole CI workflow and runs on pull requests and pushes to `main`. It does not contact a live OpenBGPD service or private network. It runs formatting, module verification, build, vet, Go and race tests, JavaScript tests, govulncheck, release script regression checks, GoReleaser configuration validation, then builds and smoke-tests one linux/amd64 container. jq, OpenSSL, Node.js and Docker CLI/Buildx are installed and preflighted before their first use.

The Gitea runner must use the `debian-13` label and have Docker access. Each job explicitly installs and verifies command-line utilities it relies on; the runner image is not assumed to contain jq.

**`.gitea/workflows/release.yml`** runs only for pushed tags matching `v*`:

1. `release`: validates tag format and ancestry, runs CI-grade checks (including explicit jq preflight in this release-only job), then builds and publishes the two standalone archives and checksums to Gitea.
2. `github-release`: downloads Gitea assets, checks their checksums and copies those exact files to a GitHub draft release before verifying and publishing it.
3. `image`: downloads and verifies the Gitea amd64 archive, builds one Distroless image from the executable, checks image architecture and executable SHA-256, runs the hardened container test, then pushes that image to both registries. The registry login secrets must have package write access.

Actions are pinned to commit SHAs. Gitea is authoritative; GitHub Actions and Dependabot have been removed. Review organization secret visibility and the write scopes listed in [Gitea Actions operations](../.gitea/GITEA.md) before the first release.

### Cutting a release (maintainer)

```sh
git switch main && git pull --ff-only
# Wait for successful Gitea CI on this exact main commit.
git tag -s vX.Y.Z -m "Hextet LG vX.Y.Z"     # annotated and signed
git push gitea vX.Y.Z                         # starts the Gitea release workflow
```

Use `-rc.N` for candidates. Verify the Gitea and GitHub release assets and both registry images, then run the candidate against staging before cutting a stable tag from the accepted commit. Do not move or re-push a tag. Follow the acceptance and rollback steps in [Gitea Actions operations](../.gitea/GITEA.md).

## Deployment

### Standalone

Download and verify the archive, install the binary, create the configuration from the example, run it.

```sh
sha256sum -c --ignore-missing checksums.txt
tar xzf hextet-lg_<version>_linux_amd64.tar.gz
cp examples/config.example.yaml /etc/hextet-lg/config.yaml   # then set backend URLs
./hextet-lg version
./hextet-lg --config /etc/hextet-lg/config.yaml
```

The process logs JSON to stderr and shuts down gracefully on SIGTERM/SIGINT (`server.shutdown_grace`, default 40 s).

### Docker Compose

`compose.yaml` selects the image with `HEXTET_LG_IMAGE` (default `hextet-lg:local`, the development workflow). Private configuration stays in the ignored `configs/config.docker.yaml`, mounted read-only; nothing here changes it, the listener port (8080), the unpublished metrics listener, the security restrictions (non-root, read-only root, `cap_drop: ALL`, `no-new-privileges`, `pids_limit`), the health check or `stop_grace_period: 45s`. Put the selection in an untracked `.env` (see `.env.example`) or the shell:

```sh
HEXTET_LG_IMAGE=ghcr.io/hextetsystems/hextet-lg@sha256:<digest> docker compose up -d --no-build --pull never
```

Find the digest with `docker buildx imagetools inspect` against either registry and the candidate version tag. Pin production deployments by digest.

### Upgrade and rollback

The **local tag `hextet-lg:local` is mutable and is not a rollback reference**: it is moved by every `docker compose build`, and the image a running container was created from can already be gone from the local store. The rollback target is therefore always the *image ID of the running container*, preserved under a fresh, immutable local tag before replacement.

`scripts/deploy.sh` automates this with native Compose commands:

```sh
scripts/deploy.sh status                                    # running image id, labels, digest, ports, history
scripts/deploy.sh upgrade ghcr.io/hextetsystems/hextet-lg@sha256:<digest> --dry-run
scripts/deploy.sh upgrade ghcr.io/hextetsystems/hextet-lg@sha256:<digest>     # asks for confirmation (or --yes)
scripts/deploy.sh rollback                                  # back to the image the last upgrade replaced
scripts/deploy.sh rollback hextet-lg:rollback-20261110T051903Z   # or to an explicit image
```

`upgrade` refuses to run without an explicit image, validates the Compose configuration and that the target exists (pulling it, or checking the registry in a dry run), prints old and new image id, version and digest, tags the running image as `hextet-lg:rollback-<UTC time>`, recreates the one service with `docker compose up -d --no-build --no-deps --pull never`, then waits for the Docker health check and `/readyz`, checks that only 8080 is published and that the public listener answers `/metrics` with 404, and reports whether logs are structured. If any required check fails it rolls back automatically (use `--no-auto-rollback` to keep the failed container for inspection) and exits non-zero. On success it records the selection in `.env` (`HEXTET_LG_IMAGE=…`) so that a later plain `docker compose up` does not silently revert, and appends to `.deploy-state/history.tsv`. It never touches `configs/`, builds, prunes or deletes images. If the running container's image is no longer in the local store it stops and explains; `--preserve-current` then snapshots the running container with `docker commit` as the rollback image. Expect a short outage while the container is stopped and recreated (up to the 45 s grace period, typically a few seconds when idle).

The same steps by hand:

```sh
# 1. record and preserve what is running
docker inspect hextet-lg --format 'image={{.Image}} configured={{.Config.Image}}'
docker tag <image id from above> hextet-lg:rollback-$(date -u +%Y%m%dT%H%M%SZ)
# 2. select and check the target
export HEXTET_LG_IMAGE=ghcr.io/hextetsystems/hextet-lg@sha256:<digest>
docker pull "$HEXTET_LG_IMAGE" && docker compose config -q
# 3. replace
docker compose up -d --no-build --no-deps --pull never hextet-lg
# 4. verify
docker compose ps                                   # (healthy)
docker exec hextet-lg /hextet-lg healthcheck --ready
docker port hextet-lg                               # only 8080/tcp
docker logs --tail 5 hextet-lg                      # JSON lines
# 5. roll back if needed
HEXTET_LG_IMAGE=hextet-lg:rollback-<time> docker compose up -d --no-build --no-deps --pull never hextet-lg
```

Rollback images are never deleted automatically; remove old `hextet-lg:rollback-*` and `hextet-lg:replaced-*` tags yourself when they are no longer needed.

## Operations summary

* **Configuration**: runtime YAML is private and ignored by Git; `examples/config.example.yaml` is the documented example. Backend URLs come only from YAML.
* **Health**: `/healthz` (liveness, independent of backends) and `/readyz` (503 once shutdown begins); the image defines the health check (`hextet-lg healthcheck`).
* **Metrics**: optional (`metrics.enabled`), separate listener, never published by Compose; scrape from a collector on a shared Docker network.
* **Logging**: JSON on stderr (`logging.level`, `logging.format`), never including queries, prefixes, ASNs, headers, client addresses or backend URLs.
* **Shutdown**: SIGTERM, `server.shutdown_grace` (40 s) below the 45 s `stop_grace_period`.
