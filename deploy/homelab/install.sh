#!/usr/bin/env bash
# Install or upgrade couple-relay + Traceway (+ Cloudflare Tunnel) on a Docker host
# from an offline bundle (scripts/make-homelab-bundle.sh). Run it from the unpacked
# bundle directory, as root or a user in the docker group:
#
#   bash install.sh
#
# First run asks for: the public hostname (e.g. relay.example.com), the Cloudflare
# Tunnel token (optional: leave empty for LAN-only), and the Traceway sign-in email
# and password. Non-interactive: set RELAY_HOST, TUNNEL_TOKEN, TRACEWAY_EMAIL and
# TRACEWAY_PASSWORD (and optionally RELAY_NAME_A / RELAY_NAME_B / RELAY_BIND) in the environment. Later runs keep deploy/.env and the Traceway
# bootstrap file (so tokens do not rotate) and only swap in the new image and files.
set -euo pipefail
BUNDLE="$(cd "$(dirname "$0")" && pwd)"
DEST="${INSTALL_DIR:-/opt/couple-relay}"
say() { printf '\n== %s\n' "$*"; }
die() {
    echo "install: $*" >&2
    exit 1
}

command -v docker >/dev/null || die "docker is not installed (https://docs.docker.com/engine/install/)"
docker compose version >/dev/null 2>&1 || die "the docker compose plugin is missing (apt install docker-compose-plugin)"
docker info >/dev/null 2>&1 || die "cannot talk to the docker daemon (run as root or join the docker group)"
command -v openssl >/dev/null || die "openssl is required"
[ -f "$BUNDLE/couple-relay-image.tar.gz" ] && [ -f "$BUNDLE/couple-relay-src.tar.gz" ] || die "run this from the unpacked bundle directory"
VERSION=$(cat "$BUNDLE/couple-relay-image.version")

say "files -> $DEST"
mkdir -p "$DEST"
# The source archive has no deploy/.env or deploy/traceway/, so secrets survive upgrades.
tar -xzf "$BUNDLE/couple-relay-src.tar.gz" -C "$DEST"
cd "$DEST"

say "image couple-relay:$VERSION"
gunzip -c "$BUNDLE/couple-relay-image.tar.gz" | docker load

ENVF=deploy/.env
setkv() { # setkv KEY VALUE: replace or append KEY=VALUE in deploy/.env
    local tmp
    tmp=$(mktemp)
    grep -v "^$1=" "$ENVF" >"$tmp" || true
    printf '%s=%s\n' "$1" "$2" >>"$tmp"
    cat "$tmp" >"$ENVF"
    rm -f "$tmp"
}

if [ ! -s "$ENVF" ] || ! grep -q '^RELAY_TOKEN_A=' "$ENVF"; then
    say "relay configuration (first run)"
    HOST="${RELAY_HOST:-}"
    [ -n "$HOST" ] || read -r -p "Public hostname for the relay (e.g. relay.example.com): " HOST
    if [ -z "${TUNNEL_TOKEN+x}" ]; then
        read -r -s -p "Cloudflare Tunnel token (empty = LAN only for now): " TUNNEL_TOKEN
        echo
    fi
    keep=""
    [ -s "$ENVF" ] && keep=$(cat "$ENVF")
    rm -f "$ENVF"
    TUNNEL_TOKEN="$TUNNEL_TOKEN" scripts/setup-deploy.sh --host "$HOST" \
        --name-a "${RELAY_NAME_A:-daniel}" --name-b "${RELAY_NAME_B:-wife}" >/dev/null
    [ -z "$keep" ] || printf '%s\n' "$keep" >>"$ENVF"
fi
chmod 600 "$ENVF"
setkv RELAY_IMAGE couple-relay
setkv RELAY_VERSION "$VERSION"
grep -q '^TRACEWAY_BIND=' "$ENVF" || setkv TRACEWAY_BIND 0.0.0.0
# RELAY_BIND: publish the relay on this host address (e.g. the LAN IP when Tailscale
# Funnel or a proxy on another machine forwards to it). Default 127.0.0.1.
[ -z "${RELAY_BIND:-}" ] || setkv RELAY_BIND "$RELAY_BIND"
HB=$(sed -n 's/^RELAY_BIND=//p' "$ENVF")
case "$HB" in "" | 0.0.0.0) HB=127.0.0.1 ;; esac
HP=$(sed -n 's/^RELAY_PORT=//p' "$ENVF")
HP=${HP:-8787}

if [ ! -f deploy/traceway/bootstrap.yaml ]; then
    say "Traceway owner account (first run)"
    EMAIL="${TRACEWAY_EMAIL:-}"
    [ -n "$EMAIL" ] || read -r -p "Traceway sign-in email (need not receive mail): " EMAIL
    scripts/setup-traceway.sh --email "$EMAIL" --force >/dev/null
fi

FILES=(-f deploy/compose.yaml -f deploy/compose.traceway.yaml)
PROFILE=()
grep -q '^TUNNEL_TOKEN=.\+' "$ENVF" && PROFILE=(--profile tunnel)

say "start"
docker compose --project-directory deploy "${FILES[@]}" "${PROFILE[@]}" up -d --no-build --remove-orphans

say "health"
ok=""
for _ in $(seq 1 30); do
    if curl -fsS -m 3 -H 'Host: localhost' http://$HB:$HP/healthz 2>/dev/null; then
        ok=1
        break
    fi
    sleep 1
done
echo
[ -n "$ok" ] || {
    docker compose --project-directory deploy "${FILES[@]}" logs --tail 40 relay
    die "relay did not become healthy"
}

HOST=$(sed -n 's/^RELAY_ALLOW_HOSTS=//p' "$ENVF" | cut -d, -f1)
NA=$(sed -n 's/^RELAY_NAME_A=//p' "$ENVF")
NB=$(sed -n 's/^RELAY_NAME_B=//p' "$ENVF")
TA=$(sed -n 's/^RELAY_TOKEN_A=//p' "$ENVF")
TB=$(sed -n 's/^RELAY_TOKEN_B=//p' "$ENVF")
LAN=$(hostname -I 2>/dev/null | awk '{print $1}')
say "done: couple-relay $VERSION"
echo "Connector URLs (secret; add each in that person's Claude / ChatGPT as a custom MCP connector):"
echo "  $NA: https://$HOST/mcp/$TA"
echo "  $NB: https://$HOST/mcp/$TB"
echo "Traceway UI: http://${LAN:-<this-host>}:$(sed -n 's/^TRACEWAY_PORT=//p' "$ENVF" | grep . || echo 8080)"
if [ ${#PROFILE[@]} -eq 0 ] && [ "$HB" != 127.0.0.1 ]; then
    echo "No Cloudflare tunnel: point your public HTTPS proxy at http://$HB:$HP, e.g. on the"
    echo "Tailscale node that owns $HOST:  tailscale funnel --bg http://$HB:$HP"
elif [ ${#PROFILE[@]} -eq 0 ]; then
    echo "No tunnel token yet: the public URL will not work until you add TUNNEL_TOKEN=... to"
    echo "$DEST/$ENVF and re-run this script, or set RELAY_BIND to a LAN address and"
    echo "point a proxy (e.g. Tailscale Funnel) at it. For Cloudflare, point the tunnel's"
    echo "public hostname $HOST at http://relay:8787."
fi
