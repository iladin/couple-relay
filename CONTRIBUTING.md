# Contributing

## Setup

The quickest path is the devcontainer (`.devcontainer/`, works in Codespaces). It is Ubuntu 26.04 with `gcobol`, `make`, `socat`, `jq`, `curl`, `util-linux`, `gcovr` and `shellcheck`, and it runs `make test` after creation.

Without the devcontainer, install the same packages on Ubuntu 26.04 and run:

```sh
make          # builds ./relay
make test     # 61 end-to-end checks
```

GnuCOBOL 3 is a supported second compiler: `make gnucobol`.

## Hooks

```sh
pip install pre-commit
pre-commit install
pre-commit run --all-files
```

CI runs the same hooks (`.github/workflows/lint.yml`).

## Commits and pull requests

- Use Conventional Commits: `feat:`, `fix:`, `docs:`, `ci:`, `chore:`, `refactor:`, `test:`. release-please derives versions and `CHANGELOG.md` from them. Add `!` or a `BREAKING CHANGE:` footer for breaking changes.
- Keep PRs small and focused. New behavior needs a test in `tests/run-tests.sh`.
- Hard-to-reverse decisions get an ADR in `docs/adr/` (copy `0000-template.md`).
- Never put real tokens or note contents in tests, logs, issues or fixtures.

## Layout

See `docs/ARCHITECTURE.md` for the design and `docs/MODERNIZATION.md` for the roadmap.

## Conduct

Participation is governed by `CODE_OF_CONDUCT.md`.
