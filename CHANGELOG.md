# Changelog

Release dates are the dates of the tagged commits (v1.4.0: the intended release date).

## v1.4.1 — 2026-12-14 (intended release date)

### Added

- `hextet-lg healthcheck --backends` reports enabled backend `/summary` reachability as JSON while retaining the existing application-only healthcheck exit behavior.

## v1.4.0 — 2026-12-12

### Breaking changes

- **The container runs as UID/GID 65532:65532** (was 10001:10001). Anything the container reads or writes must be accessible to 65532: configuration, community definitions, branding and CA files must be readable, and a volume or host directory used for the persistent ASN cache (`/var/lib/hextet-lg`) must be writable. Existing volumes and bind mounts owned by 10001 stop being writable.
- **The image is now `scratch`**: it contains only the static binary and the public CA bundle. There is no shell, `wget` or other utility, so `docker exec hextet-lg sh` or `wget` no longer work, and a Compose `healthcheck` that calls `wget` reports the container unhealthy.
- The image no longer needs a `/tmp` tmpfs.

### Changed

- Native `hextet-lg healthcheck [--ready]` subcommand replaces `wget` as the image health check. It probes the configured listener over loopback and checks `/healthz` (or `/readyz`) for HTTP 200 `ok`, as before. The Compose files no longer override the image health check.
- `examples/config.example.yaml` now sets `server.listen: "[::]:8080"` (IPv4 and IPv6). Existing configurations are unchanged; Go already serves `0.0.0.0:8080` on both families, and a specific address selects one family.
- `scripts/deploy.sh` checks readiness with the new subcommand, falling back to `wget` for older images.
- Outbound TLS and private CA trust (`SSL_CERT_DIR`), and the container runtime settings, are documented in `docs/SECURITY.md`.

### Added

- `scripts/container-test.sh`: container runtime regression test (process identity and privileges, IPv4/IPv6, private CA, ASN DNS, restart, shutdown), run in CI on pull requests and `main`.

### Upgrade

1. Give UID 65532 read access to configuration, community, branding and CA files without making them world-readable: group 65532 with mode 0640 (0750 for directories), or an ACL such as `setfacl -R -m u:65532:rX DIR`. Files that are already readable by 65532 need nothing. Under rootless Docker the host UID is a subordinate ID, so see "Container runtime" in `docs/SECURITY.md`.
2. If `asn_enrichment.cache.persist` is on, fix ownership of the cache location before starting the new image. For a named volume: `docker run --rm -v VOLUME:/data --entrypoint chown alpine -R 65532:65532 /data`, or for a bind mount `chown -R 65532:65532 /host/dir`. The cache is only a cache: deleting it is also safe. New named volumes need nothing.
3. Remove any `healthcheck:` override that uses `wget` or a shell from your Compose file, and the `/tmp` tmpfs if you like. Custom ones may use `["CMD", "/hextet-lg", "healthcheck"]`.
4. Pull the new image by digest and recreate the container (`scripts/deploy.sh upgrade` does this and keeps a rollback image).

To roll back to v1.3.x, restore 10001 ownership of the ASN cache volume or directory (or delete it) and restore any health check override.

## v1.3.0 — 2026-12-09

- Allow a configurable Cymru-compatible DNS zone for ASN metadata, retaining Team Cymru as the default. Persisted caches are scoped to the configured zone.
- Accept unavailable ASN metadata fields, including `NA` values.
- Update the Alpine base image to 3.25.

## v1.2.8 — 2026-11-25

- Refine neighbor address handling and add ASN visibility checks to the HTTP security tests.
- Clarify CI, release and testing documentation.

## v1.2.7 — 2026-11-20

- Improve the layout of search tools and copy actions.
- CI builds the amd64 image on pushes to `main`.

## v1.2.6 — 2026-11-20

- Fix URL handling for the copy button.

## v1.2.5 — 2026-11-20

- Add route snapshots, with live and snapshot links, and refine the Copy link controls.
- Add `examples/compose.yaml` for the published image; clarify documentation.

## v1.2.1 – v1.2.4 — 2026-11-12

- Release workflow and documentation changes only.

## v1.2.0 — 2026-11-12

- Prevent caller-supplied BGP path map data from scheduling ASN lookups.
- Report neighbor-list and session-summary backend outcomes independently on the Neighbors page.
- Add post-1.0 security audit documentation and regression coverage; CI validates release packaging on pull requests.

## v1.1.1 — 2026-11-11

- Add the BGP path map, with horizontal and vertical layouts; refine navigation and route details.

## v1.1.0 — 2026-11-11

- Embed the example configuration (`--print-config`) and add the BSD-2-Clause licence.
- Add session view, history and route display tests.

## v1.0.0 — 2026-11-10

- Initial release.
