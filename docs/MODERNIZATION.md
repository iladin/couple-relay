# Modernization plan

**Goal:** keep the COBOL core and wrap it in the engineering practices you'd expect from a well-run service today. That means measured test coverage, OpenTelemetry traces, Sentry error and crash reporting, reproducible builds, a hardened supply chain and one-command deploys.

**Approach:** the COBOL stays the business logic. Everything that needs an SDK goes into a small C++ **observability shim** (`libobs`) with a plain C API, which COBOL calls with `CALL "obs_..."`. The server already calls libc `read` and `write` this way, so this is a proven path, not a new technique.

## Signs of a modern codebase, and where we stand

| Sign | What it means | Today |
|---|---|---|
| Reproducible build | A clean machine (or Codespace) builds and tests with one command, using pinned toolchains | Partial: Makefile, unpinned apt packages |
| Fast, layered tests | Unit tests for logic, integration tests for the protocol, conformance tests against the spec | Integration only (61 end-to-end checks) |
| Measured coverage | Coverage reported on every PR and gated so it can't drop | None |
| Fuzzing | Untrusted input parsers fuzzed continuously | None, even though the server parses raw HTTP and JSON |
| Observability | Traces, metrics and logs in OpenTelemetry format, correlated by trace id | None |
| Error tracking | Crashes and unexpected errors reported with stack traces and release info | None |
| Health and uptime | A health endpoint and an external uptime check | None |
| Supply-chain hygiene | Pinned actions, dependency updates, SBOM, signed build provenance, vulnerability scanning | Actions pinned to tags only |
| Container and IaC deploy | Versioned image plus a compose file or unit files that recreate production | Manual systemd copy steps |
| Release process | Semantic versions, changelog generated from conventional commits, tagged releases | None |
| Contributor experience | Devcontainer, pre-commit hooks, linters, CONTRIBUTING, SECURITY, templates | README and docs only |
| Recorded decisions | ADRs for choices that are hard to reverse | None |

## Facts this plan rests on

These were checked against the gcobol 15.1 build used for testing:

- **Coverage on COBOL source lines works.** `gcobol --coverage` with `gcov` and `gcovr` reports hits per `.cbl` line. Two requests covered 68% of 494 lines. gcovr writes Cobertura XML, which Codecov and GitHub summaries accept.
- **gcobol has runtime exception checks.** The front end has `-fcobol-exceptions`. Its exact effect on bounds and size checks still needs testing (see Phase 1).
- **Ubuntu 26.04 packages most of the toolchain.** It has `gcobol`, `opentelemetry-cpp-dev`, `gcovr` and `afl++`. Sentry Native isn't packaged, so it gets built with CMake `FetchContent`.
- **Sentry's OTLP endpoint takes traces and logs** (`/api/<project>/integration/otlp/v1/traces`), but it drops span events. Exceptions attached to spans won't become Sentry issues. That's why errors and crashes go through the Sentry Native SDK, not OTLP.
- **MCP has an official conformance suite:** `npx @modelcontextprotocol/conformance server --url ...`.

## The central design decision (ADR-001)

**Context:** today the server starts one process per request. SDKs assume a long-lived process: Sentry Native writes a local database on startup, and OTel batch exporters flush on a timer.

**Decision:** keep process-per-request, and make the SDK costs fit within it:

- Sentry Native uses the `inproc` backend: a signal handler with no helper daemon, so startup stays cheap.
- OTel uses a `SimpleSpanProcessor` with an OTLP/HTTP exporter pointed at a **collector on localhost**. At about 1–3 ms per export, it costs one local POST per request, and nothing waits on the internet.
- The fallback is the OTLP **file** exporter plus the collector's `otlpjsonfile` receiver, which means no network at all on the request path.
- The shim is a **no-op when telemetry isn't configured**. No DSN or endpoint means zero behavior change, so tests, offline use and GnuCOBOL builds keep working.

**Exit criterion:** if measured p95 latency with telemetry is more than 15 ms above the baseline, re-open the decision. The alternative is a long-running server, with `accept()` moved into the shim (Phase 5).

## Phases

The phases are ordered: each depends on the ones before it.

### Phase 0: Foundations (about 1–2 days)

Make the repo easy and safe to work in before adding moving parts.

