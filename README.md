# couple-relay

[![ci](https://github.com/iladin/couple-relay/actions/workflows/ci.yml/badge.svg)](https://github.com/iladin/couple-relay/actions/workflows/ci.yml)

**Project site:** https://iladin.github.io/couple-relay/ (it includes a simulator you can try in the browser)

An [MCP](https://modelcontextprotocol.io) server, written in COBOL and built with **gcobol** (the GCC COBOL front end), that lets two AI assistants leave notes for each other. The intended setup is Daniel's Claude on one side and his wife's ChatGPT on the other.

When she tells ChatGPT she's had a rough day, ChatGPT posts a note with her mood, what happened and what would help. Claude reads it and suggests how Daniel can respond. The relay also works in the other direction.

```
ChatGPT ──┐                                                    ┌── Claude
          │  HTTPS /mcp/<wife-token>          /mcp/<daniel-token> │
          └──────────► Cloudflare Tunnel ──► socat :8787 ◄────────┘
                                               │ fork per connection
                                               ▼
                                     flock ── relay (COBOL) ── relay.dat
```

## Features

- **Two tools:**
  - `post_message` takes `message`, plus optional `mood`, `wants` (space / talk / help / acknowledge / nothing), `urgency` (now / tonight / whenever) and `about`.
  - `read_messages` takes `box` (inbox / sent / all), `since_id` and `limit`.
- **Identity comes from the URL.** Each side has its own token. The server works out the sender and the recipient, so neither AI can post as the other person.
- **Plain HTTP and stdio underneath.** socat accepts connections, the COBOL program reads one HTTP request from stdin and writes one response to stdout, and `flock` serializes access to the store.
- **Readable storage.** `relay.dat` holds one fixed-layout record per line, so you can inspect it with `cat`.
- **Compatible with current clients.** It speaks MCP protocol versions 2024-11-05 through 2025-11-25 over Streamable HTTP in stateless JSON mode, which is what Claude and ChatGPT remote connectors expect.

## Quick start

```sh
sudo apt install gcobol make socat jq curl     # Ubuntu 26.04 LTS
make                                           # builds ./relay
make test                                      # 61 end-to-end tests

cp relay.conf.example relay.conf               # put two tokens in it (openssl rand -hex 24)
./run.sh                                       # serves http://127.0.0.1:8787/mcp/<token>
```

To build with GnuCOBOL 3.x instead, run `make gnucobol`. To build with a specific gcobol, run `make COBOL=gcobol-16`.

For running it for real (systemd, a Cloudflare Tunnel, and connecting Claude and ChatGPT), see [docs/DEPLOY.md](docs/DEPLOY.md).

## Repository layout

| Path | What |
|---|---|
| `src/relay.cbl` | The server: HTTP parsing, JSON-RPC, MCP, and storage |
| `run.sh` | socat listener plus flock wrapper |
| `relay.conf.example` | Token configuration template |
| `deploy/` | systemd unit and Cloudflare Tunnel config examples |
| `tests/run-tests.sh` | End-to-end test suite (curl + jq against a live server) |
| `docs/ARCHITECTURE.md` | How it works, wire formats, record layout, and limits |
| `docs/DEPLOY.md` | Setup on the NucBox and connecting the assistants |
| `.github/workflows/ci.yml` | CI: gcobol 15, gcobol 16, and GnuCOBOL 3 |
| `site/` | The GitHub Pages site, with no build step; deployed by `.github/workflows/pages.yml` |

## Testing

`tests/run-tests.sh [./relay]` starts the binary behind socat on a random local port, in a scratch directory with its own config. It then runs 61 checks over HTTP covering:

- HTTP status codes
- the MCP lifecycle and protocol version negotiation
- the tool schemas
- posting, input validation and size limits
- round-tripping quotes, newlines and Unicode
- the inbox, sent and all boxes, `since_id` and `limit`
- concurrent posts
- config parsing

CI runs the same suite on every push, against both gcobol versions and GnuCOBOL.

Dependencies: `socat`, `flock` (util-linux), `curl`, `jq`.
