# Fuzzing and runtime-check hardening

Phase 1 of `docs/MODERNIZATION.md`. Everything here was measured with gcobol 15.1.0.

## 1. What `-fcobol-exceptions` actually catches

`-fcobol-exceptions=LIST` takes a comma-separated list of exception names
(`EC-ALL`, `EC-BOUND-SUBSCRIPT`, `EC-BOUND-REF-MOD`, `EC-SIZE`, ...). Build with
`make COBFLAGS="-fcobol-exceptions=EC-ALL"`. A violation is fatal: the program
prints `fatal exception at file.cbl:LINE:STATEMENT EC-... (...)` to stderr and
calls `abort()` (SIGABRT, exit 134). That is what makes it fuzzable: AFL++ sees
a crash. Without the flag, every case below runs on silently.

Probed with small programs (see "Reproducing the probes"):

| Condition | Without flag | `EC-ALL` |
|---|---|---|
| Subscript past `OCCURS` (`E(9)` of 4) | silent, writes outside the table | abort `EC-BOUND-SUBSCRIPT` |
| Subscript 0 | silent | abort `EC-BOUND-SUBSCRIPT` |
| Subscript past `OCCURS DEPENDING ON` count | silent | abort `EC-BOUND-SUBSCRIPT` |
| Ref-mod start past field `F(9:1)` | silent | abort `EC-BOUND-REF-MOD` |
| Ref-mod length past end `F(2:20)`, start 0 | silent | abort `EC-BOUND-REF-MOD` |
| `COMPUTE`/`ADD` result too big for target, no `ON SIZE ERROR` | silent truncation | abort `EC-SIZE-TRUNCATION` |
| Same, with `ON SIZE ERROR` clause | handled by the clause | handled by the clause (no abort) |
| `FUNCTION NUMVAL` of non-numeric text | returns 0 | abort `EC-ARGUMENT-FUNCTION` |
| `MOVE` of a wide number to a narrow `PIC 99` | silent truncation | **not trapped** |
| Non-digits in a `PIC 9` field used in `ADD` | silent | **not trapped** |
| Negative value `MOVE`d to unsigned `PIC 9` | silent | **not trapped** |

Takeaways: `EC-ALL` is the strongest setting and the only one needed. It traps
bounds (subscripts, ref-mod, ODO) and arithmetic truncation, which are the
memory-safety-relevant classes. It does not trap plain `MOVE` truncation or bad
numeric data. `tests/run-tests.sh` passes 61/61 against an `EC-ALL` build.

Beware (found by the fuzzer, see below): gcobol evaluates both sides of `AND`,
so `IF D > 0 AND X(1:D) IS NUMERIC` still evaluates `X(1:0)` and aborts under
`EC-BOUND-REF-MOD`. Nest the `IF`s when the second condition is only valid if
the first holds. In a normal build this pattern is silently harmless, which is
why only the hardened build exposes it.

### Reproducing the probes

```
cat > p.cbl <<'COB'
       >>SOURCE FORMAT IS FREE
IDENTIFICATION DIVISION.
PROGRAM-ID. p.
DATA DIVISION.
WORKING-STORAGE SECTION.
01 T.
   05 E PIC X OCCURS 4.
01 I PIC 9(4) VALUE 9.
PROCEDURE DIVISION.
    MOVE "x" TO E(I)
    DISPLAY "survived"
    STOP RUN.
COB
gcobol -o p p.cbl && ./p                                  # survived
gcobol -fcobol-exceptions=EC-ALL -o p p.cbl && ./p; echo $?   # abort, 134
```

## 2. The fuzz harness

**Fuzzer: AFL++ 4.34c in GCC-plugin mode (option a), built against GCC 15.**
`afl-gcc-pass.so` is a GCC plugin that instruments GIMPLE. gcobol accepts
`-fplugin=...` and the plugin instruments gcobol's output the same as C, so
no QEMU mode and no dumb fuzzer are needed. The distro `afl++` package is not
used because the plugin must match the compiler that produces the object code
(system gcc here was 13; gcobol is 15). The workflow builds AFL++ from the
pinned tag with `CC=gcc-15` (about 35 seconds). Link line needs
`afl-compiler-rt.o` explicitly (`afl-gcc-fast` normally adds it).

Files (all under `fuzz/`):

- `afl-wrapper.c`: fork-server wrapper compiled with `afl-gcc-fast`. Per
  execution it creates a temp dir, writes `relay.conf` (two tokens), copies a
  seeded `relay.dat`, runs the instrumented relay with the input on stdin,
  deletes the dir, and re-raises any fatal signal so AFL++ records a crash.
  This keeps `relay.dat` from growing and executions independent. The relay
  child shares the AFL bitmap and has `AFL_NO_FORKSRV=1`.
