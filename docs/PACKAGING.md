# Packaging, release and supply chain

Covers Phase 4 and Phase 5 option A of [MODERNIZATION.md](MODERNIZATION.md).

## Container image

`Dockerfile` is multi-stage. The build stage (`ubuntu:26.04`, `gcobol gcobol-16 make`, plus `cmake g++ git libcurl4-openssl-dev libssl-dev libprotobuf-dev protobuf-compiler` when `OBS=1`) runs `make`, then copies the `libgcobol` runtime libraries the binary links against. The runtime stage has `socat`, `util-linux` (flock) and `ca-certificates`, runs as uid 10001, and keeps all state in `/data` (`relay.conf`, `relay.dat`, `relay.lock`). Copying `libgcobol` from the build stage avoids depending on the runtime package name.

### With or without the observability shim

Build arg `OBS` (default `1`) selects the variant:

| | `OBS=1` (default) | `OBS=0` (lean) |
|---|---|---|
| Build | `make OBS=1 COBOL=gcobol-16 VERSION=$VERSION OBS_JOBS=2` (CMake FetchContent builds OpenTelemetry C++ and Sentry Native; cold build is slow) | `make COBOL=gcobol-16` |
| `/app` | `relay`, `libobs.so`, `libobs_backend.so` (relay's rpath is `$ORIGIN`, so the libraries sit next to it; `libobs_backend.so` is `dlopen`ed only when telemetry is configured) | `relay` |
| Extra runtime packages | whatever `ldd` shows the three binaries need (libcurl, libssl, libprotobuf, ...) | none |

The extra runtime packages are not guessed: the build stage runs `ldd` on the three binaries, maps each library to its Debian package with `dpkg -S` and writes the list to `/out/runtime-pkgs.txt`; the runtime stage `apt-get install`s exactly that list (already-present packages are no-ops). This follows the t64 and soversion renames of Ubuntu 26.04 automatically. The `gcobol` libraries are still copied, not installed. `VERSION` is passed to `make` because the build context has no `.git`; it also feeds the OCI labels.

```sh
docker build --build-arg VERSION=0.1.0 -t couple-relay .                      # with shim
docker build --build-arg VERSION=0.1.0 --build-arg OBS=0 -t couple-relay:lean .
```

**Telemetry is off unless configured.** The image sets no `OTEL_*` or `SENTRY_*` defaults; with none set the shim costs four `getenv` calls per request. Pass these with `-e` (or compose `environment`), see [OBSERVABILITY.md](OBSERVABILITY.md) for the semantics: `OTEL_EXPORTER_OTLP_ENDPOINT`, `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT`, `OBS_OTLP_FILE`, `OBS_OTLP_PROTOCOL`, `OBS_EXPORT_TIMEOUT_MS`, `OTEL_SERVICE_NAME`, `OTEL_RESOURCE_ATTRIBUTES`, `SENTRY_DSN`, `SENTRY_ENVIRONMENT`, `OBS_RELEASE`, `OBS_SENTRY_DB`, `OBS_SENTRY_DEBUG`. With a read-only root filesystem give the relay a writable `/tmp` (Sentry's default run directory).

### Files and configuration

Files: `docker/entrypoint.sh` (config from env or a mounted file, validation), `docker/serve.sh` (same socat+flock as `run.sh`, started in `/data`), `docker/healthcheck.sh` (`GET /healthz` over `/dev/tcp` with `Host: localhost`, no curl), `docker/smoke.sh` (end-to-end smoke test, used by CI), `docker/otlp-stub.py` (stub OTLP collector used by the smoke test).

Configuration, either:

- env vars `RELAY_NAME_A`, `RELAY_TOKEN_A`, `RELAY_NAME_B`, `RELAY_TOKEN_B` (a fresh `relay.conf` is written at every start, so rotate by changing the env and restarting), optionally with `RELAY_ALLOW_HOSTS` and `RELAY_ALLOW_ORIGINS` (comma-separated; written as `allow-host` / `allow-origin` lines, max 4 each), or
- a `relay.conf` mounted at `/data/relay.conf` (`-v ./relay.conf:/data/relay.conf:ro`) with no env vars set; it may contain `allow-host` / `allow-origin` lines.

**Allow-lists and the health check.** With any `allow-host` configured the relay answers `403` to every request whose `Host` is not listed, including the health check (`Host: localhost` to `127.0.0.1`). The entrypoint therefore adds `localhost` and `127.0.0.1` itself whenever any `allow-host` is present: in env mode it writes them; for a mounted file it appends them if the file is writable, otherwise it prints a warning and the container will report unhealthy until you add them. The relay accepts at most 4 `allow-host` lines, so list at most 2 of your own. External uptime monitors must send a listed `Host` too. Behind the compose `tunnel` profile, Cloudflare forwards the public hostname as `Host`, so list that name.

The entrypoint exits 64 if a token is under 24 or over 128 characters, contains whitespace, still contains the `REPLACE_ME` placeholder, if a name is not lowercase letters (max 16), or if an allow-list entry is malformed or over the limit.

```sh
docker run -d -p 127.0.0.1:8787:8787 -v relay-data:/data \
  -e RELAY_NAME_A=daniel -e RELAY_TOKEN_A=$(openssl rand -hex 24) \
  -e RELAY_NAME_B=wife   -e RELAY_TOKEN_B=$(openssl rand -hex 24) \
  -e RELAY_ALLOW_HOSTS=relay.example.com couple-relay
OBS_EXPECT=1 docker/smoke.sh couple-relay   # OBS_EXPECT=1 only for the OBS=1 image
```

`docker/smoke.sh` checks `initialize`, a post/read round trip, the token guard, `GET /healthz` with an allowed and a disallowed `Host`, and the container healthcheck. With `OBS_EXPECT=1` it also starts the image against a stub OTLP collector on the host and requires a `POST /v1/traces`.

`serverInfo.version` is compiled into the COBOL source and is outside this track.

## Compose

`deploy/compose.yaml` runs the relay (GHCR image with a local build fallback), read-only rootfs, `cap_drop: ALL`, `no-new-privileges`, bound to `127.0.0.1:8787`. Put the four `RELAY_*` variables in `deploy/.env` (never commit it; `.gitignore` should list it). Add the tunnel with `--profile tunnel` and `TUNNEL_TOKEN` (point the Cloudflare public hostname at `http://relay:8787`).

`RELAY_OBS=0` in the environment makes `docker compose build` produce the lean image. `RELAY_ALLOW_HOSTS` / `RELAY_ALLOW_ORIGINS` in `deploy/.env` reach the relay through `env_file`.

`deploy/compose.observability.yaml` is an overlay: it points the relay at the collector (`OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-collector:4318`, `OTEL_SERVICE_NAME`, and `SENTRY_DSN` / `SENTRY_ENVIRONMENT` / `OTEL_RESOURCE_ATTRIBUTES` / `OBS_OTLP_PROTOCOL` only when set in your shell or `deploy/.env`), and adds `otel/opentelemetry-collector-contrib` (pinned tag, read-only rootfs, `cap_drop: ALL`, config `deploy/otel-collector.yaml`) and `grafana/otel-lgtm` (pinned tag, Grafana on `127.0.0.1:3000`, healthcheck; not read-only, it writes widely). The collector config listens on `127.0.0.1`, so the overlay overrides the HTTP receiver endpoint with `--set` and sets `LGTM_OTLP_ENDPOINT=http://lgtm:4318`. The collector has no healthcheck (its image has no shell and the config enables no `health_check` extension). Image tags are not digest-pinned; Dependabot's `docker-compose` ecosystem keeps them current.

## systemd socket activation (Phase 5 option A)

Units in `deploy/systemd/`: `couple-relay.socket` (`Accept=yes` on 127.0.0.1:8787) and `couple-relay@.service` (one instance per connection, `StandardInput=socket`, `DynamicUser`, `ProtectSystem=strict`, `StateDirectory=couple-relay`, `RuntimeMaxSec=30` replacing socat's `-T 30`). `ExecStart` wraps the relay in `flock /var/lib/couple-relay/relay.lock`, so concurrent connections still serialize on the store. The older `deploy/couple-relay.service` is unchanged.

Switch from socat:

```sh
sudo systemctl disable --now couple-relay.service
sudo install -m 0755 relay /opt/couple-relay/relay
sudo install -m 0644 deploy/systemd/couple-relay.socket deploy/systemd/couple-relay@.service /etc/systemd/system/
# first start creates /var/lib/couple-relay (a symlink into /var/lib/private for DynamicUser)
sudo systemctl daemon-reload && sudo systemctl enable --now couple-relay.socket
sudo install -m 0600 /opt/couple-relay/relay.conf /var/lib/private/couple-relay/relay.conf  # and move relay.dat there too
sudo systemctl restart couple-relay.socket
journalctl -u 'couple-relay@*'
```

Caveat: `DynamicUser` picks the uid at runtime, so a file copied in by root must be readable by it. Either `chown` to the uid shown by `systemctl show -p User` after one connection, or replace `DynamicUser=yes` with `User=couple-relay` (and keep `StateDirectory`). This has not been run on a real systemd host from this repo. `systemd-analyze verify` was used for syntax only.

## Workflows

| Workflow | Trigger | Purpose |
|---|---|---|
| `ci.yml` | push, PR | gcobol 16/16, GnuCOBOL, coverage, conformance, plus `obs` (shim build and ctest) and `obs-integration` (`make OBS=1`, `tests/integration/obs-test.sh`, `OBS=1 make test`); the two obs jobs have a 45 minute timeout and cache `build/obs/_deps` keyed on `obs/CMakeLists.txt` |
| `container.yml` | PR touching Dockerfile, docker/, src/, obs/, Makefile, compose files | Build the OBS=1 and OBS=0 images (no push), smoke-test both (the OBS=1 one against a stub collector), check the compose files parse |
| `release.yml` | tag `v*` | Build (OBS=1), Trivy scan (fixable HIGH/CRITICAL fails), smoke test, push to GHCR (version, major.minor, latest), SBOM (SPDX), provenance attestation, keyless cosign signature, GitHub Release with binary, SBOM, `SHA256SUMS` |
| `codeql.yml` | push, PR, weekly | `actions` language always; `c-cpp` only when C/C++ files exist (job is skipped otherwise, and `continue-on-error`). COBOL is not supported by CodeQL |
| `scorecard.yml` | weekly, push to main | OpenSSF Scorecard with SARIF upload |

### SHA-256 checkout workaround

This repo uses SHA-256 git objects. `actions/checkout`'s `git fetch` fails on the bare runner. `ci.yml` runs in `container: ubuntu:26.04` with no git installed, which makes checkout fall back to the REST tarball. Jobs that need git for something else (the `obs` jobs: CMake FetchContent clones the SDKs) install it only AFTER `actions/checkout` has run, the same pattern as `lint.yml`. Docker build jobs cannot run inside such a container, so every workflow here has a small `source` job that checks out inside a git-less container, tars the tree (no `.git`) and uploads it as an artifact. Downstream jobs `download-artifact` and untar instead of calling checkout.

Known limits, unverified because they cannot be tested from outside GitHub:

- CodeQL and Scorecard run tools that may call git or the API in ways that do not support SHA-256. If the first run fails, set both workflows to `workflow_dispatch` only. Scorecard also reports reduced results without `.git`.
- Release notes (`generate_release_notes`) use the API and should be fine.

### Action pinning policy

Every third-party action in `.github/workflows/*.yml` is pinned to a full commit SHA with a trailing comment naming the release, for example `uses: actions/checkout@<40-hex> # v4.4.0`. A tag is mutable; a SHA is not, so a compromised or moved tag cannot change what CI runs. Dependabot (`github-actions` ecosystem, grouped weekly) updates the SHA and the comment together.

`scripts/pin-actions.sh` does the pinning repeatably:

```sh
scripts/pin-actions.sh            # pin every unpinned `uses:` in .github/workflows/*.yml
scripts/pin-actions.sh --check    # change nothing, exit 1 if any action is unpinned
```

For each `owner/repo[/path]@ref` it runs `git ls-remote https://github.com/owner/repo refs/tags/ref refs/tags/ref^{}` and uses the peeled (`^{}`) commit, falling back to the plain tag line for lightweight tags. It then writes `@<sha> # <vX.Y.Z>` (the exact release on that commit when there is one, so a floating `v4` is recorded as the release it pointed at). If a tag does not exist it prints the latest real tags and refuses to rewrite any file. It skips local actions, `docker://` references, and refs that are already SHAs; container image references (`container:`, compose, Dockerfile) are not touched and are tag-pinned by hand. To move a pin by hand, put a tag back in place of the SHA and re-run. `fuzz.yml` is skipped by default (a separate track owns it); run `scripts/pin-actions.sh .github/workflows/fuzz.yml` once it lands, or add `scripts/pin-actions.sh --check` to CI.

Pins taken when this policy landed, and the one correction: `aquasecurity/trivy-action@0.28.0` does not exist (tags are `vX.Y.Z`), now `v0.36.0`. The other majors (`actions/checkout@v4`, `upload-artifact@v4`, `download-artifact@v4`, `docker/*` v3/v5/v6, `github/codeql-action@v3`, ...) existed and were pinned as they were, so they are older than the newest majors; Dependabot proposes the upgrades. `actions/cache` for the obs jobs is `v4`.

Not digest-pinned: the `ubuntu:24.04` / `ubuntu:26.04` images in `container:` and `FROM` (tag-pinned; Dependabot's `docker` ecosystem tracks the Dockerfile).

## One-time manual setup

1. Settings, Actions, General: allow Actions, and give workflows read and write permissions (the release job declares its own).
2. After the first release push, open the GHCR package and set visibility (public or link it to the repo) so `docker pull` works on the NucBox.
3. Enable code scanning (Security tab) so SARIF uploads are accepted. On a private repo this needs GitHub Advanced Security.
4. Attestations on private repos need a plan that supports them.
5. Cloudflare: create the tunnel and put its token in `deploy/.env` as `TUNNEL_TOKEN`.
