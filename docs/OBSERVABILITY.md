# Observability shim (`libobs`)

`obs/` holds `libobs`, a C++ library with a plain C API that the COBOL server
calls for OpenTelemetry traces and Sentry errors/crashes. It implements
Phases 2 and 3 of `docs/MODERNIZATION.md` under ADR-001 (process per request).
The COBOL server is **not** wired to it yet; `obs/examples/call_obs.cbl` proves
the COBOL to C++ to OTLP path.

## Layout

| Path | What |
|---|---|
| `obs/include/obs.h` | The C API (documented in the header). |
| `obs/src/core.*` | Allowlist, traceparent parser, scrubbing. No dependencies. |
| `obs/src/obs.cpp` | C API entry points. Becomes `libobs.so`. |
| `obs/src/backend_*.cpp` | OTel and Sentry backends. Become `libobs_backend.so`. |
| `obs/tests/` | GoogleTest suites, benchmark, driver, `capture_server.py` harness. |
| `obs/examples/call_obs.cbl` | COBOL program calling the API. |
| `deploy/otel-collector.yaml` | Collector config (OTLP in, spanmetrics, exporters). |

Two shared libraries, on purpose. `libobs.so` (40 KB) has no SDK dependencies.
When telemetry is unconfigured nothing else is loaded, so a request pays about
0.05 ms of process start-up. When `SENTRY_DSN` or an OTLP endpoint/file is set,
`obs_init` `dlopen`s `libobs_backend.so` (OpenTelemetry, protobuf, Sentry,
libcurl) from the same directory (override: `OBS_BACKEND_LIB=/path`). If that
library is missing the shim stays disabled; it never fails a request.

## Build

```sh
export S=/path/to/scratch
export PATH=$S/gcc15/bin:$PATH LD_LIBRARY_PATH=$S/gcc15/lib64   # gcc 15 / gcobol
sudo apt-get install -y libcurl4-openssl-dev libprotobuf-dev protobuf-compiler \
     libgtest-dev python3 cmake
cmake -S obs -B $S/obs-build/main -DOBS_FETCH_DEPS=ON
nice -n 10 cmake --build $S/obs-build/main -j2
ctest --test-dir $S/obs-build/main --output-on-failure
```

* **Pinned SDKs (FetchContent):** opentelemetry-cpp `v1.30.0`, sentry-native
  `0.17.7` (override with `-DOBS_OTEL_TAG=` / `-DOBS_SENTRY_TAG=`). GoogleTest
  comes from `libgtest-dev` or falls back to FetchContent `v1.15.2`.
* **`OBS_FETCH_DEPS`:** `OFF` (default) tries `find_package(opentelemetry-cpp)`
  and `find_package(sentry)` first (Ubuntu 26.04 ships
  `opentelemetry-cpp-dev`) and fetches whatever is missing. `ON` always
  fetches. The find_package branch is **untested** on this 24.04 box; the
  fetch branch is what the tests ran against.
* Only the pieces needed are built: OTLP/HTTP and OTLP file exporters, no
  gRPC, Prometheus, Zipkin, examples or tests. Sentry uses the `inproc` backend
  (no crashpad, breakpad or helper process) and the `curl` transport
  (`-DOBS_SENTRY_TRANSPORT=none` to drop curl).
* A cold fetch build of both SDKs took about 10 minutes on 2 CPUs.
* `-DOBS_WITH_OTEL=OFF` / `-DOBS_WITH_SENTRY=OFF` build a backend without that SDK.

## Linking from COBOL (the proven link line)

gcobol is a GCC front end. `libobs` is C++, so link `libstdc++` explicitly:

```sh
gcobol -o call_obs obs/examples/call_obs.cbl \
       -L$S/obs-build/main -lobs -lstdc++ -Wl,-rpath,$S/obs-build/main
```

At run time `libgcobol.so.1` must be findable (`LD_LIBRARY_PATH=$S/gcc15/lib64`
here). CMake does the same through `obs/examples/CMakeLists.txt` when
`gcobol` is on `PATH`. Verified with gcobol 15.1 / g++ 15.1.

Rules learned while proving it:

1. **Keys and names need a terminator.** `obs_attr_*`, `obs_span_begin`,
   `obs_event` and the `code` of `obs_error` take a bare pointer, so declare
   them with a `Z` literal: `01 K PIC X(11) VALUE Z"mcp.method".` (gcobol
   supports `Z"..."`.) Space-padded names also work. Values, the traceparent
   and error messages take explicit lengths and need no terminator.
