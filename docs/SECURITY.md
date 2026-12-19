# Security policy and deployment

## Reporting a vulnerability

Please use GitHub's private vulnerability reporting feature for this repository when it is available. If it is unavailable, contact the maintainers privately before public disclosure; do not report suspected vulnerabilities in public issues or pull requests. Include the affected release, impact, and a reproducible description, but do not include production credentials or private backend data.

## Deployment security

Hextet LG provides application-level controls for untrusted browser input and backend data. Those controls do not secure the host, network, reverse proxy, OpenBGPD instance, or a public deployment by themselves. Operators must protect those parts of the deployment.

### Public access

Terminate TLS at a maintained reverse proxy and configure HSTS there. Keep the application's plain HTTP listener on a private interface or network reachable only by that proxy. Apply per-client request rate limits and connection limits at the proxy: Hextet LG's built-in limiter sees the proxy as its direct peer, and forwarded client identity headers are intentionally ignored.

The source-checkout `compose.yaml` publishes port 8080 on all host interfaces by default. The published-image example at `examples/compose.yaml` binds it to loopback. Do not expose the application port directly to the public internet beside the proxy. Bind it to loopback when the proxy runs on the same host, or use a private container network. For IPv4 and IPv6 access, publish A and AAAA records and have the proxy listen on both families. The proxy-to-application and application-to-backend links may use IPv4; the application handles IPv4 and IPv6 route data independently of the visitor's connection family.

### Backend and management interfaces

The configured bgplgd API is an unauthenticated management interface. Restrict it to the Hextet LG host or its private application network, and restrict BGP port 179 to intended peers. Do not publish either interface broadly. Keep backend URLs and credentials, if any are used by surrounding infrastructure, out of public configuration and logs.

The optional Prometheus metrics listener is separate from the public HTTP listener and is not published by either Compose file. Bind it to a management interface and allow scrapes only from trusted monitoring systems. Do not put it on a public listener or rely on forwarded headers for protection.

Keep runtime YAML, branding assets, and community definitions readable only by the operator and the application. Compose mounts configuration read-only; preserve that property in other deployment methods.

Application security properties and trust boundaries are described in the [architecture guide](ARCHITECTURE.md). They do not secure a deployment by themselves. Proxy configuration, TLS certificates, firewall policy, container runtime, host patching, dependency and image vulnerability status, and the reachability of backend and metrics interfaces remain deployment responsibilities. Test those controls in the actual environment.

### Container runtime

Hextet LG runs no external programs and opens no raw sockets: it makes HTTP(S) requests to the configured `bgplgd` backends and, if enabled, DNS lookups. It needs no Linux capabilities. The runtime image is Debian 13 Distroless `static:nonroot`, contains the static binary and public CA bundle, runs as UID/GID `65532:65532`, and has no shell or networking utilities. Both Compose files add these runtime controls, which are not image defaults; keep them in other deployments:

```yaml
read_only: true
cap_drop: [ALL]
security_opt: ["no-new-privileges:true"]
```

The root filesystem needs no writable path or `/tmp`. Mounted configuration, community definitions, branding and CA files must be readable, and need not be writable, by UID 65532: keep them owned by root or the operator with group 65532 and mode `0640` (`0750` for directories), or grant UID 65532 read access with an ACL (`setfacl -R -m u:65532:rX DIR`), rather than making them world-readable. If `asn_enrichment.cache.persist` is enabled, mount a volume at `/var/lib/hextet-lg` (a new named volume gets the right owner; a bind mount must be owned by 65532).

The image health check is `hextet-lg healthcheck` (`--ready` for `/readyz`); run it with `docker exec hextet-lg /hextet-lg healthcheck`. It reads the listen address from `/etc/hextet-lg/config.yaml`; if the server runs with another `--config`, pass the same `--config` to the health check (a Compose `healthcheck` override).

`server.listen: "[::]:8080"` accepts IPv4 and IPv6, as does `0.0.0.0:8080`. A specific address binds one family. Docker must have IPv6 enabled for IPv6 clients to reach the container.

Rootless Docker has **not been tested**; all checks used a rootful daemon. The application needs no capability or privileged port a rootless daemon withholds, but treat support as unverified. Container UID 65532 maps to a subordinate host UID there (the start of the daemon user's `/etc/subuid` range plus 65531), so set group or ACL access for that host UID, or set ownership from inside a container (`docker run --rm -v DIR:/d --entrypoint chown alpine -R 65532 /d`), which applies the daemon's mapping.

### Outbound TLS and CA trust

HTTPS backends are verified against the image's public CA bundle with Go's standard `crypto/x509`; hostname verification cannot be disabled. To also trust a private CA, mount a directory of PEM files read-only and set `SSL_CERT_DIR` (the public bundle stays in effect; `SSL_CERT_FILE` also works). The image embeds no private CA and needs no rebuild:

```yaml
environment:
  SSL_CERT_DIR: /etc/hextet-lg/ca
volumes:
  - ./ca:/etc/hextet-lg/ca:ro
```

Only the application makes TLS connections. DNS enrichment uses plain DNS through the container's resolver.

### Optional DNS enrichment

ASN descriptions query the Cymru-compatible DNS zone configured by `asn_enrichment.zone` (default `asn.cymru.com`); PTR enrichment uses DNS reverse lookups. The zone accepts an optional trailing dot. Custom zones do not fall back to Team Cymru. Persisted ASN cache entries are scoped to the zone; changing zones discards the previous zone's entries. Enabling either feature discloses eligible visible ASNs or next-hop addresses to the configured resolver and the relevant DNS operators. Lookups are asynchronous and bounded. Status endpoints read cached results only and do not initiate lookups. Both enrichment features are optional and disabled by default.
