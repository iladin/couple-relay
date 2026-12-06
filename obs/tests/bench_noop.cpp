// Micro-benchmark: per-request cost of the shim when telemetry is unconfigured.
// Usage: bench_noop [iterations]   (prints microseconds per request)
#include <chrono>
#include <initializer_list>
#include <cstdio>
#include <cstdlib>

#include "obs.h"

int main(int argc, char **argv) {
  int n = argc > 1 ? std::atoi(argv[1]) : 200000;
  for (const char *v : {"SENTRY_DSN", "OTEL_EXPORTER_OTLP_ENDPOINT", "OTEL_EXPORTER_OTLP_TRACES_ENDPOINT", "OBS_OTLP_FILE"})
    unsetenv(v);
  auto t0 = std::chrono::steady_clock::now();
  obs_init();
  auto ti = std::chrono::steady_clock::now();
  for (int i = 0; i < n; ++i) {
    obs_request_begin("00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01", 55);
    obs_attr_str("mcp.method", "tools/call", 10);
    obs_attr_str("relay.caller", "alice", 5);
    obs_attr_int("relay.note_id", i);
    obs_span_begin("relay.store.scan");
    obs_attr_int("relay.store.records", 17);
    obs_span_end();
    obs_event("done");
    obs_request_end(200, 0);
  }
  auto t1 = std::chrono::steady_clock::now();
  obs_shutdown();
  auto us = [](auto a, auto b) { return std::chrono::duration<double, std::micro>(b - a).count(); };
  std::printf("obs_init: %.3f us; per request (9 calls): %.4f us over %d iterations\n", us(t0, ti),
              us(ti, t1) / n, n);
  return 0;
}
