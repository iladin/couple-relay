// End-to-end tests: real driver process -> libobs -> HTTP/file -> capture
// harness (tests/capture_server.py). Asserts on what actually arrives.
#include <gtest/gtest.h>
#include <signal.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include <filesystem>
#include <fstream>
#include <map>
#include <sstream>
#include <string>
#include <vector>

namespace fs = std::filesystem;
using Env = std::map<std::string, std::string>;

static std::string slurp(const fs::path &p) {
  std::ifstream f(p, std::ios::binary);
  std::stringstream ss;
  ss << f.rdbuf();
  return ss.str();
}

struct Server {
  pid_t pid = -1;
  int port = 0;
  fs::path dir;
  explicit Server(const std::string &mode = "ok") {
    dir = fs::temp_directory_path() / ("obs-cap-" + std::to_string(getpid()) + "-" + std::to_string(counter++));
    fs::remove_all(dir);
    fs::create_directories(dir);
    int pfd[2];
    if (pipe(pfd) != 0) std::abort();
    pid = fork();
    if (pid == 0) {
      dup2(pfd[1], 1);
      close(pfd[0]);
      execlp("python3", "python3", "-I", SERVER_PATH, "--out", dir.c_str(), "--mode", mode.c_str(), (char *)nullptr);
      _exit(127);
    }
    close(pfd[1]);
    char buf[64] = {0};
    ssize_t n = read(pfd[0], buf, sizeof buf - 1);
    close(pfd[0]);
    if (n > 5 && !std::strncmp(buf, "PORT=", 5)) port = std::atoi(buf + 5);
  }
  ~Server() {
    if (pid > 0) { kill(pid, SIGTERM); waitpid(pid, nullptr, 0); }
    fs::remove_all(dir);
  }
  std::string url() const { return "http://127.0.0.1:" + std::to_string(port); }
  std::string all(const std::string &ext) const {
    std::vector<fs::path> v;
    for (auto &e : fs::directory_iterator(dir))
      if (e.path().extension() == ext) v.push_back(e.path());
    std::sort(v.begin(), v.end());
    std::string s;
    for (auto &p : v) s += slurp(p) + "\n";
    return s;
  }
  int count(const std::string &ext) const {
    int c = 0;
    for (auto &e : fs::directory_iterator(dir)) c += e.path().extension() == ext;
    return c;
  }
  static inline int counter = 0;
};

struct Result { int status; double ms; std::string err; };

static Result run(const std::string &exe, const std::vector<std::string> &args, const Env &env) {
  fs::path errf = fs::temp_directory_path() / ("obs-err-" + std::to_string(getpid()) + ".txt");
  auto t0 = std::chrono::steady_clock::now();
  pid_t pid = fork();
  if (pid == 0) {
    for (const char *v : {"SENTRY_DSN", "OTEL_EXPORTER_OTLP_ENDPOINT", "OTEL_EXPORTER_OTLP_TRACES_ENDPOINT",
                          "OBS_OTLP_FILE", "OTEL_SERVICE_NAME", "OTEL_RESOURCE_ATTRIBUTES", "OBS_OTLP_PROTOCOL",
                          "SENTRY_ENVIRONMENT", "OBS_RELEASE", "DRV_TP", "http_proxy", "https_proxy", "HTTP_PROXY",
                          "HTTPS_PROXY", "all_proxy", "ALL_PROXY"})
      unsetenv(v);
    setenv("NO_PROXY", "*", 1);
    for (auto &kv : env) setenv(kv.first.c_str(), kv.second.c_str(), 1);
    freopen(errf.c_str(), "w", stderr);
    freopen("/dev/null", "w", stdout);
    std::vector<char *> av{const_cast<char *>(exe.c_str())};
    for (auto &a : args) av.push_back(const_cast<char *>(a.c_str()));
    av.push_back(nullptr);
    execv(exe.c_str(), av.data());
    _exit(127);
  }
  int st = 0;
  waitpid(pid, &st, 0);
  auto t1 = std::chrono::steady_clock::now();
  Result r{WIFEXITED(st) ? WEXITSTATUS(st) : -1, std::chrono::duration<double, std::milli>(t1 - t0).count(), slurp(errf)};
  fs::remove(errf);
  return r;
}

static const char *kTP = "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01";
static const char *kTrace = "0af7651916cd43dd8448eb211c80319c";

static void expect_private(const std::string &s) {
  for (const char *bad : {"SECRET-NOTE-BODY", "tender", "tok3nSECRET9876", "relay.text", "relay.mood",
                          "relay.token", "url.path"})
    EXPECT_EQ(s.find(bad), std::string::npos) << "leaked: " << bad;
}

