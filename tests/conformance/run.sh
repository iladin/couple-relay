#!/usr/bin/env bash
# Run the official MCP conformance suite against a live couple-relay.
#
# Usage: tests/conformance/run.sh [path/to/relay]      (default ./relay)
# Env:   CONFORMANCE_PKG   npm spec (default @modelcontextprotocol/conformance@0.1.16)
#        SCENARIOS         override the scenario list (space separated)
# Needs: socat, flock, curl, jq, node/npx
#
# Compares each scenario's outcome with tests/conformance/expected-failures.txt
# and fails only on unexpected failures or unexpected passes.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
RELAY_BIN="$(cd "$(dirname "${1:-./relay}")" && pwd)/$(basename "${1:-./relay}")"
PKG="${CONFORMANCE_PKG:-@modelcontextprotocol/conformance@0.1.16}"
BASELINE="$HERE/expected-failures.txt"
WORK="$HERE/.work/$$"
TA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
TB="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
SOCAT_PID=""

# Scenarios that make sense for a tools-only, stateless server. Everything
# else in `conformance list --server` is skipped; see README.md for reasons.
DEFAULT_SCENARIOS="server-initialize ping tools-list server-sse-polling dns-rebinding-protection"
SCENARIOS="${SCENARIOS:-$DEFAULT_SCENARIOS}"

for tool in socat flock curl jq npx; do
    command -v "$tool" >/dev/null || {
        echo "missing dependency: $tool"
        exit 2
    }
done
[ -x "$RELAY_BIN" ] || {
    echo "relay binary not found: $RELAY_BIN (run make first)"
    exit 2
}

cleanup() {
    [ -n "$SOCAT_PID" ] && kill "$SOCAT_PID" 2>/dev/null
    wait 2>/dev/null
    rm -rf "$WORK"
}
trap cleanup EXIT

mkdir -p "$WORK"
cp "$RELAY_BIN" "$WORK/relay"
printf 'daniel %s\nwife %s\nallow-host localhost\nallow-host 127.0.0.1\n' "$TA" "$TB" >"$WORK/relay.conf"
PORT=$((20000 + RANDOM % 20000))
(cd "$WORK" && exec socat -T 10 TCP-LISTEN:"$PORT",bind=127.0.0.1,reuseaddr,fork \
    EXEC:"flock relay.lock ./relay" 2>/dev/null) &
SOCAT_PID=$!
up=0
for _ in $(seq 50); do
    curl -s -o /dev/null "http://127.0.0.1:$PORT/" 2>/dev/null && {
        up=1
        break
    }
    sleep 0.1
done
[ $up = 1 ] || {
    echo "server did not start"
    exit 2
}
URL="http://127.0.0.1:$PORT/mcp/$TA"

EXPECTED_FAIL=$(grep -v '^[[:space:]]*#' "$BASELINE" 2>/dev/null | awk 'NF{print $1}')
unexpected=0
echo "conformance ($PKG) against $URL"
for sc in $SCENARIOS; do
    out="$WORK/out-$sc"
    mkdir -p "$out"
    log=$(cd "$WORK" && timeout 120 npx -y "$PKG" server --url "$URL" --scenario "$sc" \
        --output-dir "$out" 2>&1)
    rc=$?
    if [ $rc -eq 0 ]; then actual=pass; else actual=fail; fi
    if printf '%s\n' "$EXPECTED_FAIL" | grep -qx "$sc"; then want=fail; else want=pass; fi
    if [ "$actual" = "$want" ]; then
        printf '  ok    %-28s %s%s\n' "$sc" "$actual" "$([ "$want" = fail ] && echo ' (expected failure)')"
    else
        unexpected=$((unexpected + 1))
        if [ "$actual" = fail ]; then label="UNEXPECTED FAIL"; else label="UNEXPECTED PASS (remove from expected-failures.txt)"; fi
        printf '  BAD   %-28s %s\n' "$sc" "$label"
        printf '%s\n' "$log" | tail -40 | sed 's/^/        /'
    fi
done
echo
if [ $unexpected -ne 0 ]; then
    echo "conformance: $unexpected unexpected result(s)"
    exit 1
fi
echo "conformance: all scenarios matched the baseline"
