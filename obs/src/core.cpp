#include "core.h"

#include <cstdint>
#include <cstring>
#include <random>

namespace obs {

std::string name_from(const char *p, size_t max_len) {
  if (!p) return {};
  size_t n = 0;
  while (n < max_len && p[n] != '\0') ++n;
  while (n > 0 && p[n - 1] == ' ') --n;
  return std::string(p, n);
}

std::string value_from(const char *p, int len, size_t max_len) {
  if (!p || len <= 0) return {};
  size_t n = static_cast<size_t>(len);
  if (n > max_len) n = max_len;
  // COBOL fields are space padded; a stray NUL ends the value too.
  const void *z = std::memchr(p, '\0', n);
  if (z) n = static_cast<const char *>(z) - p;
  while (n > 0 && p[n - 1] == ' ') --n;
  return std::string(p, n);
}

static const char *const kAllow[] = {
    "mcp.method",          "mcp.tool",           "mcp.protocol_version",
    "relay.caller",        "relay.note_id",      "relay.box",
    "relay.result_count",  "http.request.method", "http.response.status_code",
    "http.route",          "user_agent.original", "relay.store.records",
    "relay.error.code",
};

bool key_allowed(std::string_view key) {
  for (const char *k : kAllow)
    if (key == k) return true;
  return false;
}

static bool ieq(std::string_view a, const char *b) {
  size_t n = std::strlen(b);
  if (a.size() != n) return false;
  for (size_t i = 0; i < n; ++i) {
    char c = a[i];
    if (c >= 'A' && c <= 'Z') c = static_cast<char>(c + 32);
    if (c != b[i]) return false;
  }
  return true;
}

static const char *const kDeny[] = {
    "token",   "access_token", "auth_token",  "authorization", "cookie",
    "cookies", "set-cookie",   "password",    "passwd",        "secret",
    "api_key", "apikey",       "x-api-key",   "mood",          "wants",
    "about",   "text",         "note",        "body",          "data",
    "content", "query_string", "url",         "request",       "user",
    "headers", "env",          "x-sentry-auth", "bearer",
};

bool key_denied(std::string_view key) {
  for (const char *k : kDeny)
    if (ieq(key, k)) return true;
  return false;
}

static bool token_char(char c) {
  return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
         (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' ||
         c == '~' || c == '%' || c == '=' || c == '+';
}

std::string scrub_string(std::string_view s, size_t max_len) {
  std::string out;
  out.reserve(s.size());
  size_t i = 0;
  while (i < s.size()) {
    if (s.compare(i, 5, "/mcp/") == 0 && i + 5 < s.size() && token_char(s[i + 5])) {
      out += "/mcp/[redacted]";
      i += 5;
      while (i < s.size() && token_char(s[i])) ++i;
      continue;
    }
    if (s.compare(i, 7, "Bearer ") == 0 && i + 7 < s.size() && token_char(s[i + 7])) {
      out += "Bearer [redacted]";
      i += 7;
      while (i < s.size() && token_char(s[i])) ++i;
      continue;
    }
    out += s[i++];
  }
  if (out.size() > max_len) out.resize(max_len);
  return out;
}

static bool is_lower_hex(const char *p, size_t n) {
  for (size_t i = 0; i < n; ++i) {
    char c = p[i];
    if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return false;
  }
  return true;
}
static bool all_zero(const char *p, size_t n) {
  for (size_t i = 0; i < n; ++i)
    if (p[i] != '0') return false;
  return true;
}
static int hexval(char c) { return c <= '9' ? c - '0' : c - 'a' + 10; }

TraceParent parse_traceparent(const char *p, int len) {
  TraceParent r;
  if (!p || len < 55) return r;
  size_t n = static_cast<size_t>(len);
  if (n > 512) return r;
  while (n > 55 && (p[n - 1] == ' ' || p[n - 1] == '\r' || p[n - 1] == '\n' || p[n - 1] == '\0')) --n;
  if (n < 55) return r;
  if (!is_lower_hex(p, 2)) return r;
  if (p[0] == 'f' && p[1] == 'f') return r;  // forbidden version
  if (p[2] != '-' || p[35] != '-' || p[52] != '-') return r;
  if (!is_lower_hex(p + 3, 32) || !is_lower_hex(p + 36, 16) || !is_lower_hex(p + 53, 2)) return r;
  if (all_zero(p + 3, 32) || all_zero(p + 36, 16)) return r;
  if (p[0] == '0' && p[1] == '0') {
    if (n != 55) return r;  // version 00 has exactly four fields
  } else if (n > 55 && p[55] != '-') {
    return r;
  }
  std::memcpy(r.trace_id, p + 3, 32);
  std::memcpy(r.span_id, p + 36, 16);
  r.flags = static_cast<unsigned char>(hexval(p[53]) * 16 + hexval(p[54]));
  r.valid = true;
  return r;
}

std::string random_hex(int n_bytes) {
  static const char *d = "0123456789abcdef";
  static thread_local std::mt19937_64 rng{std::random_device{}() ^
                                          (static_cast<uint64_t>(std::random_device{}()) << 32)};
  std::string s;
  for (;;) {
    s.clear();
    bool nz = false;
    for (int i = 0; i < n_bytes; ++i) {
      unsigned v = static_cast<unsigned>(rng() & 0xff);
      if (v) nz = true;
      s += d[v >> 4];
      s += d[v & 15];
    }
    if (nz) return s;
  }
}

}  // namespace obs
