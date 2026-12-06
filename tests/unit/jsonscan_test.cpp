#include <gtest/gtest.h>

#include "cobol_api.hpp"

using cobol::scan;

TEST(Jsonscan, SimpleString) {
  auto r = scan(R"({"k":"hello"})", "\"k\"");
  EXPECT_TRUE(r.found);
  EXPECT_EQ(r.type, 'S');
  EXPECT_EQ(r.len, 5);
  EXPECT_EQ(r.val, "hello");
  EXPECT_EQ(r.start, 6);  // the opening quote
}

TEST(Jsonscan, Number) {
  auto r = scan(R"({"k":-12.5e3,"z":1})", "\"k\"");
  EXPECT_TRUE(r.found);
  EXPECT_EQ(r.type, 'R');
  EXPECT_EQ(r.val, "-12.5e3");
}

TEST(Jsonscan, TrueFalseNull) {
  EXPECT_EQ(scan(R"({"k":true})", "\"k\"").val, "true");
  EXPECT_EQ(scan(R"({"k":false})", "\"k\"").val, "false");
  auto n = scan(R"({"k":null})", "\"k\"");
  EXPECT_EQ(n.type, 'R');
  EXPECT_EQ(n.val, "null");
}

TEST(Jsonscan, RawTokenEndsAtSpaceOrBracket) {
  EXPECT_EQ(scan("{\"k\": 12 }", "\"k\"").val, "12");
  EXPECT_EQ(scan(R"([{"k":7}])", "\"k\"").val, "7");
  EXPECT_EQ(scan(R"({"a":[{"k":8]})", "\"k\"").val, "8");
}

TEST(Jsonscan, ObjectAndArrayReportStartOnly) {
  auto o = scan(R"({"k":{"x":1}})", "\"k\"");
  EXPECT_TRUE(o.found);
  EXPECT_EQ(o.type, 'O');
  EXPECT_EQ(o.start, 6);
  EXPECT_EQ(o.len, 0);
  EXPECT_FALSE(o.val_touched);
  auto a = scan(R"({"k": [1,2]})", "\"k\"");
  EXPECT_EQ(a.type, 'O');
  EXPECT_EQ(a.start, 7);
}

TEST(Jsonscan, WhitespaceVariants) {
  EXPECT_EQ(scan("{\"k\" : \"v\"}", "\"k\"").val, "v");
  EXPECT_EQ(scan("{\"k\"\t:\t\"v\"}", "\"k\"").val, "v");
  EXPECT_EQ(scan("{\"k\"\n:\n\"v\"}", "\"k\"").val, "v");
  EXPECT_EQ(scan("{\"k\"\r\n :\r\n  \"v\"}", "\"k\"").val, "v");
  EXPECT_EQ(scan("{\"k\"   :   42}", "\"k\"").val, "42");
}

TEST(Jsonscan, EscapedQuotesAndBackslashesStayEscaped) {
  auto r = scan(R"({"k":"a\"b\\c"})", "\"k\"");
  EXPECT_EQ(r.type, 'S');
  EXPECT_EQ(r.val, R"(a\"b\\c)");
  EXPECT_EQ(r.len, 7);
  // value ending in an escaped backslash must still terminate
  auto e = scan(R"({"k":"end\\","z":1})", "\"k\"");
  EXPECT_EQ(e.val, R"(end\\)");
  // unicode and newline escapes are passed through untouched
  EXPECT_EQ(scan(R"({"k":"\u00e9\n"})", "\"k\"").val, R"(\u00e9\n)");
}

TEST(Jsonscan, KeyLikeTextInsideValueDoesNotMatch) {
  // escaped quotes inside the value hide the inner "k" from the scan
  auto r = scan(R"({"m":"x \"k\": 1","k":7})", "\"k\"");
  EXPECT_TRUE(r.found);
  EXPECT_EQ(r.val, "7");
  // a raw "k": preceded by a backslash is ignored (escaped-quote rule)
  auto b = scan(R"({"m":"\"k": 5, "k": 9})", "\"k\"");
  EXPECT_EQ(b.val, "9");
  // no real key at all
  EXPECT_FALSE(scan(R"({"m":"x \"k\": 1"})", "\"k\"").found);
}

TEST(Jsonscan, KeyAtVeryEndOfBuffer) {
  auto a = scan(R"({"a":1,"k":)", "\"k\"");
  EXPECT_TRUE(a.found);
  EXPECT_EQ(a.type, 'X');
  EXPECT_EQ(a.len, 0);
  // key present but no colon before the end
  EXPECT_FALSE(scan(R"({"a":1,"k")", "\"k\"").found);
  // key text longer than what is left
  EXPECT_FALSE(scan(R"({"ke)", "\"key\"").found);
  // buffer exactly the key + colon + value
  auto c = scan(R"("k":5)", "\"k\"");
  EXPECT_TRUE(c.found);
  EXPECT_EQ(c.val, "5");
}

