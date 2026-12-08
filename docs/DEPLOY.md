# Deploying on the NucBox

These steps assume Ubuntu 26.04 LTS. On another distro, see "Other build options" at the end.

## 1. Build and test

```sh
sudo apt install gcobol make socat jq curl
git clone git@github.com:iladin/couple-relay.git && cd couple-relay
make && make test
```

## 2. Install as a service

```sh
sudo useradd -r -s /usr/sbin/nologin couple-relay
sudo mkdir -p /opt/couple-relay
sudo cp relay run.sh /opt/couple-relay/
sudo cp relay.conf.example /opt/couple-relay/relay.conf
sudoedit /opt/couple-relay/relay.conf        # one "<name> <token>" line per person
sudo chown -R couple-relay: /opt/couple-relay
sudo chmod 600 /opt/couple-relay/relay.conf
sudo cp deploy/couple-relay.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now couple-relay
```

Generate each token with `openssl rand -hex 24`.

To reject browser-originated requests from other sites (DNS rebinding), also add your public hostname to `relay.conf`:

```
allow-host relay.example.com
allow-host localhost
```

With any `allow-host` set, requests whose `Host` header is not on the list get `403`, and so does any request whose `Origin` is not on the list (or whose hostname is not an allowed host). ChatGPT and Claude send no `Origin`, so they are unaffected. Details are in `relay.conf.example`.

Check it's up:

```sh
curl -s -X POST http://127.0.0.1:8787/mcp/<daniel-token> \
     -d '{"jsonrpc":"2.0","id":1,"method":"ping"}'
# {"jsonrpc":"2.0","id":1,"result":{}}
```

## 3. Give it a public HTTPS URL

**Cloudflare Tunnel** (needs a domain on Cloudflare):

```sh
cloudflared tunnel login
cloudflared tunnel create couple-relay
cloudflared tunnel route dns couple-relay relay.example.com
sudo cp deploy/cloudflared.yml.example /etc/cloudflared/config.yml   # then fill in the tunnel id
sudo cloudflared service install
```

**Tailscale Funnel** (no domain needed): `sudo tailscale funnel --bg 8787` gives you `https://<host>.<tailnet>.ts.net`.

The token in the URL is the only credential. Keep the URLs private, and rotate a token if one leaks (see below).

## 4. Connect the assistants

Both connectors use **no authentication**, because the token is part of the URL.

**Claude (Daniel):**
1. Go to Settings → Connectors and add a custom connector.
2. URL: `https://relay.example.com/mcp/<daniel-token>`.
3. To have Claude check for notes without being asked, create a scheduled task, for example: "Every 30 minutes, call read_messages with since_id set to the last id you reported. If there's anything new, notify me with what she said, what she wants, and a suggested way to respond."

**ChatGPT (wife):**
1. In ChatGPT's connector settings, turn on developer mode and create a connector.
2. URL: `https://relay.example.com/mcp/<wife-token>`, with authentication set to none.
3. Optionally add a custom instruction such as: "When I share how I'm feeling or something Daniel should know, pass it on with post_message."

ChatGPT asks for confirmation before each `post_message` call, because it's a write tool. That's ChatGPT's behavior, not something this server controls.

## Operations

| Task | How |
|---|---|
| Logs | `journalctl -u couple-relay` (socat logs connection errors only) |
| Read all notes | `cut -c1-80 /opt/couple-relay/relay.dat`, or `read_messages` with `box: "all"` |
| Back up | Copy `relay.dat` |
| Rotate a token | Edit `relay.conf` and update that connector's URL. Takes effect on the next request; no restart needed. |
| Upgrade | `git pull && make && make test && sudo cp relay /opt/couple-relay/` |

## Other build options

