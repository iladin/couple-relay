# MCP conformance

`run.sh` starts the relay (socat + flock, scratch dir, two tokens, same pattern as `tests/run-tests.sh`) and runs selected scenarios of the official suite, [`@modelcontextprotocol/conformance`](https://github.com/modelcontextprotocol/conformance), pinned to 0.1.16 (override with `CONFORMANCE_PKG`).

```sh
make && tests/conformance/run.sh ./relay
SCENARIOS="ping" tests/conformance/run.sh ./relay   # subset
```

Needs socat, flock, curl, jq and node/npx. The suite is downloaded by `npx` on first use.

Each scenario is compared with `expected-failures.txt`. The run fails only on an unexpected failure or an unexpected pass.

## Scenarios run

| Scenario | Expected |
|---|---|
| `server-initialize` | pass |
| `ping` | pass |
| `tools-list` | pass |
| `server-sse-polling` | pass (the server is stateless JSON, so there is nothing to poll) |
| `dns-rebinding-protection` | **fail**, a real gap, see `FINDINGS.md` #1 |

## Scenarios skipped, and why

The suite targets a reference "everything" server. Our server exposes only `post_message` and `read_messages`, has no resources and no prompts, and answers every request as one stateless JSON response.

| Scenario | Reason |
|---|---|
| `tools-call-simple-text`, `-image`, `-audio`, `-embedded-resource`, `-mixed-content`, `-error`, `-with-logging`, `-with-progress`, `-sampling`, `-elicitation`, `json-schema-2020-12` | Call reference tools (`test_simple_text`, ...) that we don't have. Our `-32602 Unknown tool` is the correct reply. Our own tools are covered by `tests/run-tests.sh`. |
| `logging-set-level`, `completion-complete` | Capabilities not declared. We return `-32601`, which is correct. |
| `resources-*` (6 scenarios), `prompts-*` (4 scenarios) | No resources or prompts capability. |
| `elicitation-sep1034-defaults`, `elicitation-sep1330-enums` | Need server-initiated elicitation; no tools that use it. |
| `server-sse-multiple-streams` | Needs SSE streams; we only answer plain JSON. |

If a new tool or capability is added, add the matching scenarios to `DEFAULT_SCENARIOS` in `run.sh` and to this table.