- **Build:** switch to **CMake** (C, C++, and COBOL through a custom command), with `make` kept as a thin wrapper. Add presets for `dev`, `coverage`, `fuzz` and `release`.
- **Dev environment:** add `.devcontainer/` based on `ubuntu:26.04` with gcobol, gcovr, AFL++ and opentelemetry-cpp, so it works in Codespaces with one click.
- **Pre-commit hooks:** `shellcheck`, `shfmt`, `actionlint`, `yamllint`, `clang-format` (for the shim), `editorconfig-checker` and `gitleaks`.
- **Workflows:** pin every action to a commit SHA and add Dependabot for `github-actions`, `docker` and `npm` (conformance tooling).
- **Repo files:** add `CONTRIBUTING.md`, `SECURITY.md`, `CODEOWNERS`, issue and PR templates, and `docs/adr/` containing ADR-001.
- **Releases:** conventional commits plus **release-please** for versioning, `CHANGELOG.md` and GitHub Releases. The server reports its version in `serverInfo.version`, stamped at build time.
- **Branch protection on `main`:** CI required, linear history.

**Done when** a fresh Codespace runs `make test`, everything passes, and a release PR appears after a `feat:` commit.

### Phase 1: Tests and coverage (about 3–4 days)

- **Coverage:** add a `coverage` preset that builds with `--coverage -O0 -g`, runs the end-to-end suite, then runs `gcovr --cobertura` and uploads to Codecov. The PR gets a summary comment, and the gate is "no decrease", ratcheting upward. Codecov needs a token on a private repo; GitHub's job summary alone works without one.
- **Split the monolith** into callable subprograms with clear inputs and outputs. These become the unit-test seams:
  - `json-scan.cbl` (`FIND-KEY` and `TAKE-VALUE`)
  - `record.cbl` (encoding and decoding `relay.dat` lines)
  - `http.cbl` (request parsing and response framing)
  - `relay.cbl` (dispatch only)
- **Unit tests in C++ with GoogleTest,** calling the COBOL subprograms through the C ABI. This covers edge cases that are awkward to reach over HTTP:
  - escaped quotes and backslashes at buffer ends
  - unterminated strings
  - keys inside values
  - maximum lengths
- **MCP conformance suite** in CI against a live server. Run the `server-initialize`, `tools-list` and `tools-call-*` scenarios. Explicitly skip `resources-*` and `prompts-*`, because the server doesn't offer those capabilities, and document why.
- **Fuzzing:**
  - Spike: AFL++ with its GCC plugin (`afl-gcc-fast`) on the gcobol build, feeding raw HTTP requests on stdin.
  - Fallback if the plugin won't instrument gcobol's output: AFL++ QEMU mode on the uninstrumented binary.
  - Seed the corpus from the test suite. Run nightly in CI for 10 minutes, keep the corpus as an artifact, and turn any crash into a regression test.
- **Hardening build:** test with `-fcobol-exceptions` enabled. First confirm which conditions it actually traps (subscript, reference modification, size error).

**Done when:**
- Coverage is reported on every PR, with line coverage of at least 85% for `json-scan` and `record`.
- The conformance suite is green for the supported scenarios.
- The fuzzer has run 24 hours with no crashes.

### Phase 2: OpenTelemetry (about 3 days)

Build the shim in `obs/` as C++ on top of `opentelemetry-cpp`, with this C API:

```c
void obs_init(void);                                   /* reads OTEL_* env; no-op if unset */
void obs_request_begin(const char *traceparent, int len);
void obs_attr_str(const char *key, const char *val, int len);
void obs_attr_int(const char *key, long long val);
void obs_event(const char *name);                      /* becomes a log record */
void obs_request_end(int http_status, int is_error);
void obs_shutdown(void);                               /* flush before STOP RUN */
```

- **COBOL changes:**
  - Capture the `traceparent` header in `READ-REQUEST`.
  - Call `obs_request_begin` after `IDENTIFY-CALLER`.
  - Add attributes: `mcp.method`, `mcp.tool`, `mcp.protocol_version`, `relay.caller`, `relay.note_id` and `http.response.status_code`.
  - Call `obs_request_end` in `SEND-RESPONSE`.
- **One span per request,** with child spans for `relay.store.scan` and `relay.store.append`. These show the cost of the two-pass file read as `relay.dat` grows.
- **Metrics come from spans:** the collector's `spanmetrics` connector produces rate, error and duration metrics. The COBOL emits no separate metrics.
- **Privacy rule, enforced in the shim:**
  - An attribute allowlist.
  - Note text, mood, `wants` and `about` never leave the box.
  - Tokens are never logged; the caller is recorded by name only.
  - A unit test asserts the allowlist.
- **Collector config** goes in `deploy/otel-collector.yaml`: an OTLP receiver on localhost, then `spanmetrics`, then exporters. Pick one of these backends:
  - **Self-hosted on the NucBox:** the `grafana/otel-lgtm` all-in-one image (Tempo, Prometheus, Loki and Grafana).
  - **Hosted:** Sentry's OTLP endpoint for traces and logs, with a `x-sentry-auth` header.
  - **Both:** fan out from the collector.

