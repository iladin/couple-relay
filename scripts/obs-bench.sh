#!/usr/bin/env bash
# Request latency of the relay with and without libobs.
#
# usage: scripts/obs-bench.sh <relay-stub-build> <relay-obs-build> [N=200]
#   relay-stub-build: plain `make` binary (no-op obs_stub.cbl)
#   relay-obs-build:  `make OBS=1` binary (real libobs, libs found by rpath)
#
# Cases (each N requests, 10 warm-up first, one at a time through socat):
#   stub                  baseline
#   obs, no telemetry     libobs linked, no env: the no-op path
#   obs, OTLP             OTEL_EXPORTER_OTLP_ENDPOINT -> capture server (protobuf)
#   obs, OTLP + Sentry    plus SENTRY_DSN (no errors, so init/close cost only)
# Workloads: ping (one span) and read_messages (span + relay.store.scan child).
# Two clocks: "response" = curl time_total (last body byte), "close" = until
# socat closes the connection, i.e. until the relay process has exited and
# flushed telemetry (tests/integration/http_probe.py). flock serialises
# requests, so "close" is what a following request actually waits for.
# Needs: socat flock curl python3 awk. Prints a markdown table.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/.."
STUB="$(readlink -f "${1:?usage: obs-bench.sh <relay-stub> <relay-obs> [N]}")"
OBSB="$(readlink -f "${2:?usage: obs-bench.sh <relay-stub> <relay-obs> [N]}")"
N="${3:-200}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/obs-bench.XXXXXX")"
PIDS=()
cleanup() {
    for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; done
    wait 2>/dev/null
    rm -rf "$TMP"
}
trap cleanup EXIT
TA="TOKdaniel-aaaa1111bbbb2222cccc3333"
TB="TOKwife-dddd4444eeee5555ffff6666gggg"
PING='{"jsonrpc":"2.0","id":1,"method":"ping"}'
READ='{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"read_messages","arguments":{"limit":10}}}'

free_port() { python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])'; }
listening() { grep -qi ":$(printf '%04X' "$1") [0-9A-F:]* 0A " /proc/net/tcp; }

CAPDIR="$TMP/cap"
mkdir -p "$CAPDIR"
python3 "$ROOT/obs/tests/capture_server.py" --out "$CAPDIR" >"$TMP/cap.port" &
PIDS+=($!)
for _ in $(seq 50); do
    grep -q PORT= "$TMP/cap.port" && break
    sleep 0.1
done
CAP=$(sed -n 's/^PORT=//p' "$TMP/cap.port")

pct() { # P < values on stdin (one per line)
    sort -n | awk -v p="$1" '{a[NR]=$1} END{i=int(p*NR/100); if (i<p*NR/100) i++; if (i<1) i=1; printf "%.1f", a[i]}'
}

run_case() { # LABEL BINARY [ENV=VAL ...]
    local label=$1 bin=$2
    shift 2
    local w="$TMP/w-$label"
    mkdir -p "$w"
    ln -sf "$bin" "$w/relay"
    printf 'daniel %s\nwife %s\n' "$TA" "$TB" >"$w/relay.conf"
    local port
    port=$(free_port)
    (cd "$w" && exec env "$@" socat -T 20 TCP-LISTEN:"$port",bind=127.0.0.1,reuseaddr,fork \
        EXEC:"flock relay.lock ./relay" 2>/dev/null) &
    local pid=$!
    PIDS+=("$pid")
    for _ in $(seq 50); do
        listening "$port" && break
        sleep 0.1
    done
    for i in $( # a store with some notes, for the read workload
        seq 20
    ); do
        curl -sS -o /dev/null -X POST "http://127.0.0.1:$port/mcp/$TB" --data-binary \
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"post_message\",\"arguments\":{\"message\":\"bench note $i\"}}}"
    done
    local wl body
    for wl in ping read; do
        [ $wl = ping ] && body=$PING || body=$READ
        python3 -I "$HERE/../tests/integration/http_probe.py" "$port" POST "/mcp/$TA" --body "$body" --repeat 10 >/dev/null
        : >"$TMP/curl.$label.$wl"
        for _ in $(seq "$N"); do
            curl -sS -o /dev/null -w '%{time_total}\n' -X POST "http://127.0.0.1:$port/mcp/$TA" \
                --data-binary "$body" | awk '{printf "%.3f\n", $1*1000}' >>"$TMP/curl.$label.$wl"
        done
        python3 -I "$HERE/../tests/integration/http_probe.py" "$port" POST "/mcp/$TA" --body "$body" \
            --repeat "$N" | awk '{print $2}' >"$TMP/close.$label.$wl"
    done
    kill "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
}

run_case stub "$STUB"
run_case noop "$OBSB"
run_case otlp "$OBSB" "OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:$CAP"
run_case otlpsentry "$OBSB" "OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:$CAP" "SENTRY_DSN=http://k@127.0.0.1:$CAP/1" "OBS_SENTRY_DB=$TMP/sdb"

echo "relay latency, ms, N=$N per cell ($(date -u +%F), $(nproc) CPUs)"
echo
echo "| Workload | Case | response p50 | response p95 | close p50 | close p95 | p95 over stub (close) |"
echo "|---|---|---|---|---|---|---|"
for wl in ping read; do
    base=$(pct 95 <"$TMP/close.stub.$wl")
    for c in stub:"stub (no-op COBOL stubs)" noop:"libobs linked, no telemetry env" otlp:"OTLP protobuf to capture server" otlpsentry:"OTLP + Sentry DSN (no errors)"; do
        k=${c%%:*}
        name=${c#*:}
        rp50=$(pct 50 <"$TMP/curl.$k.$wl")
        rp95=$(pct 95 <"$TMP/curl.$k.$wl")
        cp50=$(pct 50 <"$TMP/close.$k.$wl")
        cp95=$(pct 95 <"$TMP/close.$k.$wl")
        d=$(awk -v a="$cp95" -v b="$base" 'BEGIN{printf "%+.1f", a-b}')
        echo "| $wl | $name | $rp50 | $rp95 | $cp50 | $cp95 | $d |"
    done
done
