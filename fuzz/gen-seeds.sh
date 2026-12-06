#!/usr/bin/env bash
# Generate the seed corpus (raw HTTP requests, as the relay sees them on
# stdin) from the request shapes used in tests/run-tests.sh.
# usage: fuzz/gen-seeds.sh [outdir]   (default fuzz/corpus)
set -eu
OUT="${1:-$(cd "$(dirname "$0")" && pwd)/corpus}"
mkdir -p "$OUT"
TA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
TB="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
n=0
# req NAME METHOD PATH BODY [extra header line]
req() {
    local name="$1" method="$2" path="$3" body="${4-}" extra="${5-}"
    {
        printf '%s %s HTTP/1.1\r\nHost: 127.0.0.1\r\n' "$method" "$path"
        if [ -n "$body" ]; then
            printf 'Content-Type: application/json\r\nAccept: application/json, text/event-stream\r\n'
            printf 'Content-Length: %d\r\n' "${#body}"
        fi
        [ -n "$extra" ] && printf '%s\r\n' "$extra"
        printf '\r\n'
        [ -n "$body" ] && printf '%s' "$body"
    } > "$OUT/$name.http"
    n=$((n+1))
}
call() { printf '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"%s","arguments":%s}}' "$1" "$2"; }

# [http]
req http-unknown-token POST /mcp/nope '{}'
req http-no-token POST /mcp/ '{}'
req http-root GET /
req http-get-endpoint GET /mcp/$TA
req http-delete-endpoint DELETE /mcp/$TA
req http-query-string POST "/mcp/$TA?x=1" '{"jsonrpc":"2.0","id":1,"method":"ping"}'
req http-oversize POST /mcp/$TA "{\"a\":\"$(head -c 17000 /dev/zero | tr '\0' 'x')\"}"
# [lifecycle]
req rpc-initialize POST /mcp/$TA '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}'
req rpc-initialize-old POST /mcp/$TB '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}'
req rpc-initialize-unknown-ver POST /mcp/$TA '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}'
req rpc-notification POST /mcp/$TA '{"jsonrpc":"2.0","method":"notifications/initialized"}'
req rpc-ping POST /mcp/$TA '{"jsonrpc":"2.0","id":7,"method":"ping"}'
req rpc-string-id POST /mcp/$TA '{"jsonrpc":"2.0","id":"abc-1","method":"ping"}'
req rpc-id-after-method POST /mcp/$TA '{"jsonrpc":"2.0","method":"ping","params":{},"id":42}'
req rpc-unknown-method POST /mcp/$TA '{"jsonrpc":"2.0","id":1,"method":"nope"}'
req rpc-missing-method POST /mcp/$TA '{"jsonrpc":"2.0","id":1}'
req rpc-tools-list POST /mcp/$TA '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
# [post_message]
req post-full POST /mcp/$TB "$(call post_message '{"mood":"angry","wants":"talk","urgency":"tonight","about":"dishes","message":"She said \"the sink is full AGAIN\"\nTalk after bedtime."}')"
req post-unicode POST /mcp/$TA "$(call post_message '{"message":"Unicode ok: café ☕ 🦕"}')"
req post-missing-message POST /mcp/$TA "$(call post_message '{"mood":"fine"}')"
req post-empty-message POST /mcp/$TA "$(call post_message '{"message":""}')"
req post-nonstring-message POST /mcp/$TA "$(call post_message '{"message":123}')"
req post-long-about POST /mcp/$TA "$(call post_message "{\"message\":\"hi\",\"about\":\"$(head -c 500 /dev/zero | tr '\0' 'z')\"}")"
req post-nonstring-mood POST /mcp/$TA "$(call post_message '{"message":"hi","mood":7}')"
req post-long-message POST /mcp/$TA "$(call post_message "{\"message\":\"$(head -c 4500 /dev/zero | tr '\0' 'y')\"}")"
req post-key-in-value POST /mcp/$TA "$(call post_message '{"message":"hello","wants":"\"to\": trick"}')"
req post-unknown-tool POST /mcp/$TA "$(call nope '{}')"
# [read_messages]
req read-default POST /mcp/$TA "$(call read_messages '{}')"
req read-sent POST /mcp/$TA "$(call read_messages '{"box":"sent"}')"
req read-all POST /mcp/$TA "$(call read_messages '{"box":"all"}')"
req read-since POST /mcp/$TB "$(call read_messages '{"since_id":2}')"
req read-since-string POST /mcp/$TB "$(call read_messages '{"since_id":"2"}')"
req read-limit POST /mcp/$TB "$(call read_messages '{"limit":3}')"
req read-limit-huge POST /mcp/$TB "$(call read_messages '{"limit":500}')"
req read-bogus-box POST /mcp/$TB "$(call read_messages '{"box":"bogus"}')"
# framing edge shapes
req frame-lf-only POST /mcp/$TA '{"jsonrpc":"2.0","id":1,"method":"ping"}'
sed -i 's/\r$//' "$OUT/frame-lf-only.http"
printf 'POST /mcp/%s HTTP/1.1\r\nContent-Length: 500\r\n\r\n{"jsonrpc":"2.0","id":1,"method":"ping"}' "$TA" > "$OUT/frame-clen-lies-long.http"
printf 'POST /mcp/%s HTTP/1.1\r\nContent-Length: 5\r\n\r\n{"jsonrpc":"2.0","id":1,"method":"ping"}' "$TA" > "$OUT/frame-clen-lies-short.http"
printf 'POST /mcp/%s HTTP/1.1\r\nContent-Length: 99999999999\r\n\r\n{}' "$TA" > "$OUT/frame-clen-huge.http"
printf 'POST /mcp/%s HTTP/1.1\r\nContent-Length: -5\r\n\r\n{}' "$TA" > "$OUT/frame-clen-negative.http"
printf 'POST /mcp/%s HTTP/1.1\r\ncontent-length: 2\r\n\r\n{}' "$TA" > "$OUT/frame-clen-lowercase.http"
printf 'POST /mcp/%s HTTP/1.1\r\nContent-Length: 40' "$TA" > "$OUT/frame-truncated-headers.http"
printf 'POST' > "$OUT/frame-truncated-request-line.http"
printf '\r\n\r\n' > "$OUT/frame-blank.http"
echo "generated $(ls "$OUT" | wc -l) seeds in $OUT"