- `make gnucobol` builds with GnuCOBOL 3.x (`apt install gnucobol`).
- To build gcobol from source, use https://github.com/iladin/gcobol-docker, then `make COBOL=/usr/local/gcc-16.1.0/bin/gcobol`. Make sure `relay` can find `libgcobol.so`: add `Environment=LD_LIBRARY_PATH=/usr/local/gcc-16.1.0/lib64` to the systemd unit, or link with `-Wl,-rpath,/usr/local/gcc-16.1.0/lib64`.

## Docker

The release workflow publishes `ghcr.io/iladin/couple-relay`. State lives in the `/data` volume. Configure with env vars or a mounted `relay.conf`:

```sh
printf 'RELAY_NAME_A=daniel\nRELAY_TOKEN_A=%s\nRELAY_NAME_B=wife\nRELAY_TOKEN_B=%s\n' \
  "$(openssl rand -hex 24)" "$(openssl rand -hex 24)" > deploy/.env
docker compose -f deploy/compose.yaml up -d                     # relay on 127.0.0.1:8787
docker compose -f deploy/compose.yaml --profile tunnel up -d    # plus cloudflared (needs TUNNEL_TOKEN)
```

The container refuses to start if a token is shorter than 24 characters or still the placeholder. Back up the `relay-data` volume. See [PACKAGING.md](PACKAGING.md) for details, signing and the systemd socket-activation alternative.

## One-command Docker setup

`scripts/setup-deploy.sh --host relay.example.com --tunnel-token "$TUNNEL_TOKEN"` writes `deploy/.env` (gitignored, mode 600) with two fresh tokens, `RELAY_ALLOW_HOSTS` set to your public hostname, and the tunnel token. It prints the two connector URLs once. In the Cloudflare dashboard, point the tunnel's public hostname at `http://relay:8787`, then run `docker compose -f deploy/compose.yaml --profile tunnel up -d`. `deploy/.env.example` documents every variable, including the optional `SENTRY_DSN`.

## Homelab install (offline bundle)

For a Docker host that should not compile OpenTelemetry itself (a small homelab box):

1. Run the `container` workflow by hand (Actions → container → Run workflow). It
   builds the telemetry image, runs the smoke tests, and uploads the
   `couple-relay-homelab` artifact: the image, the source tree, `install.sh` and
   `SHA256SUMS`. To build the same bundle locally from an exported image, run
   `scripts/make-homelab-bundle.sh`.
2. Download and unzip the artifact, copy the folder to the Docker host, and run
   `bash install.sh` there as root or a member of the docker group.

`install.sh` unpacks everything to `/opt/couple-relay` and loads the image. On the
first run it asks for:
- the public hostname
- the Cloudflare Tunnel token (leave it empty for LAN only)
- the Traceway email and password

It then starts the relay, Traceway, and the tunnel when a token is set, checks
`/healthz`, and prints the two connector URLs and the Traceway address. Re-running it
with a newer bundle upgrades in place and keeps `deploy/.env` and the Traceway
bootstrap file, so tokens do not change.

### Public URL with Tailscale Funnel (no domain, no open ports)

If the Docker host is on a tailnet, or another machine on the LAN is, Funnel gives a
public `https://<node>.<tailnet>.ts.net` with a valid certificate.

1. In the Tailscale admin console:
   - Under DNS, turn on HTTPS Certificates.
   - Allow Funnel in Access controls: `"nodeAttrs":[{"target":["autogroup:member"],"attr":["funnel"]}]`.
2. Install with the relay published on the Docker host's LAN address, so the Funnel node can reach it:
   `RELAY_HOST=<node>.<tailnet>.ts.net RELAY_BIND=<docker-host-lan-ip> TUNNEL_TOKEN= bash install.sh`
3. On the Funnel node, run `tailscale funnel --bg http://<docker-host-lan-ip>:8787`.
4. From outside your network, test: `curl -s https://<node>.<tailnet>.ts.net/healthz`.

The relay checks the Host header, so `RELAY_HOST` must be the exact `ts.net` name. Funnel
passes it through unchanged.
