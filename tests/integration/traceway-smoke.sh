#!/usr/bin/env bash
# End-to-end check of deploy/compose.traceway.yaml against a real Traceway:
#   tests/integration/traceway-smoke.sh <relay-image:tag>
# Needs docker (with compose), curl, jq, openssl. Pulls ghcr.io/tracewayapp/traceway.
#
# Starts relay + Traceway from a scratch copy of deploy/ (your deploy/.env is never
# touched), drives the relay over MCP, forces a storage fault, then asks Traceway's
# API for: the "POST /mcp/{token}" endpoint (traces arrived), an issue for the
# storage fault (errors arrived via the OTLP exception event, no Sentry), and the
# absence of message text and tokens anywhere in what Traceway shows.
set -euo pipefail
IMAGE="${1:?usage: traceway-smoke.sh <relay-image:tag>}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RELAY_PORT="${RELAY_PORT:-18788}"
TW_PORT="${TRACEWAY_PORT:-18080}"
WAIT_S="${TRACEWAY_WAIT_S:-90}"

WORK=$(mktemp -d)
PROJECT="relay-traceway-$$"
fails=0
ok() { echo "ok   $1"; }
bad() {
    echo "FAIL $1"
    fails=$((fails + 1))
}
dc() { docker compose -p "$PROJECT" --project-directory "$WORK/deploy" -f "$WORK/deploy/compose.yaml" -f "$WORK/deploy/compose.traceway.yaml" "$@"; }
cleanup() {
    if [ "$fails" -ne 0 ] || [ "${KEEP_LOGS:-}" = 1 ]; then
        echo "--- traceway logs ---"
        dc logs --no-color --tail 60 traceway 2>&1 || true
        echo "--- relay logs ---"
        dc logs --no-color --tail 30 relay 2>&1 || true
    fi
    dc down -v --remove-orphans >/dev/null 2>&1 || true
    rm -rf "$WORK"
}
trap cleanup EXIT

# Scratch deployment: same compose files, test-only secrets and ports.
cp -r "$ROOT/deploy" "$WORK/deploy"
mkdir -p "$WORK/scripts"
cp "$ROOT/scripts/setup-traceway.sh" "$WORK/scripts/"
rm -f "$WORK/deploy/.env" "$WORK/deploy/traceway/bootstrap.yaml"
TA=$(openssl rand -hex 24)
TB=$(openssl rand -hex 24)
EMAIL="smoke@couple-relay.example"
PASS=$(openssl rand -hex 12)
{
    echo "RELAY_NAME_A=daniel"
    echo "RELAY_TOKEN_A=$TA"
    echo "RELAY_NAME_B=wife"
    echo "RELAY_TOKEN_B=$TB"
    echo "RELAY_IMAGE=${IMAGE%:*}"
    echo "RELAY_VERSION=${IMAGE##*:}"
    echo "TRACEWAY_PORT=$TW_PORT"
} >"$WORK/deploy/.env"
(cd "$WORK" && TRACEWAY_PASSWORD="$PASS" scripts/setup-traceway.sh --email "$EMAIL" >/dev/null)
TW_TOKEN=$(sed -n 's/^TRACEWAY_TOKEN=//p' "$WORK/deploy/.env")
# compose.yaml publishes the relay on 8787; move it so a local relay is not disturbed.
sed -i "s/127.0.0.1:8787:8787/127.0.0.1:$RELAY_PORT:8787/" "$WORK/deploy/compose.yaml"
export RELAY_IMAGE="${IMAGE%:*}" RELAY_VERSION="${IMAGE##*:}" TRACEWAY_PORT="$TW_PORT"

echo "== compose config"
dc config -q && ok "relay + traceway overlay parses" || bad "compose config"

echo "== start"
dc up -d --pull missing --no-build >/dev/null
TW="http://127.0.0.1:$TW_PORT"
JWT=""
for _ in $(seq 1 "$WAIT_S"); do
    JWT=$(curl -fsS -m 5 -X POST "$TW/api/login" -H 'Content-Type: application/json' \
        -d "$(jq -nc --arg e "$EMAIL" --arg p "$PASS" '{email:$e,password:$p}')" 2>/dev/null | jq -r '.token // empty') || true
    [ -n "$JWT" ] && break
    sleep 1
done
[ -n "$JWT" ] && ok "traceway up, bootstrap owner can sign in" || {
    bad "traceway login (bootstrap not applied or not up after ${WAIT_S}s)"
    exit 1
}
PID=$(curl -fsS -m 5 "$TW/api/projects" -H "Authorization: Bearer $JWT" | jq -r '.[] | select(.name=="couple-relay") | .id')
[ -n "$PID" ] && ok "bootstrap project couple-relay exists" || {
    bad "no couple-relay project"
    exit 1
}
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "$TW/api/otel/v1/traces" -H "Authorization: Bearer $TW_TOKEN" \
    -H 'Content-Type: application/json' -d '{"resourceSpans":[]}')
