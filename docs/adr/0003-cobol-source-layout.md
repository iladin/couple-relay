# ADR 0003: Source layout and build system

- Status: Accepted
- Date: 2026-12-06

## Context

The original modernization plan proposed switching the whole build to CMake. The project is a single COBOL program built with one compiler invocation, supporting gcobol (primary) and GnuCOBOL (second opinion). Contributors and CI use `make` today.

## Decision

- The top-level build stays a single `Makefile`. There is no CMake at the top level. Targets such as `make`, `make test`, `make gnucobol` and `COBFLAGS` hooks for coverage, fuzz and hardening builds live there.
- COBOL sources live in `src/`, tests in `tests/`, documentation in `docs/`, decisions in `docs/adr/`.
- `obs/` (the C++ observability shim, ADR 0002) has its own CMake project, because it depends on C++ libraries that need CMake to resolve. The Makefile may invoke it, but CMake does not drive the COBOL build.
- Splitting the monolith into subprograms (JSON scan, record codec, HTTP) stays within `src/`, wired up by the Makefile.

## Consequences

- No second build system to learn for the COBOL path; one command (`make test`) works everywhere, including the devcontainer.
- Presets (`dev`, `coverage`, `fuzz`, `release`) become Makefile variables or targets rather than CMake presets.
- Two build systems coexist once `obs/` lands, and the Makefile must keep the boundary between them thin.
- If the build grows enough to need dependency graphs or multiple toolchains at top level, revisit this ADR.
