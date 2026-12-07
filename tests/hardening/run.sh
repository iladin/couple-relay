#!/usr/bin/env bash
# Hardening test: build the relay with gcobol runtime exception checking
# (-fcobol-exceptions=EC-ALL: subscript, ref-mod, size truncation, function
# argument errors all abort with SIGABRT), then
#   1. run the normal end-to-end suite against that build,
#   2. replay the seed corpus, fuzz/regressions/ and any extra dirs given,
#      failing on any signal exit, hang, or unexpected status.
# usage: tests/hardening/run.sh [extra-input-dir ...]
# env:   COBOL=gcobol  OUT=<scratch dir>  SKIP_E2E=1
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
COBOL="${COBOL:-gcobol}"
OUT="${OUT:-$(mktemp -d)}"
mkdir -p "$OUT"
BIN="$OUT/relay-hardened"
FAIL=0

echo "== build with -fcobol-exceptions=EC-ALL ($COBOL)"
# Build through the Makefile in a scratch copy so all sources, the generated
# version copybook and the obs stub are included and the repo stays clean.
TREE="$OUT/tree"
rm -rf "$TREE"
mkdir -p "$TREE"
cp -r "$ROOT/Makefile" "$ROOT/src" "$ROOT/scripts" "$TREE/"
make -s -C "$TREE" relay COBOL="$COBOL" COBFLAGS="-fcobol-exceptions=EC-ALL" >&2 || {
    echo "build failed"
    exit 2
}
cp "$TREE/relay" "$BIN"

if [ -z "${SKIP_E2E:-}" ]; then
    echo "== end-to-end suite against hardened build"
    "$ROOT/tests/run-tests.sh" "$BIN" | tail -3 || FAIL=1
    [ "${PIPESTATUS[0]}" -eq 0 ] || FAIL=1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
printf 'daniel aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nwife bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\n' >"$WORK/relay.conf"
[ -f "$OUT/seed-relay.dat" ] && cp "$OUT/seed-relay.dat" "$WORK/relay.dat.seed"

N=0
replay() { # file
    local f="$1" rc status exp
    rm -f "$WORK/relay.dat"
    [ -f "$WORK/relay.dat.seed" ] && cp "$WORK/relay.dat.seed" "$WORK/relay.dat"
    (cd "$WORK" && timeout 5 "$BIN" <"$f" >"$WORK/out" 2>"$WORK/err")
    rc=$?
    N=$((N + 1))
    if [ "$rc" -ge 124 ]; then
        echo "  FAIL rc=$rc (124=hang, >=128=signal) $f"
        head -c 200 "$WORK/err"
        FAIL=1
        return
    fi
    exp="${f%.http}.status"
    if [ -f "$exp" ]; then
        status="$(head -1 "$WORK/out" | cut -d' ' -f2)"
        [ "$status" = "$(cat "$exp")" ] || {
            echo "  FAIL status $status != $(cat "$exp") $f"
            FAIL=1
        }
    fi
}

echo "== replay corpus and regressions"
for d in "$ROOT/fuzz/corpus" "$ROOT/fuzz/regressions" "$@"; do
    [ -d "$d" ] || continue
    for f in "$d"/*; do
        case "$f" in *.md | *.status | */README.txt) continue ;; esac
        [ -f "$f" ] && replay "$f"
    done
done
echo "replayed $N inputs"
if [ "$FAIL" -eq 0 ]; then echo "hardening: OK"; else echo "hardening: FAILED"; fi
exit "$FAIL"
