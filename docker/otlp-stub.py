#!/usr/bin/env python3
"""Stub OTLP/HTTP collector for docker/smoke.sh: accepts any POST, answers 200 with
an empty body (a valid empty ExportTraceServiceResponse) and appends "<path> <bytes>"
to a file. Usage: otlp-stub.py PORT LOGFILE"""
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        self.rfile.read(n)
        with open(sys.argv[2], "a") as f:
            f.write(f"{self.path} {n}\n")
        self.send_response(200)
        self.send_header("Content-Type", "application/x-protobuf")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, *args):
        pass


ThreadingHTTPServer(("0.0.0.0", int(sys.argv[1])), Handler).serve_forever()
