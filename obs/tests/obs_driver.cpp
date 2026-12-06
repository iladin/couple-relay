// obs_driver: tiny program that exercises the C API like the COBOL server
// would. Scenario in argv[1]; traceparent in $DRV_TP.
#include <cstdio>
#include <cstdlib>
#include <csignal>
#include <cstring>

#include "obs.h"

static void str(const char *k, const char *v) { obs_attr_str(k, v, (int)std::strlen(v)); }

int main(int argc, char **argv) {
  const char *sc = argc > 1 ? argv[1] : "basic";
  const char *tp = std::getenv("DRV_TP");
  obs_init();
  obs_request_begin(tp, tp ? (int)std::strlen(tp) : 0);
  str("mcp.method", "tools/call");
  str("mcp.tool", "post_message");
  str("relay.caller", "alice");
  // Must be dropped by the allowlist:
  str("relay.text", "SECRET-NOTE-BODY-12345");
  str("relay.mood", "tender");
  str("url.path", "/mcp/tok3nSECRET9876");
  obs_attr_int("relay.note_id", 42);
  obs_attr_int("relay.token", 7);
  obs_span_begin("relay.store.scan");
  obs_attr_int("relay.store.records", 17);
  obs_event("scan.done");
  obs_span_end();
  if (!std::strcmp(sc, "crash")) {
    obs_event("about.to.crash");
    std::raise(SIGSEGV);
  }
  if (!std::strcmp(sc, "error")) {
    const char *m = "write failed for /mcp/tok3nSECRET9876/x errno=28";
    obs_error("store.append_failed", m, (int)std::strlen(m));
    obs_attr_int("http.response.status_code", 500);
    obs_request_end(500, 1);
  } else {
    obs_attr_int("http.response.status_code", 200);
    obs_request_end(200, 0);
  }
  std::fprintf(stderr, "dropped=%ld enabled=%d\n", obs_dropped_attrs(), obs_enabled());
  obs_shutdown();
  return 0;
}