TEST(Capture, OtlpHttpJsonSpansArriveAndAreScrubbed) {
  Server srv;
  ASSERT_GT(srv.port, 0);
  Result r = run(DRIVER_PATH, {"basic"}, {{"OTEL_EXPORTER_OTLP_ENDPOINT", srv.url()}, {"OBS_OTLP_PROTOCOL", "http/json"},
                                        {"DRV_TP", kTP}, {"OBS_SENTRY_DB", srv.dir.string() + "/db"}});
  ASSERT_EQ(r.status, 0) << r.err;
  EXPECT_NE(r.err.find("dropped=4"), std::string::npos) << r.err;  // text, mood, url.path, token
  EXPECT_EQ(srv.count(".otlp"), 2);  // child span then server span, one POST each
  std::string b = srv.all(".otlp");
  EXPECT_NE(b.find("resourceSpans"), std::string::npos) << b;
  EXPECT_NE(b.find(std::string("\"traceId\":\"") + kTrace + "\""), std::string::npos) << b;
  EXPECT_NE(b.find("\"parentSpanId\":\"b7ad6b7169203331\""), std::string::npos) << b;
  for (const char *want : {"relay.request", "relay.store.scan", "mcp.method", "tools/call", "mcp.tool", "post_message",
                           "relay.caller", "alice", "relay.note_id", "relay.store.records",
                           "http.response.status_code", "scan.done", "couple-relay", "service.name"})
    EXPECT_NE(b.find(want), std::string::npos) << "missing " << want << "\n" << b;
  expect_private(b);
}

TEST(Capture, ServiceNameAndResourceAttributesFromEnv) {
  Server srv;
  Result r = run(DRIVER_PATH, {"basic"}, {{"OTEL_EXPORTER_OTLP_TRACES_ENDPOINT", srv.url() + "/v1/traces"},
                                        {"OBS_OTLP_PROTOCOL", "http/json"}, {"OTEL_SERVICE_NAME", "relay-staging"},
                                        {"OTEL_RESOURCE_ATTRIBUTES", "deployment.environment=home,host.role=nucbox"}});
  ASSERT_EQ(r.status, 0) << r.err;
  std::string b = srv.all(".otlp");
  EXPECT_NE(b.find("relay-staging"), std::string::npos) << b;
  EXPECT_NE(b.find("nucbox"), std::string::npos) << b;
  EXPECT_NE(b.find("deployment.environment"), std::string::npos) << b;
}

TEST(Capture, OtlpHttpProtobufDefault) {
  Server srv;
  Result r = run(DRIVER_PATH, {"basic"}, {{"OTEL_EXPORTER_OTLP_ENDPOINT", srv.url()}, {"DRV_TP", kTP}});
  ASSERT_EQ(r.status, 0) << r.err;
  EXPECT_EQ(srv.count(".otlp"), 2);
  std::string b = srv.all(".otlp");
  EXPECT_NE(b.find("relay.store.scan"), std::string::npos);  // strings are plain bytes in protobuf
  EXPECT_NE(b.find("alice"), std::string::npos);
  expect_private(b);
  EXPECT_NE(slurp(srv.dir / "0001.meta").find("protobuf"), std::string::npos);
}

TEST(Capture, MalformedTraceparentStartsFreshTrace) {
  Server srv;
  Result r = run(DRIVER_PATH, {"basic"}, {{"OTEL_EXPORTER_OTLP_ENDPOINT", srv.url()}, {"OBS_OTLP_PROTOCOL", "http/json"},
                                        {"DRV_TP", "00-00000000000000000000000000000000-b7ad6b7169203331-01"}});
  ASSERT_EQ(r.status, 0) << r.err;
  std::string b = srv.all(".otlp");
  EXPECT_NE(b.find("resourceSpans"), std::string::npos);
  EXPECT_EQ(b.find("\"traceId\":\"00000000000000000000000000000000\""), std::string::npos);
  EXPECT_EQ(b.find("b7ad6b7169203331"), std::string::npos);  // not adopted as parent
}

TEST(Capture, FileExporterWritesOtlpJsonLines) {
  fs::path f = fs::temp_directory_path() / ("obs-file-" + std::to_string(getpid()) + ".jsonl");
  fs::remove(f);
  Result r = run(DRIVER_PATH, {"basic"}, {{"OBS_OTLP_FILE", f.string()}, {"DRV_TP", kTP}});
  ASSERT_EQ(r.status, 0) << r.err;
  std::string b = slurp(f);
  fs::remove(f);
  ASSERT_FALSE(b.empty());
  EXPECT_EQ(b.front(), '{');
  EXPECT_NE(b.find("resourceSpans"), std::string::npos) << b;
  EXPECT_NE(b.find(kTrace), std::string::npos) << b;
  EXPECT_NE(b.find("relay.store.scan"), std::string::npos) << b;
  EXPECT_NE(b.find("alice"), std::string::npos) << b;
  expect_private(b);
}