TEST(Jsonscan, TrailingWhitespaceAfterColon) {
  auto r = scan("{\"k\":   ", "\"k\"");
  EXPECT_TRUE(r.found);
  EXPECT_EQ(r.type, 'X');
}

TEST(Jsonscan, UnterminatedString) {
  auto r = scan(R"({"k":"abc)", "\"k\"");
  EXPECT_TRUE(r.found);
  EXPECT_EQ(r.type, 'X');
  EXPECT_EQ(r.len, 0);
  // trailing backslash runs past the end
  auto s = scan(R"({"k":"abc\)", "\"k\"");
  EXPECT_EQ(s.type, 'X');
}

TEST(Jsonscan, EmptyString) {
  auto r = scan(R"({"k":""})", "\"k\"");
  EXPECT_TRUE(r.found);
  EXPECT_EQ(r.type, 'S');
  EXPECT_EQ(r.len, 0);
  EXPECT_FALSE(r.val_touched);
}

TEST(Jsonscan, NotFound) {
  auto r = scan(R"({"a":1})", "\"k\"");
  EXPECT_FALSE(r.found);
  EXPECT_EQ(r.type, 'X');
  EXPECT_EQ(r.len, 0);
  EXPECT_EQ(r.start, 0);
  EXPECT_FALSE(scan("", "\"k\"").found);
}

TEST(Jsonscan, ValueOfExactly8000BytesIsCaptured) {
  std::string v(8000, 'a');
  auto r = scan("{\"k\":\"" + v + "\"}", "\"k\"");
  EXPECT_TRUE(r.found);
  EXPECT_EQ(r.type, 'S');
  EXPECT_EQ(r.len, 8000);
  EXPECT_EQ(r.val, v);
}

TEST(Jsonscan, ValueOf8001BytesIsReportedButNotCopied) {
  std::string v(8001, 'b');
  auto r = scan("{\"k\":\"" + v + "\"}", "\"k\"");
  EXPECT_TRUE(r.found);
  EXPECT_EQ(r.type, 'S');
  EXPECT_EQ(r.len, 8001);
  EXPECT_FALSE(r.val_touched);  // caller must check len before using val
}

TEST(Jsonscan, RawTokenLengthLimit) {
  std::string v(8000, '9');
  auto ok = scan("{\"k\":" + v + "}", "\"k\"");
  EXPECT_EQ(ok.type, 'R');
  EXPECT_EQ(ok.len, 8000);
  EXPECT_EQ(ok.val, v);
  auto big = scan("{\"k\":" + v + "9}", "\"k\"");
  EXPECT_EQ(big.len, 8001);
  EXPECT_FALSE(big.val_touched);
}

TEST(Jsonscan, NestedKeysNarrowedByScanFrom) {
  const std::string body =
      R"({"name":"outer","params":{"name":"inner","arguments":{"name":"deep"}}})";
  EXPECT_EQ(scan(body, "\"name\"").val, "outer");
  auto p = scan(body, "\"params\"");
  ASSERT_TRUE(p.found);
  EXPECT_EQ(p.type, 'O');
  auto n = scan(body, "\"name\"", p.start);
  EXPECT_EQ(n.val, "inner");
  auto a = scan(body, "\"arguments\"", p.start);
  ASSERT_TRUE(a.found);
  EXPECT_EQ(scan(body, "\"name\"", a.start).val, "deep");
}

TEST(Jsonscan, ScanFromPastKeyMissesIt) {
  const std::string body = R"({"k":1,"z":2})";
  EXPECT_TRUE(scan(body, "\"k\"", 1).found);
  EXPECT_FALSE(scan(body, "\"k\"", 3).found);
}

TEST(Jsonscan, DuplicateKeysFirstWins) {
  auto r = scan(R"({"k":"first","k":"second"})", "\"k\"");
  EXPECT_EQ(r.val, "first");
}

TEST(Jsonscan, KeyWithoutColonIsSkippedThenLaterKeyFound) {
  // "k" used as a string value first, real key afterwards
  auto r = scan(R"({"a":"k","k":3})", "\"k\"");
  EXPECT_TRUE(r.found);
  EXPECT_EQ(r.val, "3");
}

TEST(Jsonscan, FullBodyBufferSize) {
  // a 16384-byte body (the relay's limit) with the key at the very end
  std::string body = "{\"pad\":\"" + std::string(16384 - 8 - 2 - 10 - 2, 'x') +
                     "\",\"k\":1}";
  ASSERT_LE(body.size(), 16384u);
  auto r = scan(body, "\"k\"");
  EXPECT_TRUE(r.found);
  EXPECT_EQ(r.val, "1");
}

TEST(Jsonscan, StateDoesNotLeakBetweenCalls) {
  auto a = scan(R"({"k":"first"})", "\"k\"");
  auto b = scan(R"({"x":1})", "\"k\"");
  EXPECT_TRUE(a.found);
  EXPECT_FALSE(b.found);
  EXPECT_EQ(b.type, 'X');
  EXPECT_EQ(b.len, 0);
}
