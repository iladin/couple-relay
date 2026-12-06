// core.h - pure logic of the shim: allowlist, traceparent, scrubbing.
// No third-party dependencies, so it is unit-testable and cheap.
#pragma once
#include <string>
#include <string_view>

namespace obs {

// ---- COBOL string helpers -------------------------------------------------
// Copy a possibly NUL-terminated / space-padded name (not length-delimited).
// Reads at most max_len bytes, stops at NUL, trims trailing spaces.
std::string name_from(const char *p, size_t max_len = 96);
// Copy a length-delimited value; trims trailing spaces; caps to max_len.
std::string value_from(const char *p, int len, size_t max_len = 256);

// ---- privacy --------------------------------------------------------------
// Exact allowlist of attribute keys (the only data that may leave the box).
bool key_allowed(std::string_view key);
// Deny-list of key names that must never appear anywhere in a Sentry event
// (case-insensitive exact match).
bool key_denied(std::string_view key);
// Replace "/mcp/<token-like chars>" with "/mcp/[redacted]" and
// "Bearer <token>" with "Bearer [redacted]"; also caps length.
std::string scrub_string(std::string_view s, size_t max_len = 1024);

// ---- W3C trace context ----------------------------------------------------
struct TraceParent {
  bool valid = false;
  char trace_id[33] = {0};  // 32 lower hex
  char span_id[17] = {0};   // 16 lower hex
  unsigned char flags = 0;
};
// Parses "vv-<32hex>-<16hex>-<2hex>"; rejects version ff, uppercase hex,
// all-zero ids, wrong lengths/separators. Version 00 must be exactly 55
// chars; future versions may carry extra "-..." fields. Trailing
// spaces/CR/LF are tolerated (COBOL padding).
TraceParent parse_traceparent(const char *p, int len);

// Random lowercase hex id of n_bytes bytes (never all zero).
std::string random_hex(int n_bytes);

}  // namespace obs