TEST(Capture, SentryEventArrivesScrubbedAndCorrelated) {
  Server srv;
  Result r = run(DRIVER_PATH, {"error"},
              {{"SENTRY_DSN", "http://abcdef0123456789@127.0.0.1:" + std::to_string(srv.port) + "/1"},
               {"OTEL_EXPORTER_OTLP_ENDPOINT", srv.url()}, {"OBS_OTLP_PROTOCOL", "http/json"},
               {"DRV_TP", kTP}, {"OBS_RELEASE", "couple-relay@test123"}, {"SENTRY_ENVIRONMENT", "ci"},
               {"OBS_SENTRY_DB", srv.dir.string() + "/db"}});
  ASSERT_EQ(r.status, 0) << r.err;
  ASSERT_GE(srv.count(".sentry"), 1);
  std::string s = srv.all(".sentry");
  EXPECT_NE(s.find("store.append_failed"), std::string::npos) << s;
  EXPECT_NE(s.find(kTrace), std::string::npos) << "event must carry the trace id\n" << s;
  EXPECT_NE(s.find("/mcp/[redacted]"), std::string::npos) << s;
  EXPECT_NE(s.find("couple-relay@test123"), std::string::npos) << s;
  EXPECT_NE(s.find("\"environment\":\"ci\""), std::string::npos) << s;
  EXPECT_NE(s.find("scan.done"), std::string::npos) << "breadcrumb missing\n" << s;
  EXPECT_NE(s.find("alice"), std::string::npos) << "relay.caller tag expected";
  EXPECT_EQ(s.find("\"request\""), std::string::npos) << s;
  expect_private(s);
  // And the span got error status in OTLP, with the same trace id.
  std::string o = srv.all(".otlp");
  EXPECT_NE(o.find(kTrace), std::string::npos);
  EXPECT_NE(o.find("store.append_failed"), std::string::npos) << o;
  EXPECT_NE(o.find("\"code\":2"), std::string::npos) << "span status ERROR expected\n" << o;
  expect_private(o);
}

TEST(Capture, CrashHandlerRecordsAndSendsCrashEvent) {
  Server srv;
  Env e{{"SENTRY_DSN", "http://abcdef0123456789@127.0.0.1:" + std::to_string(srv.port) + "/1"},
        {"DRV_TP", kTP}, {"OBS_SENTRY_DB", srv.dir.string() + "/db"}};
  Result r = run(DRIVER_PATH, {"crash"}, e);
  EXPECT_NE(r.status, 0) << "driver should die from SIGSEGV";
  // inproc writes the crash envelope and either sends it at once or on the next start.
  if (srv.count(".sentry") == 0) {
    Result r2 = run(DRIVER_PATH, {"basic"}, e);
    ASSERT_EQ(r2.status, 0) << r2.err;
  }
  ASSERT_GE(srv.count(".sentry"), 1);
  std::string s = srv.all(".sentry");
  EXPECT_NE(s.find("SIGSEGV"), std::string::npos) << s;
  EXPECT_NE(s.find(kTrace), std::string::npos) << "crash must carry trace id\n" << s;
  expect_private(s);
}

TEST(Capture, NothingConfiguredSendsNothing) {
  Server srv;
  Result r = run(DRIVER_PATH, {"error"}, {});
  ASSERT_EQ(r.status, 0) << r.err;
  EXPECT_NE(r.err.find("enabled=0"), std::string::npos) << r.err;
  EXPECT_EQ(srv.count(".otlp") + srv.count(".sentry"), 0);
}

TEST(Capture, ConnectionRefusedDoesNotBlock) {
  Result r = run(DRIVER_PATH, {"basic"}, {{"OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:9"}});
  EXPECT_EQ(r.status, 0) << r.err;
  EXPECT_LT(r.ms, 1000) << "ms=" << r.ms;
}

TEST(Capture, BlackholeCollectorIsBoundedByTimeout) {
  Server srv("blackhole");
  Result r = run(DRIVER_PATH, {"basic"}, {{"OTEL_EXPORTER_OTLP_ENDPOINT", srv.url()}, {"OBS_OTLP_PROTOCOL", "http/json"}});
  EXPECT_EQ(r.status, 0) << r.err;
  // One timeout (250 ms) trips the circuit; later spans are not even sent.
  EXPECT_LT(r.ms, 900) << "ms=" << r.ms;
  std::printf("blackhole collector: driver finished in %.0f ms\n", r.ms);
}

#ifdef COBOL_EXAMPLE
TEST(Capture, CobolProgramToLibobsToOtlp) {
  if (!fs::exists(COBOL_EXAMPLE)) GTEST_SKIP() << "COBOL example not built (no gcobol)";
  Server srv;
  Result r = run(COBOL_EXAMPLE, {}, {{"OTEL_EXPORTER_OTLP_ENDPOINT", srv.url()}, {"OBS_OTLP_PROTOCOL", "http/json"}});
  ASSERT_EQ(r.status, 0) << r.err;
  std::string b = srv.all(".otlp");
  EXPECT_NE(b.find("0af7651916cd43dd8448eb211c80319c"), std::string::npos) << b;  // traceparent from COBOL
  EXPECT_NE(b.find("relay.store.scan"), std::string::npos) << b;
  EXPECT_NE(b.find("tools/call"), std::string::npos) << b;
  EXPECT_NE(b.find("alice"), std::string::npos) << b;
  EXPECT_NE(b.find("relay.result_count"), std::string::npos) << b;
  EXPECT_EQ(b.find("dont-leak"), std::string::npos) << b;
  EXPECT_EQ(b.find("relay.secret"), std::string::npos) << b;
}
#endif
