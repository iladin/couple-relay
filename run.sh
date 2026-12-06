#!/bin/sh
# Listen on localhost only. Cloudflare Tunnel or Tailscale Funnel provides TLS and the public URL.
# socat forks one ./relay per connection; flock serializes access to relay.dat.
cd "$(dirname "$0")" || exit 1
PORT="${PORT:-8787}"
BIND="${BIND:-127.0.0.1}"
exec socat -T 30 TCP-LISTEN:"$PORT",bind="$BIND",reuseaddr,fork \
     EXEC:"flock relay.lock ./relay"
