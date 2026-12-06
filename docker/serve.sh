#!/bin/sh
# Same socat+flock invocation as run.sh, but with state under $DATA_DIR.
# (run.sh does cd "$(dirname "$0")"; here the binary lives in /app and the
# state in /data, so the relay, which opens relay.conf/relay.dat relative to
# its cwd, must start in /data.)
cd "${DATA_DIR:-/data}" || exit 1
exec socat -T 30 TCP-LISTEN:"${PORT:-8787}",bind="${BIND:-0.0.0.0}",reuseaddr,fork \
     EXEC:"flock relay.lock ${RELAY_BIN:-/app/relay}"
