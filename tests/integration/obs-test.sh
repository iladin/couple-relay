#!/usr/bin/env bash
# Integration test: relay built with `make OBS=1` against a fake OTLP collector
# and a fake Sentry (obs/tests/capture_server.py).
#
# usage: tests/integration/obs-test.sh <path-to-relay-built-with-OBS=1>
# needs: socat flock curl jq python3; libgcobol on LD_LIBRARY_PATH for
#        source-built compilers. Exit status is non-zero on any failure.
#
# Asserts: spans (and their attributes) for initialize, post_message,
# read_messages, healthz and 404; traceparent propagation; a privacy sentinel
# sweep over everything the fake collector and fake Sentry received (JSON and
# protobuf OTLP, Sentry envelopes); a storage fault becomes a scrubbed Sentry
# event with the request's trace id; a config fault likewise; a dead or
# black-holed collector neither breaks responses nor adds more than 300 ms.
# shellcheck disable=SC2010  # listing capture dirs we created ourselves
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
RELAY_BIN="$(cd "$(dirname "${1:?usage: obs-test.sh <relay built with OBS=1>}")" && pwd)/$(basename "$1")"
CAPTURE="$ROOT/obs/tests/capture_server.py"
DUMP="$HERE/capture_dump.py"
PROBE="$HERE/http_probe.py"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/obs-test.XXXXXX")"
PASS=0
FAIL=0
PIDS=()

for tool in socat flock curl jq python3; do
    command -v "$tool" >/dev/null || {
        echo "missing dependency: $tool"
        exit 2
    }
done
[ -x "$RELAY_BIN" ] || {
    echo "relay binary not found: $RELAY_BIN"
    exit 2
}
[ -f "$CAPTURE" ] || {
    echo "capture harness not found: $CAPTURE"
    exit 2
}

cleanup() {
    for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; done
    wait 2>/dev/null
    rm -rf "$TMP"
}
trap cleanup EXIT

ok() {
    PASS=$((PASS + 1))
    printf '  ok    %s\n' "$1"
}
bad() {
    FAIL=$((FAIL + 1))
    printf '  FAIL  %s\n        %s\n' "$1" "${2:0:600}"
}
expect_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected '$3', got '$2'"; fi; }
expect_jq() { # NAME JSON FILTER
    if printf '%s' "$2" | jq -e "$3" >/dev/null 2>&1; then ok "$1"; else bad "$1" "$3 on $(printf '%s' "$2" | head -c 500)"; fi
}

TA="TOKdaniel-aaaa1111bbbb2222cccc3333"     # daniel (real, >= 24 chars)
TB="TOKwife-dddd4444eeee5555ffff6666gggg"   # wife
TUNK="TOKunknown-SENTINEL-URL-9d1e4b7a2c55" # not configured: must never leave the box either
S_MSG="SENTINEL-MSG-7f3a"
S_MOOD="SENTINEL-MOOD-91bc"
S_WANTS="SENTINEL-WANTS-c4d2"
S_ABOUT="SENTINEL-ABOUT-5e60"
S_URG="SENTINEL-URG-2b8f"
CONF="daniel $TA
wife $TB"
ALLOWED='["http.request.method","http.response.status_code","http.route","mcp.method","mcp.protocol_version","mcp.tool","relay.box","relay.caller","relay.error.code","relay.note_id","relay.result_count","relay.store.records","user_agent.original"]'

free_port() { python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])'; }
listening() { grep -qi ":$(printf '%04X' "$1") [0-9A-F:]* 0A " /proc/net/tcp; }

# start_capture NAME [MODE] -> CAP_DIR_<name>, CAP_PORT_<name>
start_capture() {
    local name=$1 mode=${2:-ok} dir="$TMP/cap-$1"
    mkdir -p "$dir"
    python3 "$CAPTURE" --out "$dir" --mode "$mode" >"$TMP/cap-$name.port" &
    PIDS+=($!)
    for _ in $(seq 50); do
        grep -q PORT= "$TMP/cap-$name.port" && break
        sleep 0.1
    done
    CAP_DIR=$dir
    CAP_PORT=$(sed -n 's/^PORT=//p' "$TMP/cap-$name.port")
    [ -n "$CAP_PORT" ] || {
        echo "capture server did not start"
        exit 2
    }
}

