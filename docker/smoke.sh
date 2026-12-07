#!/bin/bash
# Smoke test for the container image: docker/smoke.sh <image> [host-port]
# Starts the container with generated tokens, checks initialize, a post_message /
# read_messages round trip, the token-length guard, GET /healthz (with and without an
# allowed Host) and the container healthcheck.
# OBS_EXPECT=1 (an image built with OBS=1): also runs a second container pointed at a
# stub OTLP collector (docker/otlp-stub.py on the host) and expects it to receive a
# POST /v1/traces. Leave unset for the lean OBS=0 image.
set -euo pipefail
IMAGE="${1:?usage: smoke.sh <image> [port]}"
PORT="${2:-18787}"
NAME="relay-smoke-$$"
TA=$(head -c24 /dev/urandom | od -An -tx1 | tr -d ' \n')
TB=$(head -c24 /dev/urandom | od -An -tx1 | tr -d ' \n')
fails=0
STUB_PID=""
cleanup() {
    docker rm -f "$NAME" "$NAME-obs" >/dev/null 2>&1 || true
    [ -z "$STUB_PID" ] || kill "$STUB_PID" 2>/dev/null || true
}
trap cleanup EXIT
check() { # NAME JSON JQ-FILTER
    if printf '%s' "$2" | jq -e "$3" >/dev/null 2>&1; then echo "ok   $1"; else
        echo "FAIL $1: $2"
        fails=$((fails + 1))
    fi
}
rpc() { curl -fsS -m 10 -X POST "http://127.0.0.1:$PORT/mcp/$1" -H 'Content-Type: application/json' -d "$2"; }

echo "== refuses a short token"
if docker run --rm -e RELAY_NAME_A=daniel -e RELAY_TOKEN_A=short -e RELAY_NAME_B=wife -e RELAY_TOKEN_B="$TB" "$IMAGE" >/dev/null 2>&1; then
    echo "FAIL short token accepted"
    fails=$((fails + 1))
else echo "ok   short token rejected"; fi

echo "== starts and serves"
# RELAY_ALLOW_HOSTS makes the entrypoint add localhost/127.0.0.1, which the health
# check and the curl calls below rely on.
docker run -d --name "$NAME" --read-only --cap-drop ALL --security-opt no-new-privileges \
    --tmpfs /data:uid=10001,gid=10001,mode=0700 --tmpfs /tmp -p "127.0.0.1:$PORT:8787" \
    -e RELAY_ALLOW_HOSTS=relay.example.com -e RELAY_NAME_A=daniel -e RELAY_TOKEN_A="$TA" -e RELAY_NAME_B=wife -e RELAY_TOKEN_B="$TB" "$IMAGE" >/dev/null
for _ in $(seq 1 30); do
    rpc "$TA" '{"jsonrpc":"2.0","id":1,"method":"ping"}' >/dev/null 2>&1 && break
    sleep 1
done
if ! rpc "$TA" '{"jsonrpc":"2.0","id":1,"method":"ping"}' >/dev/null 2>&1; then
    echo "--- server did not answer; container diagnostics ---"
    docker logs "$NAME" 2>&1 | tail -30 || true
    docker exec "$NAME" sh -c 'ldd /app/relay; ls -la /app /data' 2>&1 | tail -30 || true
    printf 'POST /mcp/%s HTTP/1.1\r\nContent-Length: 40\r\n\r\n{"jsonrpc":"2.0","id":1,"method":"ping"}' "$TA" |
        docker exec -i -w /data "$NAME" /app/relay 2>&1 | head -5 || true
fi
R=$(rpc "$TA" '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"smoke","version":"1"}}}')
check initialize "$R" '.result.serverInfo.name == "couple-relay"'
R=$(rpc "$TA" '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"post_message","arguments":{"message":"smoke test note"}}}')
check post_message "$R" '.result.isError == false'
R=$(rpc "$TB" '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"read_messages","arguments":{}}}')
check read_messages "$R" '.result.structuredContent.messages[0].message == "smoke test note"'
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:$PORT/mcp/wrongtoken" -d '{}')
[ "$code" = 404 ] && echo "ok   bad token -> 404" || {
    echo "FAIL bad token -> $code"
    fails=$((fails + 1))
}

code=$(curl -s -o /tmp/healthz.$$ -w '%{http_code}' -H 'Host: relay.example.com' "http://127.0.0.1:$PORT/healthz")
if [ "$code" = 200 ] && jq -e '.status == "ok"' /tmp/healthz.$$ >/dev/null 2>&1; then echo "ok   GET /healthz"; else
    echo "FAIL GET /healthz -> $code"
    fails=$((fails + 1))
fi
rm -f /tmp/healthz.$$
code=$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: evil.example' "http://127.0.0.1:$PORT/healthz")
[ "$code" = 403 ] && echo "ok   disallowed Host -> 403" || {
    echo "FAIL disallowed Host -> $code"
    fails=$((fails + 1))
}

echo "== healthcheck"
for _ in $(seq 1 20); do
    s=$(docker inspect -f '{{.State.Health.Status}}' "$NAME")
    [ "$s" = healthy ] && break
    sleep 2
done
[ "$s" = healthy ] && echo "ok   container healthy" || {
    echo "FAIL health=$s"
    fails=$((fails + 1))
}

if [ "${OBS_EXPECT:-0}" = 1 ]; then
    echo "== telemetry reaches a stub collector (OBS=1 image)"
    STUBLOG=$(mktemp)
    STUBPORT=$((PORT + 1))
    python3 -I "$(dirname "$0")/otlp-stub.py" "$STUBPORT" "$STUBLOG" &
    STUB_PID=$!
    sleep 1
    docker run -d --name "$NAME-obs" --read-only --cap-drop ALL --security-opt no-new-privileges \
        --tmpfs /data:uid=10001,gid=10001,mode=0700 --tmpfs /tmp --add-host host.docker.internal:host-gateway \
        -p "127.0.0.1:$((PORT + 2)):8787" \
        -e OTEL_EXPORTER_OTLP_ENDPOINT="http://host.docker.internal:$STUBPORT" \
        -e RELAY_NAME_A=daniel -e RELAY_TOKEN_A="$TA" -e RELAY_NAME_B=wife -e RELAY_TOKEN_B="$TB" "$IMAGE" >/dev/null
    for _ in $(seq 1 30); do
        curl -fsS -m 5 -X POST "http://127.0.0.1:$((PORT + 2))/mcp/$TA" -d '{"jsonrpc":"2.0","id":1,"method":"ping"}' >/dev/null 2>&1 && break
        sleep 1
    done
    for _ in $(seq 1 20); do
        grep -q '^/v1/traces ' "$STUBLOG" && break
        sleep 0.5
    done
    if grep -q '^/v1/traces ' "$STUBLOG"; then echo "ok   span exported to stub collector"; else
        echo "FAIL no OTLP POST received"
        docker logs "$NAME-obs" 2>&1 | tail -5
        fails=$((fails + 1))
    fi
    rm -f "$STUBLOG"
fi

[ "$fails" -eq 0 ] && echo "SMOKE PASSED" || {
    echo "SMOKE FAILED ($fails)"
    exit 1
}