2. **Every function returns `int` 0.** gcobol copies a called function's C
   return value into `RETURN-CODE`. With `void` functions the example exited
   with random statuses (96, 176, 224). The shim therefore returns 0 always;
   still `MOVE 0 TO RETURN-CODE` before `STOP RUN` if other calls precede it.
3. Call shapes: `CALL "obs_init"`; `CALL "obs_request_begin" USING BY REFERENCE
   TP BY VALUE TP-LEN`; `CALL "obs_attr_str" USING BY REFERENCE K BY REFERENCE V
   BY VALUE N`; `CALL "obs_attr_int" USING BY REFERENCE K BY VALUE N`, where `N`
   is `BINARY-LONG-LONG` for `obs_attr_int` and `BINARY-LONG` for lengths;
   `CALL "obs_request_end" USING BY VALUE 200 BY VALUE IS-ERR`.
4. Call `obs_shutdown` before `STOP RUN` (it flushes and closes Sentry).

## Configuration (environment only)

| Variable | Meaning |
|---|---|
| `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` | Full traces URL, e.g. `http://127.0.0.1:4318/v1/traces`. |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | Base URL; `/v1/traces` is appended. |
| `OBS_OTLP_FILE` | Write OTLP JSON lines to this path instead (no network). Takes precedence. |
| `OBS_OTLP_PROTOCOL` | `http/protobuf` (default) or `http/json`. Prefer protobuf: JSON cost about 45 ms more per process in the measurements below. |
| `OBS_EXPORT_TIMEOUT_MS` | Export timeout, default and maximum 250. |
| `OTEL_SERVICE_NAME` | Default `couple-relay`. |
| `OTEL_RESOURCE_ATTRIBUTES` | `k=v,k=v` resource attributes. |
| `SENTRY_DSN` | Enables Sentry. |
| `SENTRY_ENVIRONMENT` | e.g. `home` or `ci`. |
| `OBS_RELEASE` | Release string; default `couple-relay@<git sha at build>`. |
| `OBS_SENTRY_DB` | Sentry inproc run directory; default `/tmp/couple-relay-sentry-<uid>`. |
| `OBS_BACKEND_LIB` | Explicit path to `libobs_backend.so`. |
| `OBS_SENTRY_DEBUG` | Any value: Sentry SDK debug logging on stderr. |

**No-op guarantee.** With none of `SENTRY_DSN`, the two OTLP endpoint
variables and `OBS_OTLP_FILE` set, `obs_init` does four `getenv` calls and
returns; every other function tests one flag and returns; no library is loaded.

**Latency protection.** Spans export synchronously through a
SimpleSpanProcessor (one local POST per ended span, so two POSTs for a request
with one child span). The exporter has no retries and a circuit breaker: the
first failed or timed-out export disables the rest for that process. A dead
collector therefore costs at most one timeout (250 ms), usually zero
(connection refused is instant). Sentry's shutdown wait is also capped at 250 ms.

## Behaviour of the API

* `obs_request_begin` starts a `relay.request` server span, parented to a valid
  W3C `traceparent` if given. Malformed, all-zero-id, uppercase-hex, version
  `ff`, wrong-length version `00` values are ignored and a new trace starts.
  Trailing space/CR/LF padding is tolerated. A not-sampled flag is honoured.
* `obs_span_begin/end` create child spans (LIFO); `obs_request_end` closes any
  left open, sets `http.response.status_code`, and sets error status when
  `is_error` or status >= 500.
* `obs_event` is a span event (OTel) and a breadcrumb (Sentry). Child span
  starts are breadcrumbs too.
* `obs_error(code, message, len)`: span status ERROR plus an `exception` span
  event, and a Sentry error event (fingerprint = `code`, tag `relay.error.code`,
  context `trace` with `trace_id` and `span_id`, tags `trace_id`/`span_id`).
  `sentry-native` 0.17 has no `sentry_set_trace`, so the correlation uses the
  `trace` context and tags. Use it for unexpected conditions only (storage I/O,
  bad config, impossible states). Validation errors returned to clients are
  normal traffic and must not be reported.
* The logs signal is not used: `obs_event` covers the breadcrumb need and
  avoids building the logs SDK and exporter.
* Crashes: the `inproc` handler records a crash event carrying the same context
  and sends it (at once or at next start). COBOL line symbolication of crash
  stacks (Phase 3 "done when") is **not verified here**.

## Privacy

Enforced in the shim, not by callers:

