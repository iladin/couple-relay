#!/usr/bin/env bash
# End-to-end tests for couple-relay.
#
# Starts the compiled server behind socat in a scratch directory and
# drives it over real HTTP with curl, checking responses with jq.
#
# Usage: tests/run-tests.sh [path/to/relay]      (default ./relay)
# Needs: socat, flock, curl, jq
# Env:   EXPECT_VERSION  version string the binary must report (make test sets
#        it from scripts/version.sh; otherwise it is asked of make).
# Works for the stub build and for make OBS=1 builds (libobs found through the
# binary's rpath).
set -u

RELAY_BIN="$(cd "$(dirname "${1:-./relay}")" && pwd)/$(basename "${1:-./relay}")"
ROOT="$(cd "$(dirname "$0")" && pwd)"
WORK="$ROOT/.work/$$"
TA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"     # daniel
TB="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"     # wife
PASS=0; FAIL=0; SOCAT_PID=""

for tool in socat flock curl jq; do
    command -v "$tool" >/dev/null || { echo "missing dependency: $tool"; exit 2; }
done
[ -x "$RELAY_BIN" ] || { echo "relay binary not found: $RELAY_BIN (run make first)"; exit 2; }

# ------------------------------------------------------------------ helpers
cleanup() {
    [ -n "$SOCAT_PID" ] && kill "$SOCAT_PID" 2>/dev/null
    wait 2>/dev/null
    rm -rf "$WORK"
}
trap cleanup EXIT

start_server() {   # $1 = relay.conf contents
    [ -n "$SOCAT_PID" ] && { kill "$SOCAT_PID" 2>/dev/null; wait "$SOCAT_PID" 2>/dev/null; }
    rm -rf "$WORK"; mkdir -p "$WORK"
    cp "$RELAY_BIN" "$WORK/relay"
    printf '%s\n' "$1" > "$WORK/relay.conf"
    PORT=$(( 20000 + RANDOM % 20000 ))
    URL="http://127.0.0.1:$PORT"
    ( cd "$WORK" && exec socat -T 10 TCP-LISTEN:"$PORT",bind=127.0.0.1,reuseaddr,fork \
          EXEC:"flock relay.lock ./relay" 2>/dev/null ) &
    SOCAT_PID=$!
    for _ in $(seq 50); do
        curl -s -o /dev/null "$URL/" 2>/dev/null && return 0
        sleep 0.1
    done
    echo "server did not start"; exit 2
}

rpc() {            # $1 token, $2 json body -> stdout response body
    curl -sS -X POST "$URL/mcp/$1" -H 'Content-Type: application/json' \
         -H 'Accept: application/json, text/event-stream' --data-binary "$2"
}
status() {         # $1 method, $2 path, [$3 body] -> http status code
    curl -sS -o /dev/null -w '%{http_code}' -X "$1" "$URL$2" ${3:+--data-binary "$3"}
}
call() {           # $1 token, $2 tool, $3 arguments json
    rpc "$1" "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"$2\",\"arguments\":$3}}"
}

