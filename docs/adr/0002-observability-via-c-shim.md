# ADR 0002: Observability through a C++ shim with a C API

- Status: Accepted
- Date: 2026-12-06

## Context

We want OpenTelemetry traces and Sentry error and crash reporting. Both SDKs are C++ or C libraries, and there is no COBOL SDK. The server already calls libc `read` and `write` from COBOL with `CALL`, so calling C from COBOL is a proven path with gcobol.

## Decision

Put all SDK code in a small C++ library, `libobs`, in `obs/`, exposing a plain C API (`obs_init`, `obs_request_begin`, `obs_attr_str`, `obs_attr_int`, `obs_event`, `obs_request_end`, `obs_shutdown`, later `obs_error`). COBOL calls it with `CALL "obs_..."`. The business logic stays in COBOL.

The shim owns privacy: an attribute allowlist enforced in C++ means note text, mood, `wants`, `about` and tokens never leave the process. The shim is a no-op when no OTEL or Sentry configuration is present. `obs/` has its own CMake build, because it needs `opentelemetry-cpp` and Sentry Native (fetched with `FetchContent`); see ADR 0003.

## Consequences

- COBOL sources stay free of SDK details, and a build without the shim still works.
- The C ABI is the stable seam; the shim can be rewritten without touching COBOL.
- Two languages and a CMake sub-build are added to the repository.
- Sentry's OTLP endpoint drops span events, so errors and crashes go through Sentry Native, not OTLP.
- Privacy rules live in one place and can be unit-tested there.
