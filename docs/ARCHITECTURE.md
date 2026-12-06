# Architecture

## Request flow

1. **socat** listens on `127.0.0.1:8787`. For each TCP connection it forks `flock relay.lock ./relay` with the socket attached to stdin and stdout.
2. **flock** holds an exclusive lock for the whole request, so reads and appends to `relay.dat` never interleave. Requests are short (a few milliseconds), so a household's traffic never notices the queue.
3. **relay** (COBOL) runs once per connection:
   1. Sets `OBS_RELEASE` to its build version and calls `obs_init` (a no-op unless telemetry is configured).
   2. Loads `relay.conf` (two `<name> <token>` users, plus optional `allow-host` / `allow-origin` lines).
   3. Reads the HTTP request byte by byte using libc `read(2)`: the request line, the headers (`Content-Length`, `Host`, `Origin` and `traceparent` matter), then exactly `Content-Length` bytes of body.
   4. Calls `obs_request_begin` with the `traceparent` value, so the server span joins the caller's trace.
   5. Routes on the path. `/healthz` is the health check. `/mcp/<token>` is matched against the configured tokens; the match decides who is calling (`ME`) and who the partner is (`PEER`). Any other path gets a `404`. `Host` and `Origin` are checked against the allow-lists from `relay.conf` for both routes (a bad one is a `403`; see the DNS-rebinding note below).
   6. Handles one JSON-RPC message and writes one HTTP response with `write(2)`, sending `Connection: close`. `SEND-RESPONSE` then calls `obs_request_end` with the real status.
   7. Calls `obs_shutdown` (flushes telemetry), resets `RETURN-CODE` to 0 and exits.

The COBOL handles no sockets, threads or TLS. TLS is terminated at Cloudflare Tunnel or Tailscale Funnel.

## Source layout

| File | PROGRAM-ID | Responsibility |
|---|---|---|
| `src/relay.cbl` | `relay` | Main program: `relay.conf`, request parsing, routing, JSON-RPC dispatch, the two tool handlers, `relay.dat` file I/O |
| `src/jsonscan.cbl` | `jsonscan` | `"key":` lookup and value capture (the scanner described under JSON handling) |
| `src/record.cbl` | `relrec` | `relay.dat` record encode/decode, timestamp formatting, number to text. `relrec` because `RECORD` is a reserved word |
| `src/httpio.cbl` | `httpio` | Line and body reads from fd 0, response framing, plain error bodies, `write(2)` loop |
| `src/obs_stub.cbl` | `obs_init`, `obs_request_begin`, `obs_attr_str`, `obs_attr_int`, `obs_span_begin`, `obs_span_end`, `obs_event`, `obs_error`, `obs_request_end`, `obs_shutdown` | No-op stand-ins for the libobs C API. Linked by the default build; `make OBS=1` links the real `libobs.so` instead |
| `build/version.cpy` | (copybook, generated) | `WS-VERSION` etc., written by `make` from `scripts/version.sh`; `COPY`ed by `relay.cbl` |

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
| `GET` / `DELETE` on `/mcp/<token>` | `405` with `Allow: POST` (no SSE stream, no sessions) |
| `GET /healthz` | `200 {"status":"ok","version":"<ver>"}` or `503 {"status":"unhealthy","reason":"config"\|"storage"}`; other methods `405` with `Allow: GET` |
| Foreign `Host` / `Origin` (when `allow-host` / `allow-origin` are configured, or any `Origin` when none is) | `403` |
| Body over 16 KiB | `413` |
| Unknown token or path | `404` |

| Method | Behavior |
|---|---|
| `initialize` | Reports `serverInfo.version` (the build version, below). Echoes `protocolVersion` if it is one of 2024-11-05, 2025-03-26, 2025-06-18 or 2025-11-25; otherwise answers with 2025-06-18. Advertises `tools`, and returns `instructions` naming the caller and the partner. |
| `ping` | `{}` |
| `tools/list` | `post_message` and `read_messages`, with JSON Schemas and annotations (`read_messages` is `readOnlyHint: true`) |
| `tools/call` | Returns the result as `structuredContent`, plus the same JSON as a `text` content block for older clients. Validation failures come back as `isError: true`. |
| anything else | JSON-RPC error `-32601`; an unknown tool gets `-32602` |

## Health check and version

`GET /healthz` is unauthenticated and goes through the same `Host` / `Origin` validation as the MCP endpoint, so an uptime monitor must send the public `Host` that is on the `allow-host` list. It returns `200` only when `relay.conf` yielded two valid users and `relay.dat` can be opened for append and for reading. The storage probe is `OPEN EXTEND` plus `CLOSE`: it writes nothing, and creates an empty `relay.dat` if there is none (the first post would anyway). A directory or an unwritable file gives `503` with `"reason":"storage"` (and an `obs_error`, because that is a real fault); a bad config gives `503` with `"reason":"config"` and no `obs_error`. The request is `flock`-serialised like any other, so the probe cannot race a post.

The version string has one source, `scripts/version.sh`: `$VERSION` if set (`make VERSION=1.2.3`, for Docker builds without `.git`), else the `VERSION` file, else `.release-please-manifest.json` key `"."`, else `0.1.0`, with `+<git short sha>` appended when `git` can supply one. `make` writes it to `build/version.cpy` only when it changed. The same string is `serverInfo.version`, the `/healthz` `version`, and (through `setenv("OBS_RELEASE")` at start-up) the `service.version` resource attribute and the Sentry release. `make print-version` shows it.

## Observability

`relay.cbl` calls the libobs C API (`obs/include/obs.h`, `docs/OBSERVABILITY.md`). It hands over only allow-listed, non-sensitive values: the HTTP method (a fixed vocabulary, else `_OTHER`), the route template (`/mcp/{token}` or `/healthz`, never the real path), the MCP method and tool name (fixed vocabularies, else `_other` / `_unknown`), the protocol version, the configured caller name, the note id, the box, counts, and the status. Message text, mood, wants, about, urgency, tokens and the URL path never reach `obs_*`. Child spans `relay.store.scan` and `relay.store.append` wrap the file I/O. `obs_error` (a Sentry event plus an error span) is reserved for storage I/O failures, a broken `relay.conf`, and a failed health check on storage; client validation errors, 404 and 403 are normal traffic and are not reported. The default build links `src/obs_stub.cbl`, which makes every call a no-op, so a plain `make` needs nothing but the COBOL compiler.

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