1. **Allowlist.** `obs_attr_str` and `obs_attr_int` accept only: `mcp.method`,
   `mcp.tool`, `mcp.protocol_version`, `relay.caller`, `relay.note_id`,
   `relay.box`, `relay.result_count`, `http.request.method`,
   `http.response.status_code`, `http.route`, `user_agent.original`,
   `relay.store.records`, `relay.error.code`. Anything else is dropped silently
   and counted (`obs_dropped_attrs()`). Pass the configured caller **name** for
   `relay.caller`, never a token. Never put the URL path in `http.route`.
2. **Value scrubbing.** Allowed string values (max 256 bytes), error codes and
   messages, span and event names all pass through `scrub_string`:
   `/mcp/<token characters>` becomes `/mcp/[redacted]`, `Bearer <token>` becomes
   `Bearer [redacted]`. `obs_error` messages should still be fixed diagnostics,
   never note content.
3. **Sentry `before_send` and `on_crash`.** Remove `request`, `user` and
   `server_name`; recursively delete any key on the deny-list (token,
   authorization, cookie, password, secret, api_key, mood, wants, about, text,
   note, body, data, content, query_string, url, headers, ...,
   case-insensitive); scrub every string. `send_default_pii` does not exist in
   sentry-native for Linux (it never attaches user/IP data); the scrubber
   removes `user` anyway. Session tracking is off.
4. Tested with `test_core`, `test_sentry_scrub` and the capture tests, which
   assert that note text, mood, `/mcp/` tokens and non-allowlisted keys never
   appear in anything received by the fake collector or fake Sentry.

## Tests and the capture harness

`ctest` runs four suites:

| Suite | Proves |
|---|---|
| `core` | Allowlist, COBOL string handling, scrubbing, deny-list, traceparent (valid, malformed, all-zero ids, wrong version, padding). |
| `sentry_scrub` | The scrubber on real `sentry_value_t` event trees. |
| `noop` | With nothing configured: disabled, and under 50 us per request. |
| `capture` | Real processes against `tests/capture_server.py`. |

`capture_server.py` is a stdlib-only fake OTLP/HTTP collector plus fake Sentry
ingest (use DSN `http://<key>@127.0.0.1:<port>/1`); it stores every body (gzip
decoded) and has modes `ok`, `slow:<ms>` and `blackhole`. The capture suite
asserts: spans arrive (JSON and protobuf) with the parent trace id, child span
and attributes; allowlist drops; resource/service name from env; malformed
traceparent starts a new trace; file exporter writes OTLP JSON lines; a Sentry
event arrives with the same trace id, scrubbed, with release/environment and
breadcrumbs; a forced SIGSEGV yields a crash event; refused and blackholed
collectors do not block (bounded by 250 ms); and the COBOL example reaches the
collector.

## Measurements

2 shared CPUs, gcc 15.1, median of 40 process runs (`COBOL hello` = `STOP RUN`
only; the others run `call_obs`, which makes one root span, one child span,
five attribute calls):

| Case | Median | p95 |
|---|---|---|
| COBOL hello, no libobs | 1.7 ms | 1.9 ms |
| call_obs, no-op (nothing configured) | 1.7 ms | 1.8 ms |
| OTLP file exporter | 7.4 ms | 9.8 ms |
| OTLP/HTTP protobuf to local capture server | 8.6 ms | 11.2 ms |
| OTLP/HTTP JSON | 51.9 ms | 56.5 ms |
| Sentry init + close only (no event) | 5.6 ms | 7.3 ms |
| OTLP/HTTP + Sentry | 9.5 ms | 11.5 ms |
| driver with `obs_error` (OTLP + Sentry event) | 10.9 ms | 14.4 ms |

Enabled overhead is therefore about 7 ms median / 9.5 ms p95 over baseline for
OTLP/HTTP protobuf, inside ADR-001's 15 ms budget, though not by a wide
margin once Sentry is added (about 8 ms median, 10 ms p95). Almost all of it is
process-start cost (dynamic loading, protobuf and curl initialisation), which
is what a long-running server (Phase 5 option B) would remove. In-process
no-op cost: `bench_noop` measures about 0.012 us per request (9 calls) and
`test_noop` about 1 us for init+request+shutdown, against the 50 us limit.

## Not covered / owner actions

* Wiring the COBOL server to these calls, CI, and packaging are later waves.
* A real Sentry DSN, project and (optionally) Sentry OTLP endpoint/key are
  needed; the tests only use a fake endpoint. Nothing secret is in the repo.
* The `find_package` build branch (system `opentelemetry-cpp-dev` on 26.04) and
  the collector config (`otelcol validate`) were not run here.
* Sentry crash stacks pointing at COBOL source lines, and `sentry-cli` debug
  file upload, are Phase 3 spikes still to do.
* Sentry's OTLP endpoint drops span events; see `deploy/otel-collector.yaml`.
