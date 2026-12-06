# Unit tests

GoogleTest suites that call the COBOL subprograms directly through the C ABI.
The black-box suite (`tests/run-tests.sh`) stays the regression oracle for the
whole server; these tests pin down edge cases that are awkward to reach over HTTP.

    make unit                                   # build and run
    make unit COBFLAGS="--coverage -O0 -g"      # same, with gcov data

## What is tested

| File | Subprogram | Source |
|---|---|---|
| `jsonscan_test.cpp` | `jsonscan` | `src/jsonscan.cbl` |
| `record_test.cpp` | `relrec` | `src/record.cbl` |
| `httpio_test.cpp` | `httpio` | `src/httpio.cbl` |

`cobol_api.hpp` declares the entry points and wraps each call. COBOL `DISPLAY`
fields are fixed-width and space padded, so the wrappers pad every argument to
the width the LINKAGE SECTION declares. Numeric arguments are 4-byte
`PIC S9(9) COMP-5`, i.e. a C `int`.

## How the link works

1. Each `src/<sub>.cbl` is compiled on its own: `gcobol $(COBFLAGS) -c -o build/unit/<sub>.o src/<sub>.cbl`.
   The symbols are the lower-case program names: `jsonscan`, `relrec`, `httpio`.
2. GoogleTest is built from `/usr/src/googletest` (package `libgtest-dev`) with the same
   `g++` that links the binary, so there is no libstdc++ ABI mix. Override with `GTEST_DIR=...`.
3. Link with `g++ ... -L<dir of libgcobol.so> -lgcobol -lpthread`. The Makefile finds
   the directory with `gcobol -print-file-name=libgcobol.so`. No COBOL `main` is needed;
   libgcobol initializes itself when a subprogram is first called.
4. At run time `libgcobol.so` must be findable (`LD_LIBRARY_PATH=<gcc15>/lib64` for a
   non-system gcobol). Use the g++ that ships with that gcobol (same PATH).

`relay.cbl` itself is not unit-tested (it has file I/O and `STOP RUN`); the
end-to-end suite covers it. The subprograms are gcobol-only for `make unit`;
`make gnucobol` builds and passes the 61 end-to-end checks with `cobc`.

## Coverage

    make clean
    make unit COBFLAGS="--coverage -O0 -g"
    cd build/unit && gcov -n jsonscan.gcda record.gcda httpio.gcda

Measured: jsonscan 100% (57 lines), record 100% (49), httpio 100% (67).

## Notes on the subprogram contracts

* Subprograms keep no state between calls (all working-storage is set on entry).
* `jsonscan` leaves the value buffer untouched when the value is empty or longer
  than 8000 bytes: callers must check `val-len` first (the test
  `ValueOf8001BytesIsReportedButNotCopied` pins this).
* `jsonscan` may read one byte past `body-len`; the buffer needs slack
  (the relay's `WS-BODY` has 16 spare bytes).
* The COBOL reserved word `RECORD` is why the record codec's PROGRAM-ID is `relrec`.
