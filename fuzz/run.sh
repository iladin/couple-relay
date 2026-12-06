#!/usr/bin/env bash
# Run AFL++ against the relay for a time budget on ONE core.
# usage: fuzz/run.sh AFL_DIR WORK_DIR SECONDS [COBOL]
#   WORK_DIR gets build/ (binaries), findings/ (afl output, incl. crashes/ hangs/)
# Exit status: 0 = no crashes or hangs, 1 = crashes/hangs found, 2 = harness error.
# Re-running with the same WORK_DIR resumes the previous queue.
set -eu
AFL="$(cd "$1" && pwd)"; WORK="$2"; SECS="$3"; COBOL="${4:-gcobol}"
HERE="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$WORK"; WORK="$(cd "$WORK" && pwd)"
[ -x "$WORK/build/relay-afl" ] || "$HERE/build.sh" "$AFL" "$WORK/build" "$COBOL"
IN="$HERE/corpus"; RESUME=""
if [ -d "$WORK/findings/main/queue" ]; then IN="-"; RESUME=1; fi
export AFL_SKIP_CPUFREQ=1 AFL_I_DONT_CARE_ABOUT_MISSING_CRASHES=1 AFL_NO_UI=1 AFL_AUTORESUME=1
export AFL_BENCH_UNTIL_CRASH=0 AFL_IGNORE_SEED_PROBLEMS=1
# -t 2000: the relay never legitimately takes that long on <=16 KiB; slower = hang
# -m none: gcobol binaries map large static buffers (~1 MB)
set +e
timeout --signal=INT "$SECS" nice -n 19 "$AFL/afl-fuzz" \
    -i "$IN" -o "$WORK/findings" -S main -t 2000 -m none -x "$HERE/http.dict" \
    -- "$WORK/build/afl-wrapper" "$WORK/build/relay-afl" "$WORK/build/seed-relay.dat" \
    > "$WORK/afl.log" 2>&1
set -e
STATS="$WORK/findings/main/fuzzer_stats"
[ -f "$STATS" ] || { echo "afl-fuzz produced no stats; see $WORK/afl.log"; tail -20 "$WORK/afl.log"; exit 2; }
grep -E '^(run_time|execs_done|execs_per_sec|corpus_count|saved_crashes|saved_hangs|edges_found|total_edges) ' "$STATS" || true
NC=$(find "$WORK/findings/main/crashes" -type f ! -name README.txt 2>/dev/null | wc -l)
NH=$(find "$WORK/findings/main/hangs" -type f ! -name README.txt 2>/dev/null | wc -l)
echo "crashes=$NC hangs=$NH"
[ "$NC" -eq 0 ] && [ "$NH" -eq 0 ]
