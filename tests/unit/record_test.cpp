#include <gtest/gtest.h>

#include <regex>

#include "cobol_api.hpp"

using namespace cobol;

namespace {
const std::string kTs = "2026-12-05T19:14:45-08:00";
}

TEST(Record, RoundTripEveryField) {
  const std::string json = R"("message":"hi \"there\"","mood":"sad")";
  std::string rec;
  ASSERT_EQ(encode(42, "wife", "daniel", kTs, json, rec), 0);
  ASSERT_EQ(rec.size(), kRecLen);
  Decoded d = decode(rec);
  EXPECT_EQ(d.rc, 0);
  EXPECT_EQ(d.id, 42);
  EXPECT_EQ(d.from, pad("wife", 16));
  EXPECT_EQ(d.to, pad("daniel", 16));
  EXPECT_EQ(d.ts, kTs);
  EXPECT_EQ(d.jlen, static_cast<int>(json.size()));
  EXPECT_EQ(d.json, json);
}

TEST(Record, ByteLayoutMatchesRelayDat) {
  std::string rec;
  ASSERT_EQ(encode(1, "wife", "daniel", kTs, "\"message\":\"x\"", rec), 0);
  EXPECT_EQ(rec.substr(0, 8), "00000001");
  EXPECT_EQ(rec.substr(8, 16), "wife            ");
  EXPECT_EQ(rec.substr(24, 16), "daniel          ");
  EXPECT_EQ(rec.substr(40, 25), kTs);
  EXPECT_EQ(rec.substr(65, 5), "00013");
  EXPECT_EQ(rec.substr(70, 13), "\"message\":\"x\"");
  EXPECT_EQ(rec.substr(83), std::string(kRecLen - 83, ' '));
}

TEST(Record, IdZeroPaddingAndRange) {
  std::string rec;
  for (int id : {0, 7, 12345678, 99999999}) {
    ASSERT_EQ(encode(id, "a", "b", kTs, "\"m\":\"x\"", rec), 0) << id;
    char want[16];
    std::snprintf(want, sizeof want, "%08d", id);
    EXPECT_EQ(rec.substr(0, 8), want);
    EXPECT_EQ(decode(rec).id, id);
  }
  EXPECT_EQ(encode(100000000, "a", "b", kTs, "\"m\":\"x\"", rec), 2);
  EXPECT_EQ(rec, std::string(kRecLen, '~')) << "rec must stay untouched";
  EXPECT_EQ(encode(-1, "a", "b", kTs, "\"m\":\"x\"", rec), 2);
}

TEST(Record, MaxLengthJsonRoundTrips) {
  std::string json(4600, 'j');
  std::string rec;
  ASSERT_EQ(encode(9, "a", "b", kTs, json, rec), 0);
  EXPECT_EQ(rec.substr(65, 5), "04600");
  Decoded d = decode(rec);
  EXPECT_EQ(d.rc, 0);
  EXPECT_EQ(d.jlen, 4600);
  EXPECT_EQ(d.json, json);
}

TEST(Record, OverflowIsRejected) {
  std::string rec;
  EXPECT_EQ(encode(1, "a", "b", kTs, std::string(4601, 'j'), rec), 1);
  EXPECT_EQ(rec, std::string(kRecLen, '~')) << "rec must stay untouched";
}

TEST(Record, EmptyJsonEncodesButDoesNotDecodeAsValid) {
  std::string rec;
  ASSERT_EQ(encode(3, "a", "b", kTs, "", rec), 0);
  EXPECT_EQ(rec.substr(65, 5), "00000");
  Decoded d = decode(rec);
  EXPECT_EQ(d.rc, 2);  // id fine, length outside 1..4600
  EXPECT_EQ(d.id, 3);
}

TEST(Record, NamePaddingAndTruncationBoundary) {
  std::string rec;
  ASSERT_EQ(encode(1, "abcdefghijklmnop", "q", kTs, "\"m\":1", rec), 0);
  Decoded d = decode(rec);
  EXPECT_EQ(d.from, "abcdefghijklmnop");  // exactly 16, no separator
  EXPECT_EQ(d.to, pad("q", 16));
}

TEST(Record, DecodeRejectsGarbage) {
  std::string rec;
  ASSERT_EQ(encode(5, "a", "b", kTs, "\"m\":\"x\"", rec), 0);

  std::string badid = rec;
  badid[3] = 'x';
  EXPECT_EQ(decode(badid).rc, 1);

  std::string badlen = rec;
  badlen.replace(65, 5, "0x012");
  Decoded dl = decode(badlen);
  EXPECT_EQ(dl.rc, 2);
  EXPECT_EQ(dl.id, 5);

  std::string toolong = rec;
  toolong.replace(65, 5, "04601");
  EXPECT_EQ(decode(toolong).rc, 2);

  std::string zero = rec;
  zero.replace(65, 5, "00000");
  EXPECT_EQ(decode(zero).rc, 2);

  EXPECT_EQ(decode(std::string(20, ' ')).rc, 1);  // short, space-padded line
  EXPECT_EQ(decode("").rc, 1);
}

TEST(Record, TimestampFormatFromFixedClock) {
  // CURRENT-DATE = YYYYMMDDhhmmsscc+hhmm
  EXPECT_EQ(timestamp("2026120519144599-0800"), "2026-12-05T19:14:45-08:00");
  EXPECT_EQ(timestamp("2027010100000000+0530"), "2027-01-01T00:00:00+05:30");
  EXPECT_EQ(timestamp("2026063023595900+0000"), "2026-06-30T23:59:59+00:00");
}

TEST(Record, TimestampFromClockHasExpectedShape) {
  std::string ts = timestamp("");
  ASSERT_EQ(ts.size(), 25u);
  EXPECT_TRUE(std::regex_match(
      ts, std::regex(R"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:\d\d)")))
      << ts;
}

TEST(Record, NumberToText) {
  EXPECT_EQ(num_text(0), "0        ");
  EXPECT_EQ(num_text(7), "7        ");
  EXPECT_EQ(num_text(42), "42       ");
  EXPECT_EQ(num_text(123456789), "123456789");
}

TEST(Record, UnknownOpReportsError) { EXPECT_EQ(relrec_bad_op(), 9); }
