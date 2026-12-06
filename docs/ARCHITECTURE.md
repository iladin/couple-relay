# Architecture

## Request flow

1. **socat** listens on `127.0.0.1:8787`. For each TCP connection it forks `flock relay.lock ./relay` with the socket attached to stdin and stdout.
2. **flock** holds an exclusive lock for the whole request, so reads and appends to `relay.dat` never interleave. Requests are short (a few milliseconds), so a household's traffic never notices the queue.
3. **relay** (COBOL) runs once per connection:
   1. Loads `relay.conf`.
   2. Reads the HTTP request byte by byte using libc `read(2)`: the request line, the headers (it only cares about `Content-Length`), then exactly `Content-Length` bytes of body.
   3. Matches the path `/mcp/<token>` against the configured tokens. The match decides who is calling (`ME`) and who the partner is (`PEER`). Any other path gets a `404`.
   4. Handles one JSON-RPC message and writes one HTTP response with `write(2)`, sending `Connection: close`.
   5. Exits.

The COBOL handles no sockets, threads or TLS. TLS is terminated at Cloudflare Tunnel or Tailscale Funnel.

## Source layout

| File | PROGRAM-ID | Responsibility |
|---|---|---|
| `src/relay.cbl` | `relay` | Main program: `relay.conf`, request parsing, routing, JSON-RPC dispatch, the two tool handlers, `relay.dat` file I/O |
| `src/jsonscan.cbl` | `jsonscan` | `"key":` lookup and value capture (the scanner described under JSON handling) |
| `src/record.cbl` | `relrec` | `relay.dat` record encode/decode, timestamp formatting, number to text. `relrec` because `RECORD` is a reserved word |
| `src/httpio.cbl` | `httpio` | Line and body reads from fd 0, response framing, plain error bodies, `write(2)` loop |

`relay` CALLs the others by literal name. Subprograms take an explicit LINKAGE
interface (numbers are `PIC S9(9) COMP-5`), keep no state between calls, and have C++
GoogleTest suites in `tests/unit/` (`make unit`). `make` compiles all four sources in a
single gcobol (or `cobc -x -fstatic-call`) invocation, so `--coverage` produces
`.gcno`/`.gcda` files for every source.

## MCP surface

The server implements Streamable HTTP in **stateless JSON mode**:

| Request | Response |
|---|---|
| `POST` with a JSON-RPC request (has an `id`) | `200`, `application/json`, one JSON-RPC response |
| `POST` with a notification or response (no `id`) | `202`, empty body |
| `GET` / `DELETE` | `405` with `Allow: POST` (no SSE stream, no sessions) |
| Body over 16 KiB | `413` |
| Unknown token or path | `404` |

| Method | Behavior |
|---|---|
| `initialize` | Echoes `protocolVersion` if it is one of 2024-11-05, 2025-03-26, 2025-06-18 or 2025-11-25; otherwise answers with 2025-06-18. Advertises `tools`, and returns `instructions` naming the caller and the partner. |
| `ping` | `{}` |
| `tools/list` | `post_message` and `read_messages`, with JSON Schemas and annotations (`read_messages` is `readOnlyHint: true`) |
| `tools/call` | Returns the result as `structuredContent`, plus the same JSON as a `text` content block for older clients. Validation failures come back as `isError: true`. |
| anything else | JSON-RPC error `-32601`; an unknown tool gets `-32602` |

## JSON handling

There's no JSON library. `FIND-KEY` scans the body for `"key"`, then optional whitespace, then `:`, and captures the value:

- **Strings** are kept still escaped, exactly as they arrived. Since they were valid JSON going in, they can be written back into JSON output without re-escaping. That's how quotes, newlines and Unicode survive the round trip. Any raw control bytes are scrubbed to spaces, so a stored record never spans lines.
- **Numbers, booleans and null** are captured as raw tokens.
- **Objects and arrays** only report where they start. This is used to narrow later lookups, so `name` is looked up inside `params` and tool arguments inside `arguments`.
- **Key-like text inside a string value** is skipped. A key preceded by `\` is an escaped quote inside some value, not a real key.

It isn't a general-purpose parser. It's enough for the messages MCP clients send, and the test suite covers the tricky cases.

## Storage: `relay.dat`

`relay.dat` is a line-sequential file with one fixed-layout record per note:

| Offset | Length | Field | Example |
|---|---|---|---|
| 1 | 8 | id (zero-padded) | `00000001` |
| 9 | 16 | from | `wife` |
| 25 | 16 | to | `daniel` |
| 41 | 25 | timestamp (server local time) | `2026-12-05T19:14:45-08:00` |
| 66 | 5 | length of the JSON fragment | `00159` |
| 71 | ≤4600 | JSON fragment (members only, no braces) | `"message":"...","mood":"angry"` |

Each post scans the file for the highest id and appends a record with that id plus one. Reads scan the file twice: once to count the matching notes, and again to emit the newest `limit` of them. At household volume, years of notes add up to a few MB, and each scan takes milliseconds.

To back up, copy the file. To reset, delete it. Ids start over at 1.

## Limits

| What | Limit |
|---|---|
| Request body | 16 KiB |
| `message` | 4000 bytes as escaped JSON (the schema advertises 1500 characters) |
| `mood`, `wants`, `urgency` | 120 bytes |
| `about` | 400 bytes |
| `read_messages.limit` | default 10, max 20 |
| Names | up to 16 characters; use lowercase letters |
| Tokens | 24–128 characters, no spaces |

## Portability notes

- The source uses free format (`>>SOURCE FORMAT IS FREE`) and the ISO features that gcobol and GnuCOBOL share.
- Raw I/O uses `CALL "read"` and `CALL "write"` with `BY VALUE` arguments. gcobol links them directly; GnuCOBOL needs `-fstatic-call`, which `make gnucobol` passes.
- `CURRENT-DATE` provides the timestamp, including the UTC offset.
