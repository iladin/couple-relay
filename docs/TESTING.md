# Testing

Three layers, all run against a real server process over HTTP.

| Layer | Command | Needs |
|---|---|---|
| End-to-end (61 checks) | `make test` or `tests/run-tests.sh ./relay` | socat, flock, curl, jq |
| Coverage | `scripts/coverage.sh` | the above, gcovr |
| MCP conformance | `tests/conformance/run.sh ./relay` | the above, node and npx |

## Coverage

```sh
scripts/coverage.sh        # COBOL=gcobol-16 GCOV=gcov-16 to pick a toolchain
```

It builds with `make COBFLAGS="--coverage -O0 -g"`, runs the end-to-end suite, then runs gcovr over the `.gcda`/`.gcno` files. Outputs in the repo root: `coverage.xml` (Cobertura), `coverage.txt`, `coverage-html/index.html`. It exits non-zero when line coverage is below `scripts/coverage-threshold`.

The tests run a copy of the binary from `tests/.work/<pid>/`, but the instrumented binary writes `relay.gcda` to the absolute path baked in at build time (the repo root), so no `GCOV_PREFIX` is needed. Request processes merge into the same file under gcov's locking.

Raise the threshold when coverage rises; never lower it to make a change pass. Current measured value: 97.2% of 494 lines, threshold 97.

Do not run `make` for a normal build right after the coverage script without `make clean`: the leftover `relay` is instrumented. `scripts/coverage.sh` always starts clean.

## Conformance

See `tests/conformance/README.md` for the scenarios run and skipped. Expected failures live in `tests/conformance/expected-failures.txt`; real gaps found are written up in `tests/conformance/FINDINGS.md`. The suite version is pinned in `run.sh`; bump it deliberately.

## CI

`.github/workflows/ci.yml` has four jobs: gcobol 16 and 16 (build and e2e), GnuCOBOL (build and e2e), `coverage` (runs `scripts/coverage.sh`, writes the summary to the job summary, uploads `coverage.xml` and `coverage-html` as artifacts, and uploads to Codecov only when the `CODECOV_TOKEN` secret exists) and `conformance` (builds with gcobol 16 and runs the conformance suite). Jobs run in plain Ubuntu containers without git, because the repo uses SHA-256 git objects.
