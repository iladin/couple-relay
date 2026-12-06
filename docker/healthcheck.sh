#!/bin/bash
# curl-free health check: JSON-RPC ping over /dev/tcp, expects HTTP 200.
DATA_DIR="${DATA_DIR:-/data}"
token=$(awk 'NF && $1 !~ /^#/ {print $2; exit}' "$DATA_DIR/relay.conf") || exit 1
[ -n "$token" ] || exit 1
body='{"jsonrpc":"2.0","id":1,"method":"ping"}'
exec 3<>"/dev/tcp/127.0.0.1/${PORT:-8787}" || exit 1
printf 'POST /mcp/%s HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: %s\r\nConnection: close\r\n\r\n%s' \
  "$token" "${#body}" "$body" >&3
IFS= read -r -t 4 status <&3 || exit 1
case "$status" in *" 200 "*) exit 0 ;; *) exit 1 ;; esac
