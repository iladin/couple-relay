# Packaging, release and supply chain

Covers Phase 4 and Phase 5 option A of [MODERNIZATION.md](MODERNIZATION.md).

## Container image

`Dockerfile` is multi-stage. The build stage (`ubuntu:26.04`, `gcobol gcobol-15 make`) runs `make`, then copies the `libgcobol` runtime libraries the binary links against. The runtime stage has `socat`, `util-linux` (flock) and `ca-certificates`, runs as uid 10001, and keeps all state in `/data` (`relay.conf`, `relay.dat`, `relay.lock`). Copying `libgcobol` from the build stage avoids depending on the runtime package name. A commented extension point marks where an optional `libobs` stage goes.

Files: `docker/entrypoint.sh` (config from env or a mounted file, validation), `docker/serve.sh` (same socat+flock as `run.sh`, started in `/data`), `docker/healthcheck.sh` (JSON-RPC `ping` over `/dev/tcp`, no curl), `docker/smoke.sh` (end-to-end smoke test, used by CI).

Configuration, either:

- env vars `RELAY_NAME_A`, `RELAY_TOKEN_A`, `RELAY_NAME_B`, `RELAY_TOKEN_B` (a fresh `relay.conf` is written at every start, so rotate by changing the env and restarting), or
- a `relay.conf` mounted at `/data/relay.conf` (`-v ./relay.conf:/data/relay.conf:ro`) with no env vars set.

The entrypoint exits 64 if a token is under 24 or over 128 characters, contains whitespace, still contains the `REPLACE_ME` placeholder, or if a name is not lowercase letters (max 16).

```sh
docker build --build-arg VERSION=0.1.0 -t couple-relay .
docker run -d -p 127.0.0.1:8787:8787 -v relay-data:/data \
  -e RELAY_NAME_A=daniel -e RELAY_TOKEN_A=$(openssl rand -hex 24) \
  -e RELAY_NAME_B=wife   -e RELAY_TOKEN_B=$(openssl rand -hex 24) couple-relay
docker/smoke.sh couple-relay
```

The `VERSION` build arg only feeds OCI labels. `serverInfo.version` is compiled into the COBOL source and is outside this track.

## Compose

`deploy/compose.yaml` runs the relay (GHCR image with a local build fallback), read-only rootfs, `cap_drop: ALL`, `no-new-privileges`, bound to `127.0.0.1:8787`. Put the four `RELAY_*` variables in `deploy/.env` (never commit it; `.gitignore` should list it). Add the tunnel with `--profile tunnel` and `TUNNEL_TOKEN` (point the Cloudflare public hostname at `http://relay:8787`).

`deploy/compose.observability.yaml` is an overlay adding the OpenTelemetry collector (config `deploy/otel-collector.yaml`, written by the telemetry track) and `grafana/otel-lgtm`.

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
| `container.yml` | PR touching Dockerfile, docker/, src/, Makefile | Build image (no push), run `docker/smoke.sh` |
| `release.yml` | tag `v*` | Build, Trivy scan (fixable HIGH/CRITICAL fails), smoke test, push to GHCR (version, major.minor, latest), SBOM (SPDX), provenance attestation, keyless cosign signature, GitHub Release with binary, SBOM, `SHA256SUMS` |
| `codeql.yml` | push, PR, weekly | `actions` language always; `c-cpp` only when C/C++ files exist (job is skipped otherwise, and `continue-on-error`). COBOL is not supported by CodeQL |
| `scorecard.yml` | weekly, push to main | OpenSSF Scorecard with SARIF upload |

### SHA-256 checkout workaround

This repo uses SHA-256 git objects. `actions/checkout`'s `git fetch` fails on the bare runner. `ci.yml` runs in `container: ubuntu:26.04` with no git installed, which makes checkout fall back to the REST tarball. Docker build jobs cannot run inside such a container, so every workflow here has a small `source` job that checks out inside a git-less container, tars the tree (no `.git`) and uploads it as an artifact. Downstream jobs `download-artifact` and untar instead of calling checkout.

Known limits, unverified because they cannot be tested from outside GitHub:

- CodeQL and Scorecard run tools that may call git or the API in ways that do not support SHA-256. If the first run fails, set both workflows to `workflow_dispatch` only. Scorecard also reports reduced results without `.git`.
- Release notes (`generate_release_notes`) use the API and should be fine.

### Action versions

Versions were chosen from memory because `gh api` for other repositories was blocked in the authoring environment. Check each against its latest release and pin to commit SHAs in the hardening pass (Dependabot `github-actions` will help):

`actions/checkout@v4`, `actions/upload-artifact@v4`, `actions/download-artifact@v4`, `docker/setup-buildx-action@v3`, `docker/login-action@v3`, `docker/build-push-action@v6`, `docker/metadata-action@v5`, `anchore/sbom-action@v0`, `actions/attest-build-provenance@v2`, `aquasecurity/trivy-action@0.28.0`, `sigstore/cosign-installer@v3`, `github/codeql-action@v3`, `ossf/scorecard-action@v2.4.0`, `softprops/action-gh-release@v2`.

Also unpinned: `cloudflare/cloudflared:latest`, `otel/opentelemetry-collector-contrib:latest`, `grafana/otel-lgtm:latest` in compose files.

## One-time manual setup

1. Settings, Actions, General: allow Actions, and give workflows read and write permissions (the release job declares its own).
2. After the first release push, open the GHCR package and set visibility (public or link it to the repo) so `docker pull` works on the NucBox.
3. Enable code scanning (Security tab) so SARIF uploads are accepted. On a private repo this needs GitHub Advanced Security.
4. Attestations on private repos need a plan that supports them.
5. Cloudflare: create the tunnel and put its token in `deploy/.env` as `TUNNEL_TOKEN`.