# start_relay NAME CONF [ENV=VAL ...]: socat + relay in $TMP/<name>; sets PORT, WORK
start_relay() {
    local name=$1 conf=$2
    shift 2
    WORK="$TMP/relay-$name"
    mkdir -p "$WORK"
    ln -sf "$RELAY_BIN" "$WORK/relay" # symlink: $ORIGIN rpath resolves to the real binary
    printf '%s\n' "$conf" >"$WORK/relay.conf"
    PORT=$(free_port)
    (cd "$WORK" && exec env OBS_SENTRY_DB="$WORK/sentry-db" "$@" \
        socat -T 10 TCP-LISTEN:"$PORT",bind=127.0.0.1,reuseaddr,fork \
        EXEC:"flock relay.lock ./relay" 2>/dev/null) &
    PIDS+=($!)
    # a TCP connect would fork a relay (and emit a span), so look at /proc instead
    for _ in $(seq 50); do
        listening "$PORT" && return 0
        sleep 0.1
    done
    echo "server did not start"
    exit 2
}

URL() { echo "http://127.0.0.1:$PORT"; }
rpc() { # TOKEN BODY [curl args...]
    local tok=$1 body=$2
    shift 2
    curl -sS -X POST "$(URL)/mcp/$tok" -H 'Content-Type: application/json' --data-binary "$body" "$@"
}
call() { # TOKEN TOOL ARGS [curl args...]
    local tok=$1 tool=$2 args=$3
    shift 3
    rpc "$tok" "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"$tool\",\"arguments\":$args}}" "$@"
}
code() { curl -sS -o /dev/null -w '%{http_code}' "$@"; }

dump() { python3 -I "$DUMP" "$1"; }
# wait_roots DIR N: until N relay.request spans arrived (JSON OTLP)
wait_roots() {
    for _ in $(seq 100); do
        n=$(dump "$1" | jq '[.spans[] | select(.name=="relay.request")] | length')
        [ "$n" -ge "$2" ] && return 0
        sleep 0.1
    done
    echo "  (timed out waiting for $2 root spans in $1, have $n)"
    return 1
}
wait_sentry() {
    for _ in $(seq 100); do
        n=$(dump "$1" | jq '.sentry | length')
        [ "$n" -ge "$2" ] && return 0
        sleep 0.1
    done
    echo "  (timed out waiting for $2 sentry events in $1, have $n)"
    return 1
}

TID1=4bf92f3577b34da6a3ce929d0e0e4736
PID1=00f067aa0ba902b7
TID2=0af7651916cd43dd8448eb211c80319c
PID2=b7ad6b7169203331
TID3=11112222333344445555666677778888
PID3=aaaabbbbccccdddd
TP1="00-$TID1-$PID1-01"
TP2="00-$TID2-$PID2-01"
TP3="00-$TID3-$PID3-01"

echo "obs integration test ($RELAY_BIN)"
# the version every surface must agree on
start_capture a
CAP_A=$CAP_DIR
start_relay a "$CONF" "OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:$CAP_PORT" \
    OBS_OTLP_PROTOCOL=http/json "SENTRY_DSN=http://testkey@127.0.0.1:$CAP_PORT/1" SENTRY_ENVIRONMENT=ci
N=0 # root spans expected so far

