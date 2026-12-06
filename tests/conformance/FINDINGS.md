# Conformance findings

Real protocol gaps found by the official suite (`@modelcontextprotocol/conformance` 0.1.16). 

## 1. No Host/Origin validation (scenario `dns-rebinding-protection`): FIXED

- **Was:** a request with a foreign `Host` or `Origin` header got HTTP 200. The MCP Streamable HTTP transport says servers MUST validate `Origin` to prevent DNS rebinding.
- **Fix:** `relay.conf` accepts `allow-host` and `allow-origin` lines (see `relay.conf.example`). An `Origin` that is not allowed gets `403`; an `Origin` is allowed on an exact `allow-origin` match or when its hostname is on the `allow-host` list; if any `allow-host` is configured, the `Host` header must be on the list. Requests with no `Origin` are always accepted, so ChatGPT and Claude connectors are unaffected. The suite runs with `allow-host localhost` and `127.0.0.1`.
- **Tests:** 25 checks in `tests/run-tests.sh` under "host/origin validation".

## Not findings (looked at, behave correctly)

- `tools-call-*` scenarios answer `-32602 Unknown tool` because they call reference-server tools (`test_simple_text`, ...) that this server does not have. That is the spec-correct error.
- `resources/list`, `prompts/list`, `completion/complete`, `logging/setLevel` return `-32601 Method not found`, correct for undeclared capabilities.
