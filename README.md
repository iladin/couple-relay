# couple-relay

[![ci](https://github.com/iladin/couple-relay/actions/workflows/ci.yml/badge.svg)](https://github.com/iladin/couple-relay/actions/workflows/ci.yml)

**Project site:** https://iladin.github.io/couple-relay/ (it includes a simulator you can try in the browser)

An [MCP](https://modelcontextprotocol.io) server, written in COBOL and built with **gcobol** (the GCC COBOL front end), that lets two AI assistants leave notes for each other. The intended setup is Daniel's Claude on one side and his wife's ChatGPT on the other.

When she tells ChatGPT she's had a rough day, ChatGPT posts a note with her mood, what happened and what would help. Claude reads it and suggests how Daniel can respond. The relay also works in the other direction.

```
ChatGPT ──┐                                                    ┌── Claude
          │  HTTPS /mcp/<wife-token>          /mcp/<daniel-token> │
          └──────────► Cloudflare Tunnel ──► socat :8787 ◄────────┘
                                               │ fork per connection
                                               ▼
                                     flock ── relay (COBOL) ── relay.dat
```

## Features

- **Two tools:**
  - `post_message` takes `message`, plus optional `mood`, `wants` (space / talk / help / acknowledge / nothing), `urgency` (now / tonight / whenever) and `about`.
  - `read_messages` takes `box` (inbox / sent / all), `since_id` and `limit`.
- **Identity comes from the URL.** Each side has its own token. The server works out the sender and the recipient, so neither AI can post as the other person.
- **Plain HTTP and stdio underneath.** socat accepts connections, the COBOL program reads one HTTP request from stdin and writes one response to stdout, and `flock` serializes access to the store.
- **Readable storage.** `relay.dat` holds one fixed-layout record per line, so you can inspect it with `cat`.
- **Compatible with current clients.** It speaks MCP protocol versions 2024-11-05 through 2025-11-25 over Streamable HTTP in stateless JSON mode, which is what Claude and ChatGPT remote connectors expect. It passes the official [MCP conformance suite](tests/conformance/README.md).
- **Safe to put on the internet.** `allow-host` and `allow-origin` lines in `relay.conf` restrict the `Host` and `Origin` headers (DNS-rebinding protection); anything else gets `403`.
- **Health endpoint.** `GET /healthz` returns `{"status":"ok","version":"..."}`, or `503` with `config` or `storage` as the reason. The version is stamped at build time from one source (`scripts/version.sh`) and matches `serverInfo.version`.
- **Optional observability, off by default.** Set `OTEL_EXPORTER_OTLP_ENDPOINT` for OpenTelemetry traces and `SENTRY_DSN` for error tracking. Only an allow-list of attributes is ever sent: never message text, tokens or the URL path. A ready-made [Traceway](docs/OBSERVABILITY.md#self-hosted-backend-traceway) overlay gives you both in one self-hosted container. Request overhead is about 1 ms with it off and about 11 ms (p95) with it on. See [docs/OBSERVABILITY.md](docs/OBSERVABILITY.md).

## Quick start

```sh
sudo apt install gcobol-16 make socat jq curl  # Ubuntu 26.04 LTS
make                                           # builds ./relay
make test                                      # 122 end-to-end tests

cp relay.conf.example relay.conf               # put two tokens in it (openssl rand -hex 24)
./run.sh                                       # serves http://127.0.0.1:8787/mcp/<token>
```

To build with GnuCOBOL 3.x instead, run `make gnucobol`. To build with a specific gcobol, run `make COBOL=gcobol-16`. To build with telemetry support, run `make OBS=1` (needs cmake and a C++ compiler; see [docs/OBSERVABILITY.md](docs/OBSERVABILITY.md)).

### Docker

```sh
scripts/setup-deploy.sh --host relay.example.com --tunnel-token "$TUNNEL_TOKEN"   # writes deploy/.env (gitignored)
docker compose -f deploy/compose.yaml --profile tunnel up -d                        # relay + Cloudflare Tunnel
docker compose -f deploy/compose.yaml -f deploy/compose.observability.yaml up -d    # optional: collector + Grafana
scripts/setup-traceway.sh --email you@example.com                                   # optional: Traceway for traces + errors
docker compose -f deploy/compose.yaml -f deploy/compose.traceway.yaml up -d
```

The image runs read-only as a non-root user. `OBS=0` builds a lean image without the telemetry library. Details: [docs/PACKAGING.md](docs/PACKAGING.md). For systemd, a Cloudflare Tunnel, and connecting Claude and ChatGPT, see [docs/DEPLOY.md](docs/DEPLOY.md).

## Quality gates

Every push runs these in CI, and `main` stays green.

| Check | What it covers |
|---|---|
| End-to-end suite | 122 curl + jq checks against a live server, on gcobol 16 and GnuCOBOL 3 |
| Unit tests | 49 GoogleTest cases for the JSON scanner, record layer and HTTP I/O subprograms |
| Coverage | `gcobol --coverage` + gcovr on the COBOL source; the build fails under 96% line coverage |
| Conformance | The official `@modelcontextprotocol/conformance` suite |
| Telemetry | 69 checks, including a privacy test that scans every captured payload for message text and tokens |
| Fuzzing | AFL++ against the HTTP and JSON parsers, plus an exception-checked build that aborts on subscript, size and reference-modification errors ([docs/FUZZING.md](docs/FUZZING.md)) |
| Lint | shellcheck, shfmt, actionlint, yamllint and gitleaks via pre-commit |
| Supply chain | Every GitHub Action pinned to a commit SHA, Dependabot, CodeQL, OpenSSF Scorecard, SBOM and build provenance on releases |

## Repository layout

| Path | What |
|---|---|
| `src/relay.cbl` | The server: HTTP parsing, JSON-RPC, MCP, `/healthz`, and request routing |
| `src/jsonscan.cbl`, `record.cbl`, `httpio.cbl` | Subprograms: JSON scanning, the record store, HTTP and socket I/O |
| `src/obs_stub.cbl` | No-op telemetry calls used by the default build |
| `obs/` | `libobs`, a small C++ library that exports traces (OpenTelemetry) and errors (Sentry) through a C API |
| `run.sh` | socat listener plus flock wrapper |
| `relay.conf.example` | Token and allow-list configuration template |
| `Dockerfile`, `docker/` | Container image, entrypoint, health check and smoke test |
| `deploy/` | Compose files, systemd units, Cloudflare Tunnel and OpenTelemetry collector config |
| `tests/` | End-to-end, unit, conformance, hardening and telemetry integration tests |
| `fuzz/` | AFL++ harness, seeds and regression reproducers |
| `scripts/` | Coverage, versioning, action pinning, deployment setup and benchmarks |
| `docs/` | [ARCHITECTURE](docs/ARCHITECTURE.md), [DEPLOY](docs/DEPLOY.md), [TESTING](docs/TESTING.md), [OBSERVABILITY](docs/OBSERVABILITY.md), [FUZZING](docs/FUZZING.md), [PACKAGING](docs/PACKAGING.md), [MODERNIZATION](docs/MODERNIZATION.md), and [decision records](docs/adr/) |
| `.github/workflows/` | CI, lint, fuzz, container, release, CodeQL, Scorecard and Pages |
| `site/` | The GitHub Pages site, with no build step; deployed by `.github/workflows/pages.yml` |

## Testing

`tests/run-tests.sh [./relay]` starts the binary behind socat on a random local port, in a scratch directory with its own config, and runs 122 checks over HTTP:

- HTTP status codes, `Host`/`Origin` validation and `/healthz`
- the MCP lifecycle and protocol version negotiation
- the tool schemas
- posting, input validation and size limits
- round-tripping quotes, newlines and Unicode
- the inbox, sent and all boxes, `since_id` and `limit`
- concurrent posts
- config parsing

Other suites: `make unit` (GoogleTest), `scripts/coverage.sh`, `tests/conformance/run.sh ./relay`, `tests/hardening/run.sh` and, for a telemetry build, `tests/integration/obs-test.sh ./relay`. See [docs/TESTING.md](docs/TESTING.md).

Dependencies: `socat`, `flock` (util-linux), `curl`, `jq`.
