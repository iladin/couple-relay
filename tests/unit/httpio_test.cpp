#include <gtest/gtest.h>
#include <unistd.h>

#include "cobol_api.hpp"

using cobol::Http;

namespace {
const std::string kHead200 =
    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n";

struct Pipe {
  int r = -1, w = -1;
  Pipe() {
    int fds[2];
    EXPECT_EQ(pipe(fds), 0);
    r = fds[0];
    w = fds[1];
  }
  void put(const std::string& s) {
    ASSERT_EQ(write(w, s.data(), s.size()), static_cast<ssize_t>(s.size()));
  }
  void close_w() {
    if (w >= 0) close(w);
    w = -1;
  }
  ~Pipe() {
    close_w();
    if (r >= 0) close(r);
  }
};
}  // namespace

TEST(HttpioResponse, FramingAndContentLength) {
  Http h;
  const std::string body = R"({"jsonrpc":"2.0","id":1,"result":{}})";
  std::string r = h.response("200 OK", "", body);
  EXPECT_EQ(r, kHead200 + "Content-Length: " + std::to_string(body.size()) +
                   "\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n" +
                   body);
}

TEST(HttpioResponse, ContentLengthEqualsBodyLengthForLargeBodies) {
  Http h;
  for (size_t n : {1u, 9u, 10u, 4096u, 4097u, 100000u, 300000u}) {
    std::string body(n, 'x');
    std::string r = h.response("200 OK", "", body);
    size_t sep = r.find("\r\n\r\n");
    ASSERT_NE(sep, std::string::npos);
    EXPECT_EQ(r.substr(sep + 4), body);
    EXPECT_NE(r.find("Content-Length: " + std::to_string(n) + "\r\n"),
              std::string::npos);
  }
}

TEST(HttpioResponse, EveryHeaderLineEndsInCrlfAndNoBareLf) {
  Http h;
  std::string r = h.response("200 OK", "", "{}");
  std::string head = r.substr(0, r.find("\r\n\r\n") + 2);
  for (size_t i = 0; i < head.size(); ++i)
    if (head[i] == '\n') {
      ASSERT_GT(i, 0u);
      EXPECT_EQ(head[i - 1], '\r') << "bare LF at " << i;
    }
}

TEST(HttpioResponse, Accepted202HasEmptyBody) {
  Http h;
  std::string r = h.response("202 Accepted", "", "");
  EXPECT_EQ(r,
            "HTTP/1.1 202 Accepted\r\nContent-Type: application/json\r\n"
            "Content-Length: 0\r\nCache-Control: no-store\r\n"
            "Connection: close\r\n\r\n");
}

TEST(HttpioResponse, ExtraHeaderGoesBeforeBlankLine) {
  Http h;
  std::string body = h.error_body("405 Method Not Allowed");
  std::string r = h.response("405 Method Not Allowed", "Allow: POST", body);
  EXPECT_NE(r.find("Connection: close\r\nAllow: POST\r\n\r\n{"),
            std::string::npos)
      << r;
  EXPECT_EQ(r.rfind("HTTP/1.1 405 Method Not Allowed\r\n", 0), 0u);
}

TEST(HttpioErrorBody, Plain413_404_405) {
  Http h;
  EXPECT_EQ(h.error_body("413 Payload Too Large"),
            R"({"error":"413 Payload Too Large"})");
  EXPECT_EQ(h.error_body("404 Not Found"), R"({"error":"404 Not Found"})");
  EXPECT_EQ(h.error_body("405 Method Not Allowed"),
            R"({"error":"405 Method Not Allowed"})");
}

TEST(HttpioErrorBody, FullErrorResponsesAreConsistent) {
  Http h;
  for (std::string st : {"404 Not Found", "413 Payload Too Large"}) {
    std::string body = h.error_body(st);
    std::string r = h.response(st, "", body);
    EXPECT_NE(r.find("Content-Length: " + std::to_string(body.size()) + "\r\n"),
              std::string::npos);
    EXPECT_EQ(r.substr(r.size() - body.size()), body);
  }
}

TEST(HttpioRead, LinesStripCrAndStopAtLf) {
  Pipe p;
  p.put("POST /mcp/x HTTP/1.1\r\nContent-Length: 2\r\n\r\nhi");
  Http h;
  bool eof = false;
  EXPECT_EQ(h.read_line(p.r, &eof), "POST /mcp/x HTTP/1.1");
  EXPECT_EQ(h.read_line(p.r, &eof), "Content-Length: 2");
  EXPECT_EQ(h.read_line(p.r, &eof), "");  // blank line ends the headers
  EXPECT_FALSE(eof);
  EXPECT_EQ(h.read_body(p.r, 2, &eof), "hi");
  EXPECT_FALSE(eof);
}

TEST(HttpioRead, LoneLfEndsLineToo) {
  Pipe p;
  p.put("a\nb\n");
  Http h;
  bool eof = false;
  EXPECT_EQ(h.read_line(p.r, &eof), "a");
  EXPECT_EQ(h.read_line(p.r, &eof), "b");
}

TEST(HttpioRead, EofSetsFlagAndReturnsPartialLine) {
  Pipe p;
  p.put("partial");
  p.close_w();
  Http h;
  bool eof = false;
  EXPECT_EQ(h.read_line(p.r, &eof), "partial");
  EXPECT_TRUE(eof);
}

TEST(HttpioRead, OverlongLineIsTruncatedTo8192) {
  Pipe p;
  std::string big(9000, 'q');
  // keep within the pipe buffer, then terminate
  p.put(big + "\n");
  Http h;
  bool eof = false;
  std::string l = h.read_line(p.r, &eof);
  EXPECT_EQ(l.size(), 8192u);
  EXPECT_EQ(l, big.substr(0, 8192));
  EXPECT_FALSE(eof);
}

TEST(HttpioRead, ShortBodyReadSetsEof) {
  Pipe p;
  p.put("abc");
  p.close_w();
  Http h;
  bool eof = false;
  EXPECT_EQ(h.read_body(p.r, 10, &eof), "abc");
  EXPECT_TRUE(eof);
}

TEST(HttpioRead, BodySkippedWhenAlreadyAtEof) {
  Pipe p;
  p.put("abc");
  Http h;
  bool eof = true;
  EXPECT_EQ(h.read_body(p.r, 3, &eof), "");
}

TEST(HttpioWrite, WritesEverythingIncludingChunkedLargeData) {
  Pipe p;
  Http h;
  std::string data(10000, 'a');
  for (size_t i = 0; i < data.size(); ++i) data[i] = 'a' + i % 26;
  h.write_all(p.w, data);
  p.close_w();
  std::string got;
  char buf[4096];
  ssize_t n;
  while ((n = read(p.r, buf, sizeof buf)) > 0) got.append(buf, n);
  EXPECT_EQ(got, data);
}

TEST(HttpioWrite, FailedWriteStopsWithoutLooping) {
  Http h;
  h.write_all(-1, "will fail");  // returns, does not hang
  SUCCEED();
}