[ "$code" = 200 ] && ok "project token accepted on /api/otel/v1/traces" || bad "OTLP with project token -> $code"

RL="http://127.0.0.1:$RELAY_PORT"
rpc() { curl -fsS -m 10 -X POST "$RL/mcp/$1" -H 'Content-Type: application/json' -d "$2"; }
for _ in $(seq 1 30); do
    rpc "$TA" '{"jsonrpc":"2.0","id":0,"method":"ping"}' >/dev/null 2>&1 && break
    sleep 1
done

echo "== drive the relay"
SENT_MSG="SENTINEL-TW-MSG-$(openssl rand -hex 4)"
SENT_MOOD="SENTINEL-TW-MOOD-$(openssl rand -hex 4)"
R=$(rpc "$TA" '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"tw-smoke","version":"1"}}}')
jq -e '.result.serverInfo.name=="couple-relay"' >/dev/null <<<"$R" && ok initialize || bad "initialize: $R"
R=$(rpc "$TA" "$(jq -nc --arg m "$SENT_MSG" --arg mo "$SENT_MOOD" '{jsonrpc:"2.0",id:2,method:"tools/call",params:{name:"post_message",arguments:{message:$m,mood:$mo}}}')")
jq -e '.result.isError==false' >/dev/null <<<"$R" && ok post_message || bad "post_message: $R"
R=$(rpc "$TB" '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"read_messages","arguments":{}}}')
jq -e --arg m "$SENT_MSG" '.result.structuredContent.messages[0].message==$m' >/dev/null <<<"$R" && ok read_messages || bad "read_messages: $R"

echo "== storage fault"
dc exec -T relay sh -c 'rm -f /data/relay.dat && mkdir /data/relay.dat'
R=$(rpc "$TA" '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"post_message","arguments":{"message":"after the fault"}}}')
jq -e '.result.isError==true' >/dev/null <<<"$R" && ok "post on broken storage is a clean tool error" || bad "post on broken storage: $R"
dc exec -T relay sh -c 'rmdir /data/relay.dat'

echo "== what traceway received"
FROM=$(date -u -d '-1 hour' +%Y-%m-%dT%H:%M:%SZ)
TO=$(date -u -d '+1 hour' +%Y-%m-%dT%H:%M:%SZ)
Q=$(jq -nc --arg f "$FROM" --arg t "$TO" '{fromDate:$f,toDate:$t,orderBy:"count",pagination:{page:1,pageSize:100},includeArchived:true}')
api() { curl -fsS -m 10 -X POST "$TW/api/$1?projectId=$PID" -H "Authorization: Bearer $JWT" -H 'Content-Type: application/json' -d "$Q"; }
EXC="" EPS=""
for _ in $(seq 1 30); do
    EXC=$(api exception-stack-traces 2>/dev/null || true)
    EPS=$(api endpoints/grouped 2>/dev/null || true)
    if jq -e '[.data[]? | tostring | test("storage\\.")] | any' >/dev/null 2>&1 <<<"$EXC" &&
        jq -e '[.. | strings | test("/mcp/\\{token\\}")] | any' >/dev/null 2>&1 <<<"$EPS"; then
        break
    fi
    sleep 2
done
jq -e '[.. | strings | test("/mcp/\\{token\\}")] | any' >/dev/null 2>&1 <<<"$EPS" &&
    ok "traces: endpoint POST /mcp/{token} listed" || bad "no /mcp/{token} endpoint in Traceway: $(head -c 600 <<<"$EPS")"
jq -e '[.data[]? | tostring | test("storage\\.")] | any' >/dev/null 2>&1 <<<"$EXC" &&
    ok "errors: storage fault grouped as an issue" || bad "no storage.* issue in Traceway: $(head -c 600 <<<"$EXC")"

ALL="$EXC$EPS"
leaks=0
for s in "$SENT_MSG" "$SENT_MOOD" "$TA" "$TB"; do
    if grep -qF -- "$s" <<<"$ALL"; then
        bad "privacy: Traceway shows ${s:0:14}..."
        leaks=$((leaks + 1))
    fi
done
[ "$leaks" -eq 0 ] && ok "privacy: no message text or tokens in Traceway"

echo
if [ "$fails" -eq 0 ]; then echo "traceway smoke: all checks passed"; else echo "traceway smoke: $fails failed"; fi
[ "$fails" -eq 0 ]