echo "[spans and attributes]"
HV=$(curl -sS "$(URL)/healthz" | jq -r .version)
N=$((N + 1))
R=$(rpc "$TA" '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}' -H "traceparent: $TP1")
N=$((N + 1))
expect_eq "initialize still answers with the stamped version" "$(printf '%s' "$R" | jq -r .result.serverInfo.version)" "$HV"
R=$(call "$TB" post_message "{\"message\":\"$S_MSG\",\"mood\":\"$S_MOOD\",\"wants\":\"$S_WANTS\",\"about\":\"$S_ABOUT\",\"urgency\":\"$S_URG\"}" -H "traceparent: $TP2")
N=$((N + 1))
expect_jq "post_message succeeded (sentinels are real traffic)" "$R" '.result.isError == false and .result.structuredContent.id == 1'
R=$(call "$TA" read_messages '{}')
N=$((N + 1))
expect_jq "read_messages returns the note" "$R" '.result.structuredContent.messages[0].message == "'"$S_MSG"'"'
R=$(call "$TA" read_messages '{"box":"sent"}')
N=$((N + 1))
curl -sS -o /dev/null "$(URL)/healthz" -H "traceparent: $TP3"
N=$((N + 1))
code -X POST "$(URL)/mcp/$TUNK" --data-binary '{}' >"$TMP/c404"
N=$((N + 1))
expect_eq "unknown token -> 404 as before" "$(cat "$TMP/c404")" 404
R=$(call "$TA" post_message '{"mood":"no message"}')
N=$((N + 1))
expect_jq "validation error stays a tool error" "$R" '.result.isError == true'
R=$(call "$TA" nonsense_tool '{}')
N=$((N + 1))
R=$(rpc "$TA" '{"jsonrpc":"2.0","id":2,"method":"weird/method with-text-'"$S_MSG"'"}')
N=$((N + 1))
curl -sS -o /dev/null -X POST "$(URL)/mcp/$TA" -H 'Origin: http://evil.example.com' --data-binary '{}'
N=$((N + 1))
curl -sS -o /dev/null -X POST "$(URL)/mcp/$TA" -H 'traceparent: zz-not-a-trace' --data-binary '{"jsonrpc":"2.0","id":1,"method":"ping"}'
N=$((N + 1))
curl -sS -o /dev/null -X POST "$(URL)/mcp/$TA" --data-binary '{"jsonrpc":"2.0","id":1,"method":"ping"}'
N=$((N + 1))
curl -sS -o /dev/null -X POST "$(URL)/mcp/$TA" --data-binary '{"jsonrpc":"2.0","id":1,"method":"ping"}'
N=$((N + 1))
wait_roots "$CAP_A" "$N" || bad "root spans arrived" "wanted $N"
D=$(dump "$CAP_A")
roots() { printf '%s' "$D" | jq -c "[.spans[] | select(.name==\"relay.request\") | $1]"; }
root1() { printf '%s' "$D" | jq -c "[.spans[] | select(.name==\"relay.request\") | select($1)][0]"; }
expect_eq "one root span per request" "$(printf '%s' "$D" | jq '[.spans[] | select(.name=="relay.request")] | length')" "$N"

INIT=$(root1 '.attrs["mcp.method"]=="initialize"')
expect_jq "initialize: trace id from traceparent" "$INIT" ".trace == \"$TID1\""
expect_jq "initialize: parent id from traceparent" "$INIT" ".parent == \"$PID1\""
expect_jq "initialize: http attributes" "$INIT" '.attrs["http.request.method"]=="POST" and .attrs["http.route"]=="/mcp/{token}" and .attrs["http.response.status_code"]==200'
expect_jq "initialize: caller and protocol" "$INIT" '.attrs["relay.caller"]=="daniel" and .attrs["mcp.protocol_version"]=="2025-06-18"'
expect_jq "initialize: span is not an error" "$INIT" '.status != "ERROR"'
expect_jq "resource service.version equals serverInfo/healthz version" "$INIT" ".resource[\"service.version\"] == \"$HV\""
expect_jq "resource service.name" "$INIT" '.resource["service.name"] == "couple-relay"'

POST=$(root1 '.attrs["mcp.tool"]=="post_message" and .attrs["mcp.method"]=="tools/call" and (.attrs["relay.note_id"] != null)')
expect_jq "post_message: found, caller is the configured name" "$POST" '.attrs["relay.caller"]=="wife"'
expect_jq "post_message: trace/parent from traceparent" "$POST" ".trace == \"$TID2\" and .parent == \"$PID2\""
expect_jq "post_message: note id and store size" "$POST" '.attrs["relay.note_id"]==1 and .attrs["relay.store.records"]==1'
expect_jq "post_message: status 200" "$POST" '.attrs["http.response.status_code"]==200'
PS=$(printf '%s' "$POST" | jq -r .span)
CH=$(printf '%s' "$D" | jq -c "[.spans[] | select(.parent==\"$PS\") | .name] | sort")
expect_eq "post_message: scan and append child spans" "$CH" '["relay.store.append","relay.store.scan"]'
expect_jq "post_message: children share the trace" "$D" "[.spans[] | select(.parent==\"$PS\") | .trace] | all(. == \"$TID2\")"

