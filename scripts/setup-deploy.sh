#!/usr/bin/env bash
# Generate deploy/.env for the Docker deployment: fresh tokens, the public
# hostname allow-list and (optionally) the Cloudflare Tunnel token and Sentry DSN.
#
#   scripts/setup-deploy.sh --host relay.example.com [--tunnel-token TOKEN]
#                           [--sentry-dsn DSN] [--name-a daniel] [--name-b wife] [--force]
#
# Secrets can also come from the environment (TUNNEL_TOKEN, SENTRY_DSN) so they
# stay out of shell history. The file is written mode 600 and is gitignored.
# Prints the two connector URLs; the tokens are shown once, here, and live in the file.
set -euo pipefail
cd "$(dirname "$0")/.."

HOST="" NAME_A=daniel NAME_B=wife FORCE=0
TUNNEL_TOKEN="${TUNNEL_TOKEN:-}" SENTRY_DSN="${SENTRY_DSN:-}"
usage() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; }
while [ $# -gt 0 ]; do
    case "$1" in
    --host)
        HOST="${2:?}"
        shift 2
        ;;
    --tunnel-token)
        TUNNEL_TOKEN="${2:?}"
        shift 2
        ;;
    --sentry-dsn)
        SENTRY_DSN="${2:?}"
        shift 2
        ;;
    --name-a)
        NAME_A="${2:?}"
        shift 2
        ;;
    --name-b)
        NAME_B="${2:?}"
        shift 2
        ;;
    --force)
        FORCE=1
        shift
        ;;
    -h | --help)
        usage
        exit 0
        ;;
    *)
        echo "unknown option: $1" >&2
        exit 64
        ;;
    esac
done
[ -n "$HOST" ] || {
    echo "--host is required (your public hostname, e.g. relay.example.com)" >&2
    exit 64
}
case "$HOST" in
*[!a-zA-Z0-9.-]* | .* | *. | "")
    echo "invalid hostname: $HOST" >&2
    exit 64
    ;;
esac
for n in "$NAME_A" "$NAME_B"; do
    [[ "$n" =~ ^[a-z]{1,16}$ ]] || {
        echo "names must be 1-16 lowercase letters: $n" >&2
        exit 64
    }
done
OUT=deploy/.env
if [ -e "$OUT" ] && [ "$FORCE" != 1 ]; then
    echo "$OUT exists; refusing to overwrite (it would rotate your tokens). Use --force." >&2
    exit 73
fi
command -v openssl >/dev/null || {
    echo "openssl is required" >&2
    exit 69
}
TA=$(openssl rand -hex 24) TB=$(openssl rand -hex 24)
umask 077
{
    echo "RELAY_NAME_A=$NAME_A"
    echo "RELAY_TOKEN_A=$TA"
    echo "RELAY_NAME_B=$NAME_B"
    echo "RELAY_TOKEN_B=$TB"
    echo "RELAY_ALLOW_HOSTS=$HOST"
    echo "TUNNEL_TOKEN=$TUNNEL_TOKEN"
    [ -z "$SENTRY_DSN" ] || echo "SENTRY_DSN=$SENTRY_DSN"
} >"$OUT"
chmod 600 "$OUT"
echo "wrote $OUT (mode 600, gitignored)"
echo "  $NAME_A connector URL: https://$HOST/mcp/$TA"
echo "  $NAME_B connector URL: https://$HOST/mcp/$TB"
[ -n "$TUNNEL_TOKEN" ] || echo "  note: no tunnel token yet; add TUNNEL_TOKEN=... to $OUT before using --profile tunnel"
echo "start: docker compose -f deploy/compose.yaml --profile tunnel up -d"
