#!/usr/bin/env python3
"""Capture harness: a fake OTLP/HTTP collector and a fake Sentry ingest.

Every POST body is stored verbatim in --out as NNNN.otlp / NNNN.sentry
(gzip is transparently decoded). Prints "PORT=<n>" on stdout once listening.
Modes (global, via --mode): ok (default), blackhole (reads the request and
never answers; proves telemetry cannot stall the relay), slow:<ms>.
Stop with SIGTERM. Stdlib only.
"""
import argparse, gzip, itertools, os, signal, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

counter = itertools.count(1)


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        if self.headers.get("Transfer-Encoding", "").lower() == "chunked":
            body = b""
            while True:
                size = int(self.rfile.readline().strip() or b"0", 16)
                if size == 0:
                    self.rfile.readline()
                    break
                body += self.rfile.read(size)
                self.rfile.readline()
        else:
            body = self.rfile.read(n)
        if body[:2] == b"\x1f\x8b":
            body = gzip.decompress(body)
        kind = "otlp" if self.path.startswith("/v1/") else ("sentry" if "/envelope" in self.path else "other")
        i = next(counter)
        with open(os.path.join(self.server.out, "%04d.%s" % (i, kind)), "wb") as f:
            f.write(body)
        with open(os.path.join(self.server.out, "%04d.meta" % i), "w") as f:
            f.write("%s %s\n%s\n" % (self.command, self.path, self.headers.get("Content-Type", "")))
        mode = self.server.mode
        if mode == "blackhole":
            time.sleep(30)
            return
        if mode.startswith("slow:"):
            time.sleep(int(mode[5:]) / 1000.0)
        ctype = self.headers.get("Content-Type", "application/json")
        out = b"{}" if "json" in ctype or kind == "sentry" else b""
        self.send_response(200)
        self.send_header("Content-Type", "application/json" if out else ctype)
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--port", type=int, default=0)
    ap.add_argument("--mode", default="ok")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    srv = ThreadingHTTPServer(("127.0.0.1", a.port), H)
    srv.daemon_threads = True
    srv.out, srv.mode = a.out, a.mode
    signal.signal(signal.SIGTERM, lambda *_: threading.Thread(target=srv.shutdown).start())
    print("PORT=%d" % srv.server_address[1], flush=True)
    srv.serve_forever(poll_interval=0.05)


if __name__ == "__main__":
    main()
