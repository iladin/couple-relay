#!/usr/bin/env bash
# Build the AFL++ instrumented relay and the fork-server wrapper.
# usage: fuzz/build.sh AFL_DIR OUT_DIR [COBOL]
#   AFL_DIR  AFL++ source/build dir containing afl-gcc-pass.so, afl-compiler-rt.o,
#            afl-gcc-fast (see docs/FUZZING.md for how to build it against GCC 15)
#   COBOL    compiler (default gcobol; must be the same GCC major as the plugin)
# Output: OUT_DIR/relay-afl  OUT_DIR/afl-wrapper  OUT_DIR/seed-relay.dat
set -eu
AFL="$(cd "$1" && pwd)"
OUT="$2"
COBOL="${3:-gcobol}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/.."
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
# Exceptions are on so subscript/ref-mod/size violations abort (SIGABRT) and
# become crashes AFL++ can see. See docs/FUZZING.md.
TREE="$OUT/tree"
rm -rf "$TREE"
mkdir -p "$TREE"
cp -r "$ROOT/Makefile" "$ROOT/src" "$ROOT/scripts" "$TREE/"
make -s -C "$TREE" relay COBOL="$COBOL" \
    COBFLAGS="-fcobol-exceptions=EC-ALL -fplugin=$AFL/afl-gcc-pass.so" \
    OBS_LINK="$AFL/afl-compiler-rt.o"
cp "$TREE/relay" "$OUT/relay-afl"
AFL_PATH="$AFL" "$AFL/afl-gcc-fast" -O2 -o "$OUT/afl-wrapper" "$HERE/afl-wrapper.c"
# Seed relay.dat with a few real records so read paths have data to parse.
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
printf 'daniel aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nwife bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\n' >"$T/relay.conf"
post() { # token message-json-args
    local b="{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"post_message\",\"arguments\":$2}}"
    printf 'POST /mcp/%s HTTP/1.1\r\nContent-Length: %d\r\n\r\n%s' "$1" "${#b}" "$b" |
        (cd "$T" && "$OUT/relay-afl" >/dev/null)
}
post bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb '{"mood":"angry","wants":"talk","about":"dishes","message":"She said \"hi\"\nTalk later."}'
post aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa '{"message":"café \"quoted\" \\ back"}'
post aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa '{"message":"third","wants":"\"to\": trick"}'
cp "$T/relay.dat" "$OUT/seed-relay.dat"
echo "built $OUT/relay-afl $OUT/afl-wrapper ($(wc -c <"$OUT/seed-relay.dat") byte seed store)"
