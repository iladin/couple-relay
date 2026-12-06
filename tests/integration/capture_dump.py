#!/usr/bin/env python3
"""Flatten what obs/tests/capture_server.py stored into one JSON document.

usage: capture_dump.py <capture-dir>
  {"spans":  [{name, trace, span, parent, kind, status, attrs{}, events[], resource{}}],
   "sentry": [<event payload>...], "files": N}

Reads NNNN.otlp (OTLP/JSON only; protobuf files are counted but not parsed)
and NNNN.sentry (envelopes). Files are ordered by capture sequence.
"""
import json, os, sys

STATUS = {0: "UNSET", 1: "OK", 2: "ERROR",
          "STATUS_CODE_UNSET": "UNSET", "STATUS_CODE_OK": "OK", "STATUS_CODE_ERROR": "ERROR"}


def val(v):
    for k in ("stringValue", "boolValue", "doubleValue"):
        if k in v:
            return v[k]
    if "intValue" in v:
        return int(v["intValue"])
    return v


def attrs(lst):
    return {a["key"]: val(a["value"]) for a in lst or []}


def main(d):
    spans, sentry, files = [], [], 0
    for name in sorted(os.listdir(d)):
        path = os.path.join(d, name)
        raw = open(path, "rb").read()
        if name.endswith(".otlp"):
            files += 1
            try:
                doc = json.loads(raw)
            except ValueError:
                continue
            for rs in doc.get("resourceSpans", []):
                res = attrs(rs.get("resource", {}).get("attributes"))
                for ss in rs.get("scopeSpans", []):
                    for sp in ss.get("spans", []):
                        spans.append({
                            "name": sp.get("name"), "trace": sp.get("traceId"),
                            "span": sp.get("spanId"), "parent": sp.get("parentSpanId", ""),
                            "kind": sp.get("kind"),
                            "status": STATUS.get(sp.get("status", {}).get("code", 0), "?"),
                            "attrs": attrs(sp.get("attributes")), "resource": res,
                            "events": [{"name": e.get("name"), "attrs": attrs(e.get("attributes"))}
                                       for e in sp.get("events", [])]})
        elif name.endswith(".sentry"):
            files += 1
            lines = raw.split(b"\n")
            i = 1
            while i + 1 < len(lines):
                try:
                    hdr = json.loads(lines[i])
                except ValueError:
                    break
                if hdr.get("type") == "event":
                    sentry.append(json.loads(lines[i + 1]))
                i += 2
    json.dump({"spans": spans, "sentry": sentry, "files": files}, sys.stdout)


if __name__ == "__main__":
    main(sys.argv[1])
