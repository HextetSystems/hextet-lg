#!/usr/bin/env bash
# Container runtime regression test for the production image.
#
# Usage: scripts/container-test.sh IMAGE
#
# Runs IMAGE with the recommended hardening (cap_drop ALL, no-new-privileges,
# read-only root filesystem) on an isolated dual-stack bridge network and
# checks identity, kernel-reported privileges, IPv4/IPv6 HTTP, outbound TLS
# with an extra private CA (SSL_CERT_DIR), ASN metadata over DNS, restart and
# graceful shutdown. Backends and DNS are local fixtures (scripts/container-
# fixtures.py); nothing contacts a public service. Needs only the Docker CLI
# and socket plus openssl: files travel through volumes, not host bind mounts.
set -euo pipefail

IMAGE=${1:?usage: $0 IMAGE}
PROBE_IMAGE=${PROBE_IMAGE:-curlimages/curl:8.24.0}
FIXTURE_IMAGE=${FIXTURE_IMAGE:-python:3.14-alpine}
HERE=$(cd "$(dirname "$0")" && pwd)
RUN_ID="lg-ct-$$-$RANDOM"
NET=$RUN_ID-net
NET4=$RUN_ID-net4
CFGVOL=$RUN_ID-config
FXVOL=$RUN_ID-fixtures
STATEVOL=$RUN_ID-state
APP=$RUN_ID-app
FX=$RUN_ID-fx
WORK=$(mktemp -d)
ZONE=asn.test
# Per-run IPv6 ULA subnet so concurrent CI jobs do not collide.
SUBNET6="fd$(printf '%02x' $((RANDOM % 256))):$(printf '%x' $((RANDOM % 65536))):$(printf '%x' $((RANDOM % 65536))):$(printf '%x' $((RANDOM % 65536)))::/64"

cleanup() {
	docker rm -f "$APP" "$FX" "$RUN_ID-seed" "$RUN_ID-neg" "$RUN_ID-v4" >/dev/null 2>&1 || true
	docker network rm "$NET" "$NET4" >/dev/null 2>&1 || true
	docker volume rm "$CFGVOL" "$FXVOL" "$STATEVOL" >/dev/null 2>&1 || true
	rm -rf "$WORK"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; docker logs "$APP" 2>&1 | tail -20 >&2 || true; exit 1; }
ok() { echo "ok: $*"; }

HARDEN=(--cap-drop ALL --security-opt no-new-privileges:true --read-only --network "$NET")
probe() { docker run --rm --network "$NET" "$PROBE_IMAGE" "$@"; }
ip_of() { docker inspect -f "{{(index .NetworkSettings.Networks \"$NET\").$2}}" "$1"; }

# Copy a host directory into a named volume (no bind mounts: works when the
# runner itself is a container using the host's Docker socket).
seed_volume() { # volume dir
	docker create --name "$RUN_ID-seed" -v "$1:/data" "$FIXTURE_IMAGE" >/dev/null
	docker cp "$2/." "$RUN_ID-seed:/data/"
	docker rm "$RUN_ID-seed" >/dev/null
}

# The listen address is whatever the shipped example configuration sets, so the
# test follows the documented default (dual-stack) rather than an override.
LISTEN=$(sed -n 's/^  listen: "\(.*:8080\)".*/\1/p' "$HERE/../examples/config.example.yaml" | head -n1)
[ "$LISTEN" = "[::]:8080" ] || fail "example configuration does not listen on [::]:8080 (got '$LISTEN')"

# --- fixtures: private CA, server certificate, config -----------------------
mkdir -p "$WORK/ca" "$WORK/fx" "$WORK/cfg/ca"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 \
	-subj "/CN=hextet-lg test CA" -keyout "$WORK/ca.key" -out "$WORK/cfg/ca/test-ca.crt" 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=backend4.test" \
	-keyout "$WORK/fx/server.key" -out "$WORK/server.csr" 2>/dev/null
printf 'subjectAltName=DNS:backend4.test,DNS:backend6.test\n' >"$WORK/san.ext"
openssl x509 -req -in "$WORK/server.csr" -CA "$WORK/cfg/ca/test-ca.crt" -CAkey "$WORK/ca.key" \
	-CAcreateserial -days 2 -extfile "$WORK/san.ext" -out "$WORK/fx/server.crt" 2>/dev/null
