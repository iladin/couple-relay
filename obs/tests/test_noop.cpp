// With nothing configured every call must return immediately, and the whole
// per-request sequence must cost < 50 microseconds.
#include <gtest/gtest.h>

#include <chrono>
#include <initializer_list>
#include <cstdlib>
#include <cstring>

#include "obs.h"

static void one_request() {
  static const char *tp = "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01";
  obs_request_begin(tp, 55);
  obs_attr_str("mcp.method", "tools/call", 10);
  obs_attr_str("mcp.tool", "post_message", 12);
  obs_attr_str("relay.caller", "alice", 5);
  obs_attr_int("relay.note_id", 42);
  obs_span_begin("relay.store.scan");
  obs_attr_int("relay.store.records", 17);
  obs_span_end();
  obs_span_begin("relay.store.append");
  obs_span_end();
  obs_event("done");
  obs_attr_int("http.response.status_code", 200);
  obs_request_end(200, 0);
}

TEST(Noop, NothingConfiguredMeansDisabled) {
  obs_init();
  EXPECT_EQ(obs_enabled(), 0);
  one_request();
  obs_error("x", "y", 1);
  obs_shutdown();
  EXPECT_EQ(obs_dropped_attrs(), 0);  // not even counting
}

TEST(Noop, UnderFiftyMicrosecondsPerRequest) {
  obs_init();
  const int N = 20000;
  auto t0 = std::chrono::steady_clock::now();
  for (int i = 0; i < N; ++i) one_request();
  auto t1 = std::chrono::steady_clock::now();
  double us = std::chrono::duration<double, std::micro>(t1 - t0).count() / N;
  std::printf("no-op per request: %.4f us\n", us);
  EXPECT_LT(us, 50.0);
  // Including init + shutdown (the real per-process cost):
  t0 = std::chrono::steady_clock::now();
  obs_init();
  one_request();
  obs_shutdown();
  t1 = std::chrono::steady_clock::now();
  double total = std::chrono::duration<double, std::micro>(t1 - t0).count();
  std::printf("no-op init+request+shutdown: %.2f us\n", total);
  EXPECT_LT(total, 50.0);
}

int main(int argc, char **argv) {
  for (const char *v : {"SENTRY_DSN", "OTEL_EXPORTER_OTLP_ENDPOINT", "OTEL_EXPORTER_OTLP_TRACES_ENDPOINT",
                        "OBS_OTLP_FILE"})
    unsetenv(v);
  ::testing::InitGoogleTest(&argc, argv);
  return RUN_ALL_TESTS();
}