READ=$(root1 '.attrs["mcp.tool"]=="read_messages" and .attrs["relay.box"]=="inbox"')
expect_jq "read_messages: caller, box, count, records" "$READ" '.attrs["relay.caller"]=="daniel" and .attrs["relay.result_count"]==1 and .attrs["relay.store.records"]==1'
RS=$(printf '%s' "$READ" | jq -r .span)
expect_eq "read_messages: scan child span" "$(printf '%s' "$D" | jq -c "[.spans[] | select(.parent==\"$RS\") | .name]")" '["relay.store.scan"]'
expect_jq "read_messages: box sent seen" "$(root1 '.attrs["relay.box"]=="sent"')" '.attrs["relay.result_count"]==0'

HZ=$(root1 '.attrs["http.route"]=="/healthz" and .trace=="'"$TID3"'"')
expect_jq "healthz: method, route, status" "$HZ" '.attrs["http.request.method"]=="GET" and .attrs["http.response.status_code"]==200'
expect_jq "healthz: traceparent honoured" "$HZ" ".parent == \"$PID3\""
expect_jq "healthz: no mcp.* attributes, no caller" "$HZ" '[.attrs | keys[] | select(startswith("mcp.") or . == "relay.caller")] | length == 0'
expect_jq "healthz: not an error" "$HZ" '.status != "ERROR"'
HS=$(printf '%s' "$HZ" | jq -r .span)
expect_eq "healthz: no child spans" "$(printf '%s' "$D" | jq "[.spans[] | select(.parent==\"$HS\")] | length")" 0

NF=$(root1 '.attrs["http.response.status_code"]==404')
expect_jq "404: minimal span, route template only" "$NF" '.attrs["http.route"]=="/mcp/{token}" and .attrs["http.request.method"]=="POST"'
expect_jq "404: no caller, no mcp.*" "$NF" '[.attrs | keys[] | select(startswith("mcp.") or startswith("relay."))] | length == 0'
expect_jq "404: not an error span" "$NF" '.status != "ERROR"'

ERRT=$(root1 '.attrs["mcp.tool"]=="post_message" and .attrs["relay.note_id"]==null and .attrs["http.response.status_code"]==200')
expect_jq "client validation error is not an error span" "$ERRT" '.status != "ERROR"'
expect_jq "unknown tool recorded as _unknown" "$(root1 '.attrs["mcp.tool"]=="_unknown"')" '.attrs["mcp.method"]=="tools/call"'
expect_jq "free-text method collapsed to _other" "$(root1 '.attrs["mcp.method"]=="_other"')" '.attrs["relay.caller"]=="daniel"'
expect_jq "403 recorded with its status" "$(root1 '.attrs["http.response.status_code"]==403')" '.status != "ERROR"'
expect_jq "malformed traceparent starts a new trace" "$(root1 '.attrs["mcp.method"]=="ping"')" '(.trace | test("^[0-9a-f]{32}$")) and .parent == ""'
expect_eq "ping requests without a usable traceparent get distinct traces" \
    "$(printf '%s' "$D" | jq '[.spans[] | select(.attrs["mcp.method"]=="ping") | .trace] | (length == (unique | length))')" true
expect_eq "only allow-listed attribute keys on any span" \
    "$(printf '%s' "$D" | jq -c --argjson ok "$ALLOWED" '[.spans[].attrs | keys[] | select(. as $k | $ok | index($k) | not)] | unique')" '[]'
expect_eq "no Sentry event for ordinary traffic (404, 403, validation)" "$(printf '%s' "$D" | jq '.sentry | length')" 0

echo "[storage fault -> Sentry]"
rm -f "$WORK/relay.dat"
mkdir "$WORK/relay.dat"
R=$(call "$TA" post_message "{\"message\":\"$S_MSG-while-broken\",\"about\":\"$S_ABOUT\"}" -H "traceparent: $TP3")
N=$((N + 1))
expect_jq "post on broken storage is still a clean tool error" "$R" '.result.isError == true'
HC=$(code "$(URL)/healthz")
N=$((N + 1))
expect_eq "healthz on broken storage -> 503" "$HC" 503
wait_sentry "$CAP_A" 2 || bad "sentry events arrived" ""
wait_roots "$CAP_A" "$N"
D=$(dump "$CAP_A")
EV=$(printf '%s' "$D" | jq -c '[.sentry[] | select(.tags["mcp.tool"]=="post_message")][0]')
expect_jq "sentry event for the failed append" "$EV" '.tags["relay.error.code"] | startswith("storage.")'
expect_jq "sentry event carries the request trace id" "$EV" ".tags.trace_id == \"$TID3\" and .contexts.trace.trace_id == \"$TID3\""
expect_jq "sentry event has release and environment" "$EV" ".release == \"$HV\" and .environment == \"ci\""
expect_jq "sentry event has no request/user/server_name" "$EV" '(has("request") or has("user") or has("server_name")) | not'
expect_jq "sentry event message is the fixed diagnostic" "$EV" '.message.formatted | test("relay.dat I/O failed")'
FAILROOT=$(printf '%s' "$D" | jq -c "[.spans[] | select(.trace==\"$TID3\" and .attrs[\"mcp.tool\"]==\"post_message\")][0]")
expect_jq "failed post: server span has error status and 200" "$FAILROOT" '.status=="ERROR" and .attrs["http.response.status_code"]==200'
HEV=$(printf '%s' "$D" | jq -c '[.sentry[] | select(.tags["relay.error.code"]=="storage.healthcheck_failed")][0]')
expect_jq "healthz 503 on broken storage reports once, with the route" "$HEV" '.tags["http.route"]=="/healthz"'
HROOT=$(printf '%s' "$D" | jq -c '[.spans[] | select(.attrs["http.response.status_code"]==503)][0]')
expect_jq "healthz 503 span is an error span" "$HROOT" '.status=="ERROR" and .attrs["http.route"]=="/healthz"'
rmdir "$WORK/relay.dat"
expect_eq "healthz recovers" "$(code "$(URL)/healthz")" 200
N=$((N + 1))

echo "[config fault -> Sentry, healthz config 503 stays quiet]"
start_relay cfg "daniel short
wife $TB" "OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:$CAP_PORT" OBS_OTLP_PROTOCOL=http/json \
    "SENTRY_DSN=http://testkey@127.0.0.1:$CAP_PORT/1"
BEFORE=$(dump "$CAP_A" | jq '.sentry | length')
expect_eq "healthz with bad config -> 503" "$(code "$(URL)/healthz")" 503
sleep 1
expect_eq "healthz config 503 sends no Sentry event" "$(dump "$CAP_A" | jq '.sentry | length')" "$BEFORE"
expect_eq "token request with bad config -> 404" "$(code -X POST "$(URL)/mcp/$TB" --data-binary '{}')" 404
wait_sentry "$CAP_A" $((BEFORE + 1)) || bad "config event arrived" ""
expect_jq "bad config reported as config.invalid" "$(dump "$CAP_A")" '[.sentry[].tags["relay.error.code"]] | index("config.invalid") != null'

echo "[trace tree]"
D=$(dump "$CAP_A")
expect_eq "every store span hangs off a root span of the same trace" \
    "$(printf '%s' "$D" | jq '(.spans | map({(.span): .trace}) | add) as $m | [.spans[] | select(.name | startswith("relay.store.")) | ($m[.parent] == .trace)] | (length > 0) and all')" true

echo "[privacy sweep: JSON OTLP + Sentry]"
sweep() { # DIR LABEL
    local dir=$1 label=$2 s found=0
    for s in "$S_MSG" "$S_MOOD" "$S_WANTS" "$S_ABOUT" "$S_URG" "$TA" "$TB" "$TUNK" "SENTINEL" "TOKdaniel" "TOKwife" "TOKunknown"; do
        if grep -rFal -- "$s" "$dir" >/dev/null 2>&1; then
            bad "$label leaks '$s'" "$(grep -rFal -- "$s" "$dir" | head -3)"
            found=1
        fi
    done
    if grep -rEal -- '/mcp/[A-Za-z0-9_.~-]' "$dir" >/dev/null 2>&1; then
        bad "$label contains a /mcp/<token> path" "$(grep -rEao -- '/mcp/[A-Za-z0-9_.~-]+' "$dir" | head -3)"
        found=1
    fi
    [ "$found" = 0 ] && ok "$label: no sentinel, token or /mcp/<token> in $(ls "$dir" | grep -vc meta) captured payloads"
}
expect_jq "capture is non-trivial (spans and Sentry events present)" "$(dump "$CAP_A")" '(.spans | length) > 15 and (.sentry | length) >= 3'
sweep "$CAP_A" "json mode"

echo "[privacy sweep: protobuf OTLP (the default encoding)]"
start_capture pb
CAP_PB=$CAP_DIR
start_relay pb "$CONF" "OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:$CAP_PORT" "SENTRY_DSN=http://testkey@127.0.0.1:$CAP_PORT/1"
call "$TB" post_message "{\"message\":\"$S_MSG\",\"mood\":\"$S_MOOD\",\"wants\":\"$S_WANTS\",\"about\":\"$S_ABOUT\",\"urgency\":\"$S_URG\"}" -H "traceparent: $TP2" >/dev/null
call "$TA" read_messages '{}' >/dev/null
code -X POST "$(URL)/mcp/$TUNK" --data-binary '{}' >/dev/null
rm -f "$WORK/relay.dat"
mkdir "$WORK/relay.dat"
call "$TA" post_message "{\"message\":\"$S_MSG\"}" >/dev/null
for _ in $(seq 100); do
    [ "$(ls "$CAP_PB" | grep -c '\.sentry$')" -ge 1 ] && break
    sleep 0.1
done
sleep 0.5
expect_eq "protobuf spans arrived" "$([ "$(ls "$CAP_PB" | grep -c '\.otlp$')" -ge 8 ] && echo yes)" yes
expect_eq "protobuf run produced a Sentry event" "$([ "$(ls "$CAP_PB" | grep -c '\.sentry$')" -ge 1 ] && echo yes)" yes
sweep "$CAP_PB" "protobuf mode"
expect_eq "protobuf payload carries the traceparent trace id (raw bytes)" \
    "$(python3 -c "import sys,glob;b=b''.join(open(f,'rb').read() for f in glob.glob('$CAP_PB/*.otlp'));print('yes' if bytes.fromhex('$TID2') in b else 'no')")" yes

echo "[no collector: connection refused]"
DEAD=$(free_port)
start_relay base "$CONF"
BASEPORT=$PORT
start_relay dead "$CONF" "OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:$DEAD" "SENTRY_DSN=http://k@127.0.0.1:$DEAD/1"
DEADPORT=$PORT
median() { sort -n | awk '{a[NR]=$1} END{print a[int((NR+1)/2)]}'; }
maxof() { sort -n | tail -1; }
PING='{"jsonrpc":"2.0","id":1,"method":"ping"}'
python3 -I "$PROBE" "$BASEPORT" POST "/mcp/$TA" --body "$PING" --repeat 3 >/dev/null # warm up
B=$(python3 -I "$PROBE" "$BASEPORT" POST "/mcp/$TA" --body "$PING" --repeat 15 | awk '{print $2}')
X=$(python3 -I "$PROBE" "$DEADPORT" POST "/mcp/$TA" --body "$PING" --repeat 15 | tee "$TMP/dead.out" | awk '{print $2}')
BM=$(printf '%s\n' "$B" | median)
XM=$(printf '%s\n' "$X" | median)
XX=$(printf '%s\n' "$X" | maxof)
echo "        baseline median ${BM} ms; dead collector median ${XM} ms, max ${XX} ms"
expect_eq "every request answered 200 with a dead collector" "$(awk '$1!=200' "$TMP/dead.out" | wc -l)" 0
expect_eq "dead collector adds < 300 ms (median)" "$(awk -v a="$XM" -v b="$BM" 'BEGIN{print (a-b<300)?"yes":"no"}')" yes
expect_eq "dead collector adds < 300 ms (worst case)" "$(awk -v a="$XX" -v b="$BM" 'BEGIN{print (a-b<300)?"yes":"no"}')" yes
PORT=$DEADPORT
R=$(call "$TB" post_message '{"message":"hello from the dead-collector run"}')
expect_jq "post works with a dead collector" "$R" '.result.isError == false and .result.structuredContent.id == 1'
R=$(call "$TA" read_messages '{}')
expect_jq "read works with a dead collector" "$R" '.result.structuredContent.messages[0].message == "hello from the dead-collector run"'
R=$(rpc "$TA" '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}')
expect_eq "initialize version unchanged with a dead collector" "$(printf '%s' "$R" | jq -r .result.serverInfo.version)" "$HV"
expect_eq "healthz works with a dead collector" "$(code "$(URL)/healthz")" 200

echo "[no collector: black hole (accepts, never answers)]"
start_capture hole blackhole
start_relay hole "$CONF" "OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:$CAP_PORT" "SENTRY_DSN=http://k@127.0.0.1:$CAP_PORT/1"
H=$(python3 -I "$PROBE" "$PORT" POST "/mcp/$TA" --body "$PING" --repeat 3 | tee "$TMP/hole.out" | awk '{print $2}')
HX=$(printf '%s\n' "$H" | maxof)
echo "        black hole: max ${HX} ms"
expect_eq "black-holed collector still yields 200s" "$(awk '$1!=200' "$TMP/hole.out" | wc -l)" 0
expect_eq "black-holed collector bounded (< 1000 ms per request)" "$(awk -v a="$HX" 'BEGIN{print (a<1000)?"yes":"no"}')" yes

echo
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