cp "$HERE/container-fixtures.py" "$WORK/fx/"
cp "$HERE/../internal/web/testdata/openbgpd93/rib-v4.json" "$HERE/../internal/web/testdata/openbgpd93/rib-v6.json" "$WORK/fx/"
chmod 0755 "$WORK/fx" "$WORK/cfg" "$WORK/cfg/ca"; chmod 0644 "$WORK"/fx/* "$WORK"/cfg/ca/*
cat >"$WORK/cfg/config.yaml" <<YAML
server:
  listen: "$LISTEN"
backends:
  - {id: v4, name: "IPv4 backend", location: "Test", url: "https://backend4.test:8443", enabled: true}
  - {id: v6, name: "IPv6 backend", location: "Test", url: "https://backend6.test:8443", enabled: true}
asn_enrichment:
  enabled: true
  zone: $ZONE
  cache: {persist: true}
YAML
sed 's/^  listen: .*/  listen: "127.0.0.1:8080"/' "$WORK/cfg/config.yaml" >"$WORK/cfg/config-v4.yaml"
sed 's/^  listen: .*/  listen: "[::1]:8080"/' "$WORK/cfg/config.yaml" >"$WORK/cfg/config-v6.yaml"
chmod 0644 "$WORK"/cfg/*.yaml

docker network create --ipv6 --subnet "$SUBNET6" "$NET" >/dev/null || fail "cannot create dual-stack network"
docker volume create "$CFGVOL" >/dev/null; docker volume create "$FXVOL" >/dev/null
seed_volume "$CFGVOL" "$WORK/cfg"; seed_volume "$FXVOL" "$WORK/fx"

docker run -d --name "$FX" --network "$NET" -v "$FXVOL:/fx:ro" "$FIXTURE_IMAGE" \
	python /fx/container-fixtures.py /fx /fx/server.crt /fx/server.key "$ZONE" >/dev/null
for i in $(seq 1 30); do docker logs "$FX" 2>&1 | grep -q '^ready' && break; sleep 1; [ "$i" -lt 30 ] || fail "fixture server not ready"; done
FX4=$(ip_of "$FX" IPAddress); FX6=$(ip_of "$FX" GlobalIPv6Address)
[ -n "$FX4" ] && [ -n "$FX6" ] || fail "fixture container lacks IPv4 ($FX4) or IPv6 ($FX6) address"

# DNS server for the ASN lookups: $1 is the fixture's IPv4 or IPv6 address.
start_app() { # dns-address
	docker run -d --name "$APP" "${HARDEN[@]}" -v "$CFGVOL:/etc/hextet-lg:ro" -v "$STATEVOL:/var/lib/hextet-lg" \
		-e SSL_CERT_DIR=/etc/hextet-lg/ca --dns "$1" \
		--add-host "backend4.test:$FX4" --add-host "backend6.test:$FX6" \
		--health-interval 1s --health-start-period 0s --health-retries 30 "$IMAGE" >/dev/null
}

# Poll the image's own health check; fail explicitly on timeout.
wait_healthy() {
	local i status=unknown
	for i in $(seq 1 60); do
		status=$(docker inspect -f '{{.State.Health.Status}}' "$APP")
		[ "$status" = healthy ] && return 0
		[ "$(docker inspect -f '{{.State.Running}}' "$APP")" = true ] || fail "container exited while waiting for health"
		sleep 1
	done
	fail "timed out waiting for healthy (last status: $status)"
}

expect_body() { # host-literal path expected
	local got
	got=$(probe -s -m 20 "http://$1:8080$2") || fail "GET $1$2 failed"
	case "$got" in *"$3"*) ;; *) fail "GET $1$2 did not contain '$3'; got: ${got:0:300}" ;; esac
}

# Image defaults, as built (not runtime controls).
[ "$(docker image inspect -f '{{.Config.User}}' "$IMAGE")" = 65532:65532 ] || fail "image user is not 65532:65532"
docker create --name "$RUN_ID-seed" "$IMAGE" >/dev/null
docker cp "$RUN_ID-seed:/etc/ssl/certs/ca-certificates.crt" - | tar -tf - >/dev/null || fail "public CA bundle missing from image"
docker rm "$RUN_ID-seed" >/dev/null
ok "image default user is 65532:65532 and ships the public CA bundle (Distroless)"
docker run --rm "${HARDEN[@]}" "$IMAGE" version >/dev/null || fail "version failed under hardened settings"

start_app "$FX4"
wait_healthy
ok "image health check (native healthcheck subcommand) reports healthy"
docker exec "$APP" /hextet-lg healthcheck --ready || fail "healthcheck --ready failed"
docker exec "$APP" /hextet-lg healthcheck --backends >/dev/null || fail "healthcheck --backends failed"
if docker run --rm "${HARDEN[@]}" -v "$CFGVOL:/etc/hextet-lg:ro" "$IMAGE" healthcheck >/dev/null 2>&1; then fail "healthcheck passed with nothing listening"; fi
ok "healthcheck --ready passes; healthcheck fails when nothing is listening"

# Runtime identity of the actual process, read via a probe sharing its PID namespace.
status=$(docker run --rm --pid "container:$APP" "$PROBE_IMAGE" grep -E '^(Uid|Gid|CapEff|CapBnd|NoNewPrivs):' /proc/1/status)
echo "$status" | grep -qE '^Uid:[[:space:]]+65532[[:space:]]+65532[[:space:]]+65532[[:space:]]+65532$' || fail "process UID is not 65532: $status"
echo "$status" | grep -qE '^Gid:[[:space:]]+65532[[:space:]]+65532[[:space:]]+65532[[:space:]]+65532$' || fail "process GID is not 65532: $status"
echo "$status" | grep -qE '^CapEff:[[:space:]]+0+$' || fail "effective capabilities not empty: $status"
echo "$status" | grep -qE '^CapBnd:[[:space:]]+0+$' || fail "bounding capabilities not empty: $status"
echo "$status" | grep -qE '^NoNewPrivs:[[:space:]]+1$' || fail "no-new-privileges not set: $status"
[ "$(docker inspect -f '{{.HostConfig.ReadonlyRootfs}}' "$APP")" = true ] || fail "root filesystem is not read-only"
docker run --rm --pid "container:$APP" "$PROBE_IMAGE" awk '$5=="/" {print $6}' /proc/1/mountinfo | grep -qE '(^|,)ro(,|$)' || fail "root mount is not read-only in the kernel"
ok "process runs as 65532:65532 with no capabilities, no-new-privileges, read-only rootfs (no /tmp needed)"

# Public listener over IPv4 and IPv6.
ip4=$(ip_of "$APP" IPAddress); ip6=$(ip_of "$APP" GlobalIPv6Address)
[ -n "$ip4" ] && [ -n "$ip6" ] || fail "container lacks IPv4 ($ip4) or IPv6 ($ip6) address"
for h in "$ip4" "[$ip6]"; do
	[ "$(probe -s -m 5 "http://$h:8080/healthz")" = ok ] || fail "/healthz via $h did not return ok"
	[ "$(probe -s -m 5 "http://$h:8080/readyz")" = ok ] || fail "/readyz via $h did not return ok"
	[ "$(probe -s -o /dev/null -w '%{http_code}' -m 5 "http://$h:8080/metrics")" = 404 ] || fail "/metrics exposed via $h"
done
ok "/healthz and /readyz over IPv4 ($ip4) and IPv6 ($ip6); /metrics not public"

# Explicit single-family listeners (loopback, so only the native healthcheck can
# reach them). The image health check reads the default configuration path, so
# probe with the same --config the server was started with, and check that the
# other family's configuration does not pass.
for fam in v4 v6; do
	other=v6; [ "$fam" = v6 ] && other=v4
	docker run -d --name "$RUN_ID-v4" "${HARDEN[@]}" -v "$CFGVOL:/etc/hextet-lg:ro" \
		"$IMAGE" --config "/etc/hextet-lg/config-$fam.yaml" >/dev/null
	for i in $(seq 1 30); do
		docker exec "$RUN_ID-v4" /hextet-lg healthcheck --config "/etc/hextet-lg/config-$fam.yaml" >/dev/null 2>&1 && break
		sleep 1; [ "$i" -lt 30 ] || fail "$fam listener never passed healthcheck --config config-$fam.yaml"
	done
	if docker exec "$RUN_ID-v4" /hextet-lg healthcheck --config "/etc/hextet-lg/config-$other.yaml" >/dev/null 2>&1; then
		fail "healthcheck for config-$other.yaml passed against the $fam listener"
	fi
	docker rm -f "$RUN_ID-v4" >/dev/null
done
docker network create "$NET4" >/dev/null
docker run -d --name "$RUN_ID-v4" --cap-drop ALL --security-opt no-new-privileges:true --read-only --network "$NET4" \
	-v "$CFGVOL:/etc/hextet-lg:ro" --health-interval 1s --health-start-period 0s "$IMAGE" >/dev/null
for i in $(seq 1 30); do
	[ "$(docker inspect -f '{{.State.Health.Status}}' "$RUN_ID-v4")" = healthy ] && break
	sleep 1; [ "$i" -lt 30 ] || fail "default listener never became healthy on an IPv4-only network"
done
docker rm -f "$RUN_ID-v4" >/dev/null
ok "healthcheck --config follows explicit 127.0.0.1 and [::1] listeners (and rejects the other); default listener is healthy on an IPv4-only network"

# Outbound TLS to a backend with a private CA, per backend address family.
expect_body "$ip4" "/?type=prefix&q=198.51.100.0/24&backend=v4" "198.51.100.0/24"
expect_body "[$ip6]" "/?type=prefix&q=2001:db8:100::/48&backend=v6" "2001:db8:100::/48"
ok "routes returned over verified TLS from the IPv4 and IPv6 backends (SSL_CERT_DIR private CA)"

# Without the extra CA the same backend must fail verification, not look empty.
docker run --rm --name "$RUN_ID-neg" "${HARDEN[@]}" -v "$CFGVOL:/etc/hextet-lg:ro" \
	--add-host "backend4.test:$FX4" --add-host "backend6.test:$FX6" -d "$IMAGE" >/dev/null
negip=$(ip_of "$RUN_ID-neg" IPAddress)
for i in $(seq 1 30); do probe -sf -m 2 "http://$negip:8080/healthz" >/dev/null && break; sleep 1; [ "$i" -lt 30 ] || fail "negative-control app did not start"; done
got=$(probe -s -m 20 "http://$negip:8080/?type=prefix&q=198.51.100.0/24&backend=v4")
case "$got" in *"Could not query the backend"*) ;; *) fail "untrusted private CA did not produce a backend failure: ${got:0:200}" ;; esac
case "$got" in *">198.51.100.0/24<"*) fail "route returned although the private CA was not trusted" ;; esac
docker rm -f "$RUN_ID-neg" >/dev/null
ok "certificate verification is enforced: untrusted private CA is reported as a backend failure, not an empty result"

# ASN metadata via the configurable Cymru-compatible zone, resolved through DNS
# on the fixture's IPv4 address. The route page schedules the lookup; the
# status endpoint is cache-only, so poll it.
poll_asn() { # host-literal
	local i got
	for i in $(seq 1 20); do
		got=$(probe -s -m 5 "http://$1:8080/asn-status?asn=131073,131074")
		case "$got" in *TEST-AS-ONE*TEST-AS-TWO*) return 0 ;; esac
		sleep 1
	done
	fail "ASN metadata not resolved via $ZONE; last answer: ${got:0:200}"
}
expect_body "$ip4" "/?type=prefix&q=198.51.100.0/24&backend=v4" "198.51.100.0/24"
poll_asn "$ip4"
ok "ASN metadata resolved from configured zone $ZONE over IPv4 DNS"

# Restart: same container, new process, probed again.
pid_before=$(docker inspect -f '{{.State.Pid}}' "$APP")
docker restart -t 15 "$APP" >/dev/null
[ "$(docker inspect -f '{{.State.Pid}}' "$APP")" != "$pid_before" ] || fail "restart did not start a new process"
wait_healthy
ip6=$(ip_of "$APP" GlobalIPv6Address)
expect_body "[$ip6]" "/?type=prefix&q=2001:db8:100::/48&backend=v6" "2001:db8:100::/48"
ok "restarted process serves routes"

# Graceful shutdown: SIGTERM must exit 0 well inside the grace period.
docker stop -t 15 "$APP" >/dev/null
[ "$(docker inspect -f '{{.State.ExitCode}}' "$APP")" = 0 ] || fail "app did not exit 0 on SIGTERM"
ok "SIGTERM shutdown exits 0"
docker run --rm -v "$STATEVOL:/s:ro" --entrypoint sh "$FIXTURE_IMAGE" -c 'test -s /s/asn-cache.json' \
	|| fail "ASN cache was not persisted to the state volume"
ok "persisted ASN cache written to /var/lib/hextet-lg as 65532 (fresh named volume)"

# Recreate with DNS over IPv6 only. Drop the persisted cache so the answer must
# come from a real lookup.
docker rm "$APP" >/dev/null
docker volume rm "$STATEVOL" >/dev/null
start_app "$FX6"
wait_healthy
ip6=$(ip_of "$APP" GlobalIPv6Address)
expect_body "[$ip6]" "/?type=prefix&q=2001:db8:100::/48&backend=v6" "2001:db8:100::/48"
poll_asn "[$ip6]"
ok "recreated container resolves ASN metadata over IPv6 DNS"

echo "All container runtime checks passed for $IMAGE"
