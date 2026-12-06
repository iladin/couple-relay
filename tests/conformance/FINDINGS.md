# Conformance findings

Real protocol gaps found by the official suite (`@modelcontextprotocol/conformance` 0.1.16). Not fixed here; `src/relay.cbl` belongs to another track.

## 1. No Host/Origin validation (scenario `dns-rebinding-protection`)

- **Expected:** a request with a non-localhost `Host` or `Origin` header (for example `Host: evil.example.com`, `Origin: http://evil.example.com`) is rejected with HTTP 4xx. The MCP Streamable HTTP transport says servers MUST validate the `Origin` header to prevent DNS rebinding.
- **Actual:** HTTP 200 with a normal JSON-RPC response (`Expected HTTP 4xx for invalid Host/Origin headers, got 200`). The second check of the scenario (valid localhost headers accepted) passes.
- **Suggested fix (COBOL terms):** in the header-scanning loop of the HTTP request parser, capture the `Origin:` value into a new `WS-ORIGIN` field. After the request line and headers are parsed and before dispatch, if `WS-ORIGIN` is non-blank and not in the allow-list, build the existing 403 response paragraph and exit. Make the allow-list configurable in `relay.conf` (for example an `allow-origin <value>` line) so the public deployment behind a reverse proxy can list its own origin; default to accepting an absent `Origin` (non-browser clients send none). Do not hard-code a `Host` check for localhost, because the production Host is the public name. When fixed, remove `dns-rebinding-protection` from `expected-failures.txt`; the scenario's Host-header probe may then need `allow-host` support too.

## Not findings (looked at, behave correctly)

- `tools-call-*` scenarios answer `-32602 Unknown tool` because they call reference-server tools (`test_simple_text`, ...) that this server does not have. That is the spec-correct error.
- `resources/list`, `prompts/list`, `completion/complete`, `logging/setLevel` return `-32601 Method not found`, correct for undeclared capabilities.
