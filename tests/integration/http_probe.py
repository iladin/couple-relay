#!/usr/bin/env python3
"""Send one HTTP request N times to 127.0.0.1:PORT and time each until the
server closes the connection (that is when the relay process has exited, so
telemetry export is included; curl's time_total stops at the last body byte).

usage: http_probe.py PORT METHOD PATH [--body STR] [--header 'K: V']... [--repeat N]
stdout: one line per request: "<status> <elapsed_ms> <body-bytes>"; with
--show-body the response body of the last request is printed after them.
"""
import argparse, socket, time

ap = argparse.ArgumentParser()
ap.add_argument("port", type=int)
ap.add_argument("method")
ap.add_argument("path")
ap.add_argument("--body", default="")
ap.add_argument("--header", action="append", default=[])
ap.add_argument("--repeat", type=int, default=1)
ap.add_argument("--show-body", action="store_true")
a = ap.parse_args()

body = a.body.encode()
head = "%s %s HTTP/1.1\r\nHost: 127.0.0.1:%d\r\n" % (a.method, a.path, a.port)
head += "".join(h + "\r\n" for h in a.header)
if body:
    head += "Content-Type: application/json\r\nContent-Length: %d\r\n" % len(body)
req = head.encode() + b"\r\n" + body
last = b""
for _ in range(a.repeat):
    t0 = time.perf_counter()
    s = socket.create_connection(("127.0.0.1", a.port), timeout=15)
    s.sendall(req)
    buf = b""
    while True:
        c = s.recv(65536)
        if not c:
            break
        buf += c
    s.close()
    ms = (time.perf_counter() - t0) * 1000
    status = buf.split(b" ", 2)[1].decode() if buf.startswith(b"HTTP/") else "0"
    last = buf.split(b"\r\n\r\n", 1)[-1]
    print(status, "%.2f" % ms, len(last))
if a.show_body:
    print(last.decode(errors="replace"))
