# ADR 0001: Keep process-per-request and fit SDK costs within it

- Status: Accepted
- Date: 2026-12-06

## Context

The server starts one process per request: socat forks `./relay` per connection and `flock` serializes access to `relay.dat`. SDKs assume a long-lived process. Sentry Native writes a local database on startup, and OpenTelemetry batch exporters flush on a timer, which a process that lives for milliseconds never reaches.

## Decision

Keep process-per-request, and make the SDK costs fit within it:

- Sentry Native uses the `inproc` backend: a signal handler with no helper daemon, so startup stays cheap.
- OpenTelemetry uses a `SimpleSpanProcessor` with an OTLP/HTTP exporter pointed at a collector on localhost. At about 1 to 3 ms per export, this costs one local POST per request, and nothing waits on the internet.
- The fallback is the OTLP file exporter plus the collector's `otlpjsonfile` receiver, which puts no network on the request path.
- The observability shim is a no-op when telemetry isn't configured. No DSN or endpoint means zero behavior change, so tests, offline use and GnuCOBOL builds keep working.

## Consequences

- The simple, robust runtime model stays: no shared in-process state, a crash affects one request, and per-connection sandboxing stays possible (systemd socket activation, see Phase 5 of the modernization plan).
- Every request pays SDK initialization and one synchronous local export. This cost must be measured, not assumed.
- The store cannot be cached in memory across requests; the two-pass file read per request remains.
- A local OpenTelemetry collector becomes a deployment dependency when telemetry is on.

## Exit criterion

If measured p95 latency with telemetry is more than 15 ms above the baseline, re-open this decision. The alternative is a long-running server, with `accept()` moved into the shim and the COBOL request handler called per connection.
