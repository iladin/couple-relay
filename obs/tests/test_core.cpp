#include <gtest/gtest.h>

#include <cstring>

#include "core.h"

using namespace obs;

TEST(Allowlist, ExactKeysPass) {
  const char *ok[] = {"mcp.method", "mcp.tool", "mcp.protocol_version", "relay.caller",
                      "relay.note_id", "relay.box", "relay.result_count", "http.request.method",
                      "http.response.status_code", "http.route", "user_agent.original",
                      "relay.store.records", "relay.error.code"};
  for (auto k : ok) EXPECT_TRUE(key_allowed(k)) << k;
}

TEST(Allowlist, EverythingElseDropped) {
  const char *bad[] = {"", "relay.text", "relay.mood", "relay.wants", "relay.about", "relay.token",
                       "url.path", "http.url", "MCP.METHOD", "mcp.method ", "mcp.methodx", "mcp",
                       "relay.caller.token", "message", "note", "authorization"};
  for (auto k : bad) EXPECT_FALSE(key_allowed(k)) << "[" << k << "]";
}

TEST(CobolStrings, NamesStopAtNulAndTrimSpaces) {
  char padded[] = "mcp.method     ";
  EXPECT_EQ(name_from(padded), "mcp.method");
  char z[] = "mcp.tool\0garbage";
  EXPECT_EQ(name_from(z), "mcp.tool");
  EXPECT_EQ(name_from(nullptr), "");
}

TEST(CobolStrings, ValuesUseExplicitLengthNoNul) {
  const char buf[] = {'a', 'l', 'i', 'c', 'e', ' ', ' ', 'X', 'Y'};
  EXPECT_EQ(value_from(buf, 7), "alice");  // padding trimmed, XY not read
  EXPECT_EQ(value_from(buf, 0), "");
  EXPECT_EQ(value_from(buf, -3), "");
  EXPECT_EQ(value_from(nullptr, 5), "");
  std::string big(1000, 'z');
  EXPECT_EQ(value_from(big.data(), 1000).size(), 256u);
}

TEST(Scrub, McpTokenPathRedacted) {
  EXPECT_EQ(scrub_string("POST /mcp/AbC123-_x.y~z%20 HTTP/1.1"), "POST /mcp/[redacted] HTTP/1.1");
  EXPECT_EQ(scrub_string("a /mcp/tok1 b /mcp/tok2/rest"), "a /mcp/[redacted] b /mcp/[redacted]/rest");
  EXPECT_EQ(scrub_string("/mcp/"), "/mcp/");  // nothing token-like follows
  EXPECT_EQ(scrub_string("/mcpx/abc"), "/mcpx/abc");
  EXPECT_EQ(scrub_string("Authorization: Bearer abc.def-123"), "Authorization: Bearer [redacted]");
  EXPECT_EQ(scrub_string("plain text"), "plain text");
}

TEST(Scrub, NoTokenSurvives) {
  std::string out = scrub_string("err at /mcp/s3cr3tT0ken9 and /mcp/another");
  EXPECT_EQ(out.find("s3cr3t"), std::string::npos);
  EXPECT_EQ(out.find("another"), std::string::npos);
}

TEST(Scrub, LengthCapped) { EXPECT_EQ(scrub_string(std::string(5000, 'a'), 100).size(), 100u); }

TEST(DenyList, CaseInsensitiveExact) {
  for (auto k : {"token", "Token", "AUTHORIZATION", "password", "mood", "wants", "about", "text",
                 "body", "data", "cookie", "request", "user", "url", "query_string"})
    EXPECT_TRUE(key_denied(k)) << k;
  for (auto k : {"relay.caller", "mcp.method", "trace_id", "release", "level", "message"})
    EXPECT_FALSE(key_denied(k)) << k;
}

static const char *kGood = "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01";

TEST(Traceparent, Valid) {
  auto t = parse_traceparent(kGood, 55);
  ASSERT_TRUE(t.valid);
  EXPECT_STREQ(t.trace_id, "0af7651916cd43dd8448eb211c80319c");
  EXPECT_STREQ(t.span_id, "b7ad6b7169203331");
  EXPECT_EQ(t.flags, 1);
}

TEST(Traceparent, UnsampledFlag) {
  auto t = parse_traceparent("00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-00", 55);
  ASSERT_TRUE(t.valid);
  EXPECT_EQ(t.flags, 0);
}

TEST(Traceparent, TolerantOfCobolPaddingAndCrLf) {
  std::string p = std::string(kGood) + "         ";
  EXPECT_TRUE(parse_traceparent(p.data(), (int)p.size()).valid);
  std::string c = std::string(kGood) + "\r\n";
  EXPECT_TRUE(parse_traceparent(c.data(), (int)c.size()).valid);
}

TEST(Traceparent, MissingOrShort) {
  EXPECT_FALSE(parse_traceparent(nullptr, 55).valid);
  EXPECT_FALSE(parse_traceparent(kGood, 0).valid);
  EXPECT_FALSE(parse_traceparent(kGood, 54).valid);
  EXPECT_FALSE(parse_traceparent("", 0).valid);
}

TEST(Traceparent, Malformed) {
  const char *bad[] = {
      "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-0",    // 54: short flags
      "00_0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01",   // bad separator
      "00-0af7651916cd43dd8448eb211c80319c_b7ad6b7169203331-01",
      "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331_01",
      "00-0AF7651916CD43DD8448EB211C80319C-b7ad6b7169203331-01",   // uppercase
      "00-0af7651916cd43dd8448eb211c80319g-b7ad6b7169203331-01",   // non-hex
      "00-0af7651916cd43dd8448eb211c80319c-b7ad6b716920333z-01",
      "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-0g",
      "0-0af7651916cd43dd8448eb211c80319c0-b7ad6b7169203331-01",   // shifted
  };
  for (auto b : bad) EXPECT_FALSE(parse_traceparent(b, (int)std::strlen(b)).valid) << b;
}

TEST(Traceparent, AllZeroIds) {
  const char *a = "00-00000000000000000000000000000000-b7ad6b7169203331-01";
  const char *b = "00-0af7651916cd43dd8448eb211c80319c-0000000000000000-01";
  EXPECT_FALSE(parse_traceparent(a, 55).valid);
  EXPECT_FALSE(parse_traceparent(b, 55).valid);
}

TEST(Traceparent, WrongVersion) {
  // ff is forbidden by the spec.
  EXPECT_FALSE(parse_traceparent("ff-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01", 55).valid);
  // 00 with extra trailing fields is invalid.
  std::string ext = std::string(kGood) + "-extra";
  EXPECT_FALSE(parse_traceparent(ext.data(), (int)ext.size()).valid);
  // A future version may append "-..." fields and is parsed as version 00.
  std::string fut = "01-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01-what-the-future-holds";
  EXPECT_TRUE(parse_traceparent(fut.data(), (int)fut.size()).valid);
  // ...but not arbitrary junk glued on without a dash.
  std::string junk = "01-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01xyz";
  EXPECT_FALSE(parse_traceparent(junk.data(), (int)junk.size()).valid);
  // non-hex version
  EXPECT_FALSE(parse_traceparent("0x-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01", 55).valid);
}

TEST(RandomHex, LengthAndNonZero) {
  for (int i = 0; i < 100; ++i) {
    auto s = random_hex(16);
    EXPECT_EQ(s.size(), 32u);
    EXPECT_NE(s, std::string(32, '0'));
  }
  EXPECT_NE(random_hex(16), random_hex(16));
}
