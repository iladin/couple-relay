#!/bin/bash
# Smoke test for the container image: docker/smoke.sh <image> [host-port]
# Starts the container with generated tokens, checks initialize, a post_message /
# read_messages round trip, the token-length guard and the container healthcheck.
set -euo pipefail
IMAGE="${1:?usage: smoke.sh <image> [port]}"
PORT="${2:-18787}"
NAME="relay-smoke-$$"
TA=$(head -c24 /dev/urandom | od -An -tx1 | tr -d ' \n')
TB=$(head -c24 /dev/urandom | od -An -tx1 | tr -d ' \n')
fails=0
cleanup() { docker rm -f "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT
check() { # NAME JSON JQ-FILTER
  if printf '%s' "$2" | jq -e "$3" >/dev/null 2>&1; then echo "ok   $1"; else echo "FAIL $1: $2"; fails=$((fails+1)); fi
}
rpc() { curl -fsS -m 10 -X POST "http://127.0.0.1:$PORT/mcp/$1" -H 'Content-Type: application/json' -d "$2"; }

echo "== refuses a short token"
if docker run --rm -e RELAY_NAME_A=daniel -e RELAY_TOKEN_A=short -e RELAY_NAME_B=wife -e RELAY_TOKEN_B="$TB" "$IMAGE" >/dev/null 2>&1; then
  echo "FAIL short token accepted"; fails=$((fails+1)); else echo "ok   short token rejected"; fi

echo "== starts and serves"
docker run -d --name "$NAME" --read-only --cap-drop ALL --security-opt no-new-privileges \
  --tmpfs /data:uid=10001,gid=10001,mode=0700 -p "127.0.0.1:$PORT:8787" \
  -e RELAY_NAME_A=daniel -e RELAY_TOKEN_A="$TA" -e RELAY_NAME_B=wife -e RELAY_TOKEN_B="$TB" "$IMAGE" >/dev/null
for _ in $(seq 1 30); do
  rpc "$TA" '{"jsonrpc":"2.0","id":1,"method":"ping"}' >/dev/null 2>&1 && break; sleep 1
done
R=$(rpc "$TA" '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"smoke","version":"1"}}}')
check initialize "$R" '.result.serverInfo.name == "couple-relay"'
R=$(rpc "$TA" '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"post_message","arguments":{"message":"smoke test note"}}}')
check post_message "$R" '.result.isError == false'
R=$(rpc "$TB" '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"read_messages","arguments":{}}}')
check read_messages "$R" '.result.structuredContent.messages[0].message == "smoke test note"'
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:$PORT/mcp/wrongtoken" -d '{}')
[ "$code" = 404 ] && echo "ok   bad token -> 404" || { echo "FAIL bad token -> $code"; fails=$((fails+1)); }

echo "== healthcheck"
for _ in $(seq 1 20); do
  s=$(docker inspect -f '{{.State.Health.Status}}' "$NAME"); [ "$s" = healthy ] && break; sleep 2
done
[ "$s" = healthy ] && echo "ok   container healthy" || { echo "FAIL health=$s"; fails=$((fails+1)); }

[ "$fails" -eq 0 ] && echo "SMOKE PASSED" || { echo "SMOKE FAILED ($fails)"; exit 1; }