- `build.sh AFL_DIR OUT [COBOL]`: builds `relay-afl` (with `EC-ALL`, so bounds
  and size violations abort) plus the wrapper and a seeded `relay.dat`.
- `run.sh AFL_DIR WORK SECONDS [COBOL]`: runs one `afl-fuzz` instance at
  `nice -n 19` on one core, `-t 2000` hang timeout, `-m none`, dictionary
  `http.dict`. Exit 1 if crashes or hangs were saved. Resumes a previous queue
  in the same `WORK`.
- `gen-seeds.sh`: regenerates `corpus/` (raw HTTP requests mirroring each
  request shape in `tests/run-tests.sh`, plus framing edge cases: lying,
  huge, negative, lowercase Content-Length, truncated headers, LF-only).
- `http.dict`: HTTP and JSON-RPC tokens, escapes, UTF-8 edge bytes.
- `regressions/`: crashers found, as raw requests (optional `.status` file =
  expected HTTP status).

Local run:

```
git clone --depth 1 --branch v4.34c https://github.com/AFLplusplus/AFLplusplus aflsrc
make -C aflsrc source-only NO_PYTHON=1 NO_NYX=1 CC=gcc-15 CXX=g++-15 LLVM_CONFIG=/nonexistent
fuzz/run.sh aflsrc /tmp/fuzzwork 1800
```

Replay without a fuzzer (what CI runs on every nightly, and anyone can run):

```
tests/hardening/run.sh          # builds EC-ALL, runs the 61 e2e tests, replays corpus + regressions
```

Crash triage: `AFL_NO_FORKSRV=1 work/build/relay-afl < crash-file` run in a
dir with a `relay.conf`; the abort message names the source line.

## 3. Nightly workflow

`.github/workflows/fuzz.yml`: 03:17 UTC and manual dispatch (default 600 s).
ubuntu:26.04 container without git (same reason as `ci.yml`). Runs the
hardening replay, restores the corpus cache, builds AFL++, fuzzes, then
uploads queue, crashes, hangs and stats as the `fuzz-findings` artifact. The
job fails when any crash or hang is saved. To keep a crasher: copy it to
`fuzz/regressions/NNN-name.http`, fix the bug, and the hardening replay guards it.

## 4. Results so far

Run totals (AFL++ 4.34c, one core at `nice -n 19`, 2 CPU shared machine):

| Session | Time | Executions | Result |
|---|---|---|---|
| 1 (pre-fix builds, stopped at first crash) | about 1 min | about 5k | bugs 1-3 |
| 2 (fixed source, clean start from `fuzz/corpus`) | 30 min | 426,119 (about 240/s) | 0 crashes, 0 hangs, 2793 edges (plateaued after about 15 min), 273 queue entries |


| # | Where | Bug | Status |
|---|---|---|---|
| 1 | `READ-REQUEST`, `COMPUTE WS-CLEN = FUNCTION NUMVAL(...)` | Content-Length over 9 digits silently truncated modulo 1e9 in normal builds (`1000000010` read as 10), `EC-SIZE-TRUNCATION` abort in hardened builds | Fixed (reg. 001) |
| 2 | same | non-numeric Content-Length text: `EC-ARGUMENT-FUNCTION` abort in hardened builds, returns 0 normally | Fixed (reg. 002) |
| 3 | same | the first fix evaluated `WS-CL-TXT(1:0)` for an empty value (`AND` does not short-circuit) | Fixed (reg. 003) |

No crash or hang has been found in the JSON scanner (`FIND-KEY`, `TAKE-VALUE`)
or the store code during the runs below.

## Findings not yet fixed

None.

## Limits and caveats

- Coverage is edge coverage of the COBOL-generated code via the GCC plugin,
  not of libgcobol; libgcobol itself is uninstrumented.
- Plain `MOVE` truncation and invalid numeric data are not trapped by the
  exception checker, so a fuzzer will not flag them.
- The relay is exercised on one request per process; state-dependent bugs
  across requests (a corrupt `relay.dat`) are only reached through the seeded
  store, not by mutating it.
- The AFL++ tarball in the workflow is pinned by tag, not by SHA-256 (the
  hash could not be fetched from the build sandbox). Add one before relying on it.
- `fuzz.yml` was not executed on GitHub. Its steps were run locally except
  the apt package names (`gcobol-15`, `gcc-15-plugin-dev`) and the cache actions.