**Done when:**
- One ChatGPT `post_message` shows up as a trace with store spans.
- A RED dashboard (rate, errors, duration) exists.
- The latency budget from ADR-001 holds.

### Phase 3: Sentry errors and crashes (about 2 days)

- Add **Sentry Native** to the shim with the `inproc` backend, `send_default_pii` off, `release` set to the git SHA and `environment` set to `home` or `ci`.
- Add these to the shim's API:
  - `obs_error(code, message)` for unexpected conditions: storage I/O failures, malformed `relay.conf`, impossible states, oversized records.
  - Breadcrumbs for each step.
- Validation errors returned to clients are **not** reported; they're normal traffic.
- **Correlation:** pass the OTel trace id with `sentry_set_trace()`, so a Sentry issue links to its trace.
- **Crash symbolication:** build release binaries with `-g`, strip into split debug files, and upload them with `sentry-cli debug-files upload` in the release workflow. gcobol emits DWARF line info for `.cbl` files, so crash stacks should point at COBOL source lines. Verify this in the spike by forcing a crash with an injected bad subscript.
- **Health endpoint:** `GET /healthz` returns `200`, with a check that config loads and the store is writable. Add a **Sentry Uptime** monitor on the tunnel URL, alerting on 2 consecutive failures.
- **Alerts:** any new issue, and any error-rate spike from the `spanmetrics`-fed dashboard.

**Done when** a forced crash in staging creates a Sentry issue with a COBOL-line stack trace, linked to its trace.

### Phase 4: Packaging and supply chain (about 2 days)

- **Container image:** a multi-stage `Dockerfile`. The build stage is `ubuntu:26.04` with gcobol. The runtime stage has only `libgcobol`, `socat` and `util-linux`, runs as non-root, and keeps state in a volume.
- **Compose:** `deploy/compose.yaml` runs the relay, the OTel collector, and optionally `cloudflared` and `otel-lgtm`. The NucBox runs `docker compose up -d`.
- **Release workflow:**
  - Publish to GHCR.
  - Generate an SBOM with Syft (`anchore/sbom-action`).
  - Produce a build provenance attestation (`actions/attest-build-provenance`).
  - Scan with Trivy, failing on critical or high.
- **Code scanning:** run **CodeQL** for the C++ shim. CodeQL can't analyze COBOL, so the COBOL side relies on fuzzing and tests.
- **OpenSSF Scorecard** workflow, with its badge in the README.

**Done when** `docker compose up` on a clean NucBox serves the relay, and the release has an SBOM and verified provenance.

### Phase 5: Runtime modernization (optional, gated on data from Phases 2–3)

- **Option A:** replace socat with **systemd socket activation** (`Accept=yes`). It's the same stdin/stdout model, but with per-connection sandboxing (`DynamicUser`, `ProtectSystem=strict`), journald logs and one fewer dependency. This is cheap and low-risk, and recommended once Phase 4 is done.
- **Option B:** a long-running server, with `accept()` and a worker loop in the shim and the COBOL request handler called per connection. SDKs initialize once and the store can be cached. Do this only if ADR-001's exit criterion trips.

## Risks

| Risk | Mitigation |
|---|---|
| gcobol is young; flags such as `-fcobol-exceptions` and AFL++ instrumentation may not behave as hoped | Each is a time-boxed spike with a named fallback. GnuCOBOL stays in the CI matrix as a second opinion. |
| SDK startup cost per process | Measured in Phase 2; ADR-001 sets the threshold and the alternative |
| Telemetry leaks intimate content to third parties | Attribute allowlist in the shim, PII off in Sentry, scrubbing tested in CI |
| The SHA-256 repo breaks actions that fetch with git | Keep checkout inside containers (already done). Check new actions before adopting them. |
| Paid-tier features on a private repo (Codecov, Pages) | Use the GitHub job summary for coverage until a plan is chosen |

## Suggested order of first PRs

1. `build: CMake + devcontainer + pre-commit` (Phase 0)
2. `ci: coverage with gcov/gcovr` (Phase 1). This is the quickest visible win, and the toolchain path is already proven.
3. `ci: MCP conformance suite` (Phase 1)
4. `refactor: split json-scan and record subprograms` plus GoogleTest (Phase 1)
5. `feat: obs shim with OpenTelemetry` (Phase 2)
6. `feat: Sentry errors, crashes, /healthz` (Phase 3)
7. `build: container, compose, release with SBOM and provenance` (Phase 4)
