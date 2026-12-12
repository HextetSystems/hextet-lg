#!/usr/bin/env python3
"""Local test targets for scripts/container-test.sh (standard library only).

Serves, with no external network access:
  * an HTTPS bgplgd stand-in on [::]:8443 that answers GET /rib from the
    sanitized fixtures (IPv6 prefixes get rib-v6.json, others rib-v4.json);
  * a UDP DNS responder on port 53 (IPv4 and IPv6) that answers Cymru-style
    ASN TXT queries for AS<n>.<zone> with documentation/private-ASN data.

Usage: container-fixtures.py FIXTURE_DIR CERT KEY ZONE
"""
import http.server
import socket
import ssl
import struct
import sys
import threading
import urllib.parse

fixtures, cert, key, zone = sys.argv[1:5]
zone = zone.strip(".").lower()
# The fixtures use private ASNs, which ASN enrichment (correctly) skips, so the
# served routes are rewritten to these enrichment-eligible numbers.
ASNS = {131073: "TEST-AS-ONE Example One", 131074: "TEST-AS-TWO Example Two"}
REWRITE = {b"64501": b"131073", b"64502": b"131074"}


class Backend(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        if u.path != "/rib":
            self.send_error(404)
            return
        q = urllib.parse.parse_qs(u.query).get("prefix", [""])[0]
        name = "rib-v6.json" if ":" in q else "rib-v4.json"
        with open(f"{fixtures}/{name}", "rb") as f:
            body = f.read()
        for old, new in REWRITE.items():
            body = body.replace(old, new)
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


class Server6(http.server.ThreadingHTTPServer):
    address_family = socket.AF_INET6
    # Accept IPv4-mapped connections too.
    def server_bind(self):
        self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        super().server_bind()


def dns_reply(pkt):
    ident, flags, qd = struct.unpack("!HHH", pkt[:6])
    i = 12
    labels = []
    while pkt[i]:
        labels.append(pkt[i + 1 : i + 1 + pkt[i]].decode().lower())
        i += pkt[i] + 1
    qtype = struct.unpack("!H", pkt[i + 1 : i + 3])[0]
    question = pkt[12 : i + 5]
    name = ".".join(labels)
    txt = None
    if qtype == 16 and name.endswith("." + zone) and name.startswith("as"):
        n = name[2 : -len(zone) - 1]
        if n.isdigit() and int(n) in ASNS:
            txt = f"{n} | ZZ | test | 2000-01-01 | {ASNS[int(n)]}".encode()
    if txt is None:
        return struct.pack("!HHHHHH", ident, 0x8183, 1, 0, 0, 0) + question  # NXDOMAIN
    rdata = bytes([len(txt)]) + txt
    answer = b"\xc0\x0c" + struct.pack("!HHIH", 16, 1, 60, len(rdata)) + rdata
    return struct.pack("!HHHHHH", ident, 0x8400, 1, 1, 0, 0) + question + answer


def serve_dns(family, addr):
    s = socket.socket(family, socket.SOCK_DGRAM)
    if family == socket.AF_INET6:
        s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
    s.bind((addr, 53))
    while True:
        data, peer = s.recvfrom(512)
        try:
            s.sendto(dns_reply(data), peer)
        except Exception:
            pass


for fam, addr in ((socket.AF_INET, "0.0.0.0"), (socket.AF_INET6, "::")):
    threading.Thread(target=serve_dns, args=(fam, addr), daemon=True).start()

ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(cert, key)
srv = Server6(("::", 8443), Backend)
srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
print("ready", flush=True)
srv.serve_forever()