ok()   { PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n        %s\n' "$1" "${2:0:400}"; }
# expect_jq NAME JSON FILTER -- passes when the jq filter evaluates to true
expect_jq() {
    if printf '%s' "$2" | jq -e "$3" >/dev/null 2>&1; then ok "$1"; else bad "$1" "$2"; fi
}
expect_eq() {      # NAME ACTUAL EXPECTED
    if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected '$3', got '$2'"; fi
}

CONF="daniel $TA
wife $TB"

# ================================================================== tests
echo "couple-relay tests ($RELAY_BIN)"
start_server "$CONF"

echo "[http]"
expect_eq "unknown token -> 404"            "$(status POST /mcp/nope '{}')" 404
expect_eq "no token -> 404"                 "$(status POST /mcp/ '{}')" 404
expect_eq "root path -> 404"                "$(status GET /)" 404
expect_eq "GET on endpoint -> 405"          "$(status GET /mcp/$TA)" 405
expect_eq "DELETE on endpoint -> 405"       "$(status DELETE /mcp/$TA)" 405
expect_eq "query string is ignored"         "$(status POST "/mcp/$TA?x=1" '{"jsonrpc":"2.0","id":1,"method":"ping"}')" 200
BIG=$(head -c 20000 /dev/zero | tr '\0' 'x')
expect_eq "body over 16 KiB -> 413"         "$(status POST /mcp/$TA "{\"a\":\"$BIG\"}")" 413
H=$(curl -sS -D - -o /dev/null -X POST "$URL/mcp/$TA" --data-binary '{"jsonrpc":"2.0","id":1,"method":"ping"}')
expect_jq "content-type is application/json" "\"$(printf '%s' "$H" | tr -d '\r' | grep -i '^content-type:' | cut -d' ' -f2)\"" '. == "application/json"'

echo "[lifecycle]"
R=$(rpc "$TA" '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}')
expect_jq "initialize echoes supported version" "$R" '.result.protocolVersion == "2025-06-18"'
expect_jq "initialize advertises tools"         "$R" '.result.capabilities.tools != null'
expect_jq "initialize names server"             "$R" '.result.serverInfo.name == "couple-relay"'
expect_jq "instructions name caller and peer"   "$R" '.result.instructions | test("acting for daniel") and test("partner is wife")'
R=$(rpc "$TB" '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}')
expect_jq "older version 2024-11-05 accepted"   "$R" '.result.protocolVersion == "2024-11-05"'
expect_jq "identity follows token"              "$R" '.result.instructions | test("acting for wife")'
R=$(rpc "$TA" '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}')
expect_jq "unknown version -> server default"   "$R" '.result.protocolVersion == "2025-06-18"'
expect_eq "notification -> 202" \
    "$(status POST /mcp/$TA '{"jsonrpc":"2.0","method":"notifications/initialized"}')" 202
expect_jq "ping -> empty result"  "$(rpc "$TA" '{"jsonrpc":"2.0","id":7,"method":"ping"}')" '.result == {} and .id == 7'
expect_jq "string id echoed"      "$(rpc "$TA" '{"jsonrpc":"2.0","id":"abc-1","method":"ping"}')" '.id == "abc-1"'
expect_jq "id after method/params" "$(rpc "$TA" '{"jsonrpc":"2.0","method":"ping","params":{},"id":42}')" '.id == 42'
expect_jq "unknown method -> -32601" "$(rpc "$TA" '{"jsonrpc":"2.0","id":1,"method":"nope"}')" '.error.code == -32601'
expect_jq "missing method -> -32600" "$(rpc "$TA" '{"jsonrpc":"2.0","id":1}')" '.error.code == -32600'

echo "[tools/list]"
R=$(rpc "$TA" '{"jsonrpc":"2.0","id":2,"method":"tools/list"}')
expect_jq "lists exactly two tools"        "$R" '[.result.tools[].name] == ["post_message","read_messages"]'
expect_jq "post_message requires message"  "$R" '.result.tools[0].inputSchema.required == ["message"]'
expect_jq "read_messages is read-only"     "$R" '.result.tools[1].annotations.readOnlyHint == true'
expect_jq "descriptions name the peer"     "$R" '.result.tools[0].description | test("\\(wife\\)")'

echo "[post_message]"
R=$(call "$TB" post_message '{"mood":"angry","wants":"talk","urgency":"tonight","about":"dishes","message":"She said \"the sink is full AGAIN\"\nTalk after bedtime."}')
expect_jq "post succeeds"                  "$R" '.result.isError == false and .result.structuredContent.ok == true'
expect_jq "first id is 1"                  "$R" '.result.structuredContent.id == 1'
expect_jq "from/to derived from token"     "$R" '.result.structuredContent.from == "wife" and .result.structuredContent.to == "daniel"'
expect_jq "timestamp is ISO-8601"          "$R" '.result.structuredContent.at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}$")'
expect_jq "text content mirrors structured" "$R" '(.result.content[0].text | fromjson) == .result.structuredContent'
R=$(call "$TA" post_message '{"message":"Unicode ok: café ☕ 🦕"}')
expect_jq "second id is 2"                 "$R" '.result.structuredContent.id == 2'
R=$(call "$TA" post_message '{"mood":"fine"}')
expect_jq "missing message -> tool error"  "$R" '.result.isError == true and (.result.content[0].text | test("required"))'
R=$(call "$TA" post_message '{"message":""}')
expect_jq "empty message -> tool error"    "$R" '.result.isError == true'
R=$(call "$TA" post_message '{"message":123}')
expect_jq "non-string message -> error"    "$R" '.result.isError == true'
R=$(call "$TA" post_message '{"message":"hi","about":"'"$(head -c 500 /dev/zero | tr '\0' 'z')"'"}')
expect_jq "too-long optional field -> error" "$R" '.result.isError == true and (.result.content[0].text | test("about is too long"))'
R=$(call "$TA" post_message '{"message":"hi","mood":7}')
expect_jq "non-string mood -> error"       "$R" '.result.isError == true and (.result.content[0].text | test("mood"))'
LONG=$(head -c 4500 /dev/zero | tr '\0' 'y')
R=$(call "$TA" post_message "{\"message\":\"$LONG\"}")
expect_jq "too-long response is valid JSON" "$R" '.result != null' 
expect_jq "too-long message -> error"      "$R" '.result.isError == true and (.result.content[0].text | test("too long"))'
R=$(call "$TA" post_message '{"message":"hello","wants":"\"to\": trick"}')
expect_jq "key-like text inside a value"   "$R" '.result.isError == false'
R=$(call "$TA" nope '{}')
expect_jq "unknown tool -> -32602"         "$R" '.error.code == -32602'

echo "[read_messages]"
R=$(call "$TA" read_messages '{}')
expect_jq "inbox shows partner notes only" "$R" '[.result.structuredContent.messages[].from] == ["wife"]'
expect_jq "escaped quotes and newline survive" "$R" '.result.structuredContent.messages[0].message == "She said \"the sink is full AGAIN\"\nTalk after bedtime."'
expect_jq "all optional fields returned"   "$R" '.result.structuredContent.messages[0] | .mood=="angry" and .wants=="talk" and .urgency=="tonight" and .about=="dishes"'
expect_jq "text content mirrors structured" "$R" '(.result.content[0].text | fromjson) == .result.structuredContent'
R=$(call "$TB" read_messages '{}')
expect_jq "unicode survives round trip"    "$R" '.result.structuredContent.messages[0].message == "Unicode ok: café ☕ 🦕"'
expect_jq "key-like value stored intact"   "$R" '.result.structuredContent.messages[1].wants == "\"to\": trick"'
R=$(call "$TA" read_messages '{"box":"sent"}')
expect_jq "sent box"                       "$R" '[.result.structuredContent.messages[].id] == [2,3]'
R=$(call "$TA" read_messages '{"box":"all"}')
expect_jq "all box"                        "$R" '[.result.structuredContent.messages[].id] == [1,2,3]'
R=$(call "$TB" read_messages '{"since_id":2}')
expect_jq "since_id filters older"         "$R" '[.result.structuredContent.messages[].id] == [3] and .result.structuredContent.latest_id == 3'
R=$(call "$TB" read_messages '{"since_id":"2"}')
expect_jq "since_id as string accepted"    "$R" '[.result.structuredContent.messages[].id] == [3]'
R=$(call "$TB" read_messages '{"since_id":99}')
expect_jq "nothing new -> empty list"      "$R" '.result.structuredContent.messages == [] and .result.isError == false'
R=$(call "$TB" read_messages '{"box":"bogus"}')
expect_jq "unknown box -> inbox"           "$R" '.result.structuredContent.box == "inbox"'

for i in $(seq 1 25); do call "$TA" post_message "{\"message\":\"bulk $i\"}" >/dev/null; done
R=$(call "$TB" read_messages '{}')
expect_jq "default limit is 10, newest"    "$R" '(.result.structuredContent.messages | length) == 10 and .result.structuredContent.messages[-1].message == "bulk 25"'
expect_jq "older_not_shown counts the rest" "$R" '.result.structuredContent.older_not_shown == 17'
R=$(call "$TB" read_messages '{"limit":3}')
expect_jq "limit respected"                "$R" '[.result.structuredContent.messages[].message] == ["bulk 23","bulk 24","bulk 25"]'
R=$(call "$TB" read_messages '{"limit":500}')
expect_jq "limit capped at 20"             "$R" '(.result.structuredContent.messages | length) == 20'

echo "[concurrency]"
PIDS=()
for i in $(seq 1 10); do call "$TA" post_message "{\"message\":\"par $i\"}" >/dev/null & PIDS+=($!); done
wait "${PIDS[@]}"
R=$(call "$TA" read_messages '{"box":"sent","limit":20}')
expect_jq "parallel posts get unique ids"  "$R" '[.result.structuredContent.messages[].id] | (length == (unique | length))'
expect_jq "ids stay sequential"            "$R" '.result.structuredContent.latest_id == 38'

echo "[config]"
start_server "# comment line
daniel short
wife $TB"
expect_eq "token under 24 chars rejected"  "$(status POST /mcp/short '{"jsonrpc":"2.0","id":1,"method":"ping"}')" 404
expect_eq "needs two valid entries"        "$(status POST /mcp/$TB '{"jsonrpc":"2.0","id":1,"method":"ping"}')" 404
start_server "
# leading blank line and comment
daniel $TA
wife $TB"
expect_eq "comments and blank lines skipped" "$(status POST /mcp/$TA '{"jsonrpc":"2.0","id":1,"method":"ping"}')" 200

echo "[host/origin validation]"
PING='{"jsonrpc":"2.0","id":1,"method":"ping"}'
hstatus() {        # $1 path, remaining args are extra curl args -> http status
    local path="$1"; shift
    curl -sS -o /dev/null -w '%{http_code}' -X POST "$URL$path" --data-binary "$PING" "$@"
}
start_server "$CONF"
expect_eq "no Origin header accepted"            "$(hstatus /mcp/$TA)" 200
expect_eq "any Host accepted when no allow-host" "$(hstatus /mcp/$TA -H 'Host: whatever.example')" 200
expect_eq "any Origin rejected when no allow-origin" "$(hstatus /mcp/$TA -H 'Origin: http://evil.example.com')" 403
expect_eq "Origin null rejected"                 "$(hstatus /mcp/$TA -H 'Origin: null')" 403
R=$(curl -sS -X POST "$URL/mcp/$TA" -H 'Origin: http://evil.example.com' --data-binary "$PING")
expect_jq "403 body is JSON error"               "$R" '.error == "403 Forbidden"'
expect_eq "unknown token still 404 before 403"   "$(hstatus /mcp/nope -H 'Origin: http://evil.example.com')" 404

start_server "daniel $TA
wife $TB
allow-origin https://relay.example.com
allow-origin http://localhost:3000
allow-host relay.example.com
allow-host localhost
allow-host 127.0.0.1"
expect_eq "allowed Origin accepted"              "$(hstatus /mcp/$TA -H 'Origin: https://relay.example.com' -H 'Host: relay.example.com')" 200
expect_eq "Origin match ignores case"            "$(hstatus /mcp/$TA -H 'Origin: HTTPS://Relay.Example.COM' -H 'Host: relay.example.com')" 200
expect_eq "second allow-origin entry works"      "$(hstatus /mcp/$TA -H 'Origin: http://localhost:3000' -H 'Host: localhost')" 200
expect_eq "other Origin rejected"                "$(hstatus /mcp/$TA -H 'Origin: https://evil.example.com' -H 'Host: relay.example.com')" 403
expect_eq "Origin prefix is not a match"         "$(hstatus /mcp/$TA -H 'Origin: https://relay.example.com.evil.net' -H 'Host: relay.example.com')" 403
expect_eq "allowed Host with port accepted"      "$(hstatus /mcp/$TA -H 'Host: relay.example.com:443')" 200
expect_eq "Host match ignores case"              "$(hstatus /mcp/$TA -H 'Host: RELAY.example.com')" 200
expect_eq "localhost Host with port accepted"    "$(hstatus /mcp/$TA -H 'Host: localhost:8787')" 200
expect_eq "foreign Host rejected"                "$(hstatus /mcp/$TA -H 'Host: evil.example.com')" 403
expect_eq "Host suffix is not a match"           "$(hstatus /mcp/$TA -H 'Host: relay.example.com.evil.net')" 403
expect_eq "missing Host rejected"                "$(hstatus /mcp/$TA -H 'Host:')" 403
expect_eq "both users still work with directives" "$(hstatus /mcp/$TB -H 'Host: localhost')" 200
start_server "daniel $TA
wife $TB
allow-host localhost
allow-host 127.0.0.1
allow-host [::1]"
expect_eq "Origin on allow-host accepted, any port" "$(hstatus /mcp/$TA -H 'Origin: http://localhost:51234' -H 'Host: localhost:51234')" 200
expect_eq "Origin on allow-host accepted, https"    "$(hstatus /mcp/$TA -H 'Origin: https://127.0.0.1' -H 'Host: 127.0.0.1')" 200
expect_eq "IPv6 Origin and Host accepted"           "$(hstatus /mcp/$TA -H 'Origin: http://[::1]:8787' -H 'Host: [::1]:8787')" 200
expect_eq "Origin host not on list rejected"        "$(hstatus /mcp/$TA -H 'Origin: http://evil.example.com:51234' -H 'Host: localhost')" 403
expect_eq "Origin with allowed host as userinfo rejected" "$(hstatus /mcp/$TA -H 'Origin: http://localhost@evil.example.com' -H 'Host: localhost')" 403
start_server "daniel $TA
wife $TB
allow-origin https://a-very-long-origin-name-that-exceeds-twenty-four-characters.example.com"
expect_eq "long allow-origin line is not a user"  "$(hstatus /mcp/a-very-long-origin-name-that-exceeds-twenty-four-characters.example.com)" 404
expect_eq "users unaffected by long directive"   "$(hstatus /mcp/$TA)" 200

echo "[healthz and version]"
HZ_VERSION="${EXPECT_VERSION:-$(make -s -C "$ROOT/.." print-version 2>/dev/null)}"
start_server "$CONF"
hz() { curl -sS -o /dev/null -w '%{http_code}' "$@" "$URL/healthz"; }
R=$(curl -sS -D "$WORK/hz.hdr" "$URL/healthz")
expect_jq "healthz ok shape"                    "$R" '. == {"status":"ok","version":.version}'
expect_jq "healthz version is a non-empty string" "$R" '(.version | type) == "string" and (.version | length) > 0'
[ -n "$HZ_VERSION" ] && expect_eq "healthz version matches the build" "$(printf '%s' "$R" | jq -r .version)" "$HZ_VERSION"
expect_eq "healthz is application/json"         "$(tr -d '\r' < "$WORK/hz.hdr" | grep -i '^content-type:' | cut -d' ' -f2)" "application/json"
expect_eq "healthz needs no token (200)"        "$(hz)" 200
expect_eq "healthz ignores query string"        "$(curl -sS -o /dev/null -w '%{http_code}' "$URL/healthz?probe=1")" 200
expect_eq "healthz with trailing slash is 404"  "$(curl -sS -o /dev/null -w '%{http_code}' "$URL/healthz/")" 404
expect_eq "POST /healthz -> 405"                "$(status POST /healthz '{}')" 405
expect_eq "DELETE /healthz -> 405"              "$(status DELETE /healthz)" 405
expect_eq "405 on healthz says Allow: GET"      "$(curl -sS -D - -o /dev/null -X POST "$URL/healthz" | tr -d '\r' | grep -i '^allow:' | cut -d' ' -f2)" GET
R=$(rpc "$TA" '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}')
HV=$(curl -sS "$URL/healthz" | jq -r .version)
expect_eq "serverInfo.version equals healthz version" "$(printf '%s' "$R" | jq -r .result.serverInfo.version)" "$HV"
[ -n "$HZ_VERSION" ] && expect_eq "serverInfo.version matches the build" "$(printf '%s' "$R" | jq -r .result.serverInfo.version)" "$HZ_VERSION"
call "$TA" post_message '{"message":"before health"}' >/dev/null
SZ=$(stat -c %s "$WORK/relay.dat")
for _ in 1 2 3; do hz >/dev/null; done
expect_eq "healthz appends nothing to relay.dat" "$(stat -c %s "$WORK/relay.dat")" "$SZ"
R=$(call "$TB" read_messages '{}')
expect_jq "healthz leaves the store readable"   "$R" '[.result.structuredContent.messages[].message] == ["before health"]'
rm -f "$WORK/relay.dat"
expect_eq "healthz with no relay.dat yet -> 200" "$(hz)" 200
expect_eq "healthz creates an empty store only"  "$(stat -c %s "$WORK/relay.dat")" 0
rm -f "$WORK/relay.dat"; mkdir "$WORK/relay.dat"
expect_eq "unusable storage -> 503"             "$(hz)" 503
expect_jq "503 storage body"                    "$(curl -sS "$URL/healthz")" '. == {"status":"unhealthy","reason":"storage"}'
R=$(call "$TA" post_message '{"message":"x"}')
expect_jq "post on broken storage is a tool error" "$R" '.result.isError == true and (.result.content[0].text | test("storage error"))'
rmdir "$WORK/relay.dat"
expect_eq "healthz recovers when storage returns" "$(hz)" 200
# exit status must be 0 even though libobs calls (or stubs) ran (gcobol copies
# a CALL's return value into RETURN-CODE)
( cd "$WORK" && printf 'GET /healthz HTTP/1.1\r\n\r\n' | ./relay >/dev/null ); expect_eq "exit status 0 after healthz" "$?" 0
( cd "$WORK" && printf 'POST /mcp/%s HTTP/1.1\r\nContent-Length: 40\r\n\r\n{"jsonrpc":"2.0","id":1,"method":"ping"}\n' "$TA" | ./relay >/dev/null ); expect_eq "exit status 0 after an MCP call" "$?" 0
expect_eq "valid traceparent header is harmless" "$(curl -sS -o /dev/null -w '%{http_code}' -H 'traceparent: 00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01' -X POST "$URL/mcp/$TA" --data-binary "$PING")" 200
expect_eq "garbage traceparent header is harmless" "$(curl -sS -o /dev/null -w '%{http_code}' -H 'traceparent: zz-not-a-trace' -X POST "$URL/mcp/$TA" --data-binary "$PING")" 200
expect_eq "empty traceparent header is harmless" "$(curl -sS -o /dev/null -w '%{http_code}' -H 'traceparent:' -X POST "$URL/mcp/$TA" --data-binary "$PING")" 200
start_server "daniel short
wife $TB"
expect_eq "unhealthy config -> 503"             "$(hz)" 503
expect_jq "503 config body"                     "$(curl -sS "$URL/healthz")" '. == {"status":"unhealthy","reason":"config"}'
rm -f "$WORK/relay.conf"
expect_eq "missing relay.conf -> 503"           "$(hz)" 503
start_server "daniel $TA
wife $TB
allow-host relay.example.com
allow-host localhost
allow-origin https://relay.example.com"
expect_eq "healthz with the public Host -> 200"   "$(hz -H 'Host: relay.example.com')" 200
expect_eq "healthz with Host:port -> 200"         "$(hz -H 'Host: localhost:8787')" 200
expect_eq "healthz foreign Host -> 403"           "$(hz -H 'Host: evil.example.com')" 403
expect_eq "healthz foreign Origin -> 403"         "$(hz -H 'Host: relay.example.com' -H 'Origin: https://evil.example.com')" 403
expect_eq "healthz allowed Origin -> 200"         "$(hz -H 'Host: relay.example.com' -H 'Origin: https://relay.example.com')" 200
expect_eq "POST /healthz foreign Host -> 403"     "$(curl -sS -o /dev/null -w '%{http_code}' -X POST -H 'Host: evil.example.com' "$URL/healthz")" 403
start_server "$CONF"
expect_eq "healthz with no allow-lists, any Host" "$(hz -H 'Host: whatever.example')" 200
expect_eq "healthz with an Origin and no allow-origin -> 403" "$(hz -H 'Origin: http://evil.example.com')" 403

echo
echo "passed: $PASS  failed: $FAIL"
[ "$FAIL" -eq 0 ]
