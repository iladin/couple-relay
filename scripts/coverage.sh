#!/usr/bin/env bash
# Build with coverage instrumentation, run the end-to-end suite, report coverage.
#
# Outputs (repo root): coverage.xml (Cobertura), coverage.txt, coverage-html/
# Fails when line coverage is below the number in scripts/coverage-threshold.
#
# Env: COBOL (compiler, default gcobol), GCOV (gcov executable, default: same
#      directory/suffix as the compiler, else "gcov"), COVERAGE_THRESHOLD.
#
# Where the data lands: the instrumented binary writes one relay-<unit>.gcda per COBOL source
# to the absolute path of its object file (the repo root, where the .gcno files are). The
# tests copy the binary into tests/.work/<pid>/, but the gcda path is baked in
# at build time, so GCOV_PREFIX is not needed. Concurrent request processes
# merge into the same file under gcov's own file locking.
set -euo pipefail
cd "$(dirname "$0")/.."

COBOL="${COBOL:-gcobol}"
if [ -z "${GCOV:-}" ]; then
    # gcobol-15 -> gcov-15; /x/bin/gcobol -> /x/bin/gcov
    cob_path="$(command -v "$COBOL")"
    cand="$(dirname "$cob_path")/gcov${COBOL##*gcobol}"
    if [ -x "$cand" ]; then GCOV="$cand"; else GCOV=gcov; fi
fi
THRESHOLD="${COVERAGE_THRESHOLD:-$(tr -d '[:space:]' <scripts/coverage-threshold)}"

command -v gcovr >/dev/null || {
    echo "gcovr not found (apt install gcovr / pip install gcovr)"
    exit 2
}

rm -f relay relay*.gcda relay*.gcno coverage.xml coverage.txt
rm -rf coverage-html tests/.work
make COBOL="$COBOL" COBFLAGS="--coverage -O0 -g"
tests/run-tests.sh ./relay
ls relay*.gcda >/dev/null 2>&1 || {
    echo "no relay*.gcda produced; coverage data missing"
    exit 2
}

mkdir -p coverage-html
gcovr --root . --gcov-executable "$GCOV" --filter 'src/' --exclude 'src/obs_stub.cbl' \
    --txt coverage.txt --cobertura coverage.xml \
    --html-details coverage-html/index.html \
    --print-summary
cat coverage.txt

pct=$(gcovr --root . --gcov-executable "$GCOV" --filter 'src/' --exclude 'src/obs_stub.cbl' --json-summary-pretty 2>/dev/null |
    jq -r '.line_percent | floor')
echo "line coverage: ${pct}% (threshold ${THRESHOLD}%)"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
        echo "## Coverage"
        echo "Line coverage: **${pct}%** (threshold ${THRESHOLD}%)"
        echo '```'
        cat coverage.txt
        echo '```'
    } >>"$GITHUB_STEP_SUMMARY"
fi
if [ "$pct" -lt "$THRESHOLD" ]; then
    echo "FAIL: coverage ${pct}% is below threshold ${THRESHOLD}%"
    exit 1
fi
