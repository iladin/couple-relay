# Security policy

## Reporting a vulnerability

Use GitHub private vulnerability reporting: open the repository's **Security** tab and choose **Report a vulnerability**. Do not open a public issue or pull request for a vulnerability.

Expect an acknowledgement within a few days. This is a small personal project, so fixes are best effort.

## Supported versions

Only the latest release on `main` is supported. The project is pre-1.0 (`0.x`), and fixes are not backported.

## Scope and design notes

- **Token in URL.** Callers authenticate with a token in the request URL, because the MCP clients this serves can't set custom headers. URLs end up in proxy and tunnel logs, browser history and referrers. Treat the full URL as a secret, use a long random token, rotate it if it leaks, and keep the server behind TLS (Cloudflare Tunnel or Tailscale Funnel). This is a known, accepted design trade-off, not a vulnerability by itself. Reports about token leakage through logs the server itself writes are in scope.
- **Storage.** Notes are stored in plain text in `relay.dat`. Protect the host filesystem. Encryption at rest is out of scope.
- **Input parsing.** The server parses raw HTTP and JSON in COBOL. Memory-safety and parsing bugs (crashes, truncation, injection into stored records) are in scope.
- **Out of scope:** denial of service by an authenticated caller, issues requiring local access to the host, and weaknesses in socat, Cloudflare or Tailscale themselves.
