// obs.cpp - the C API. Every entry point starts with a cheap "enabled" test so
// that with no telemetry configured the shim costs a few nanoseconds.
#include "obs.h"

#include <dlfcn.h>

#include <atomic>
#include <cstdlib>
#include <cstring>

#include "backend.h"
#include "core.h"

#ifndef OBS_GIT_SHA
#define OBS_GIT_SHA "unknown"
#endif

namespace {
using namespace obs;

int g_on = 0;            // any backend active
bool g_otel = false;
bool g_sentry = false;
std::atomic<long> g_dropped{0};
std::string g_trace, g_span;  // current ids (used when OTel is off)
int g_depth = 0;              // open child spans
bool g_in_request = false;

const Backend *B = nullptr;

// Address inside THIS library for dladdr(). (&obs_init would not do: a
// non-PIE executable that calls obs_init gets a canonical PLT address for it
// and dladdr then names the executable, which is what gcobol produces.)
void anchor() {}

// Load libobs_backend.so from next to libobs.so (or $OBS_BACKEND_LIB).
const Backend *load_backend() {
  std::string path;
  if (const char *o = std::getenv("OBS_BACKEND_LIB")) path = o;
  else {
    Dl_info info;
    if (dladdr(reinterpret_cast<void *>(&anchor), &info) && info.dli_fname) {
      std::string me = info.dli_fname;
      size_t slash = me.rfind('/');
      path = (slash == std::string::npos ? std::string(".") : me.substr(0, slash)) + "/libobs_backend.so";
    } else {
      path = "libobs_backend.so";
    }
  }
  void *h = dlopen(path.c_str(), RTLD_NOW | RTLD_LOCAL);
  if (!h) h = dlopen("libobs_backend.so", RTLD_NOW | RTLD_LOCAL);
  if (!h) return nullptr;
  auto entry = reinterpret_cast<const Backend *(*)(int)>(dlsym(h, "obs_backend_entry"));
  return entry ? entry(kBackendAbi) : nullptr;
}

const char *env(const char *k) {
  const char *v = std::getenv(k);
  return (v && *v) ? v : nullptr;
}

std::string traces_url_from_env() {
  if (const char *t = env("OTEL_EXPORTER_OTLP_TRACES_ENDPOINT")) return t;
  if (const char *b = env("OTEL_EXPORTER_OTLP_ENDPOINT")) {
    std::string u = b;
    while (!u.empty() && u.back() == '/') u.pop_back();
    return u + "/v1/traces";
  }
  return {};
}
}  // namespace

extern "C" {

int obs_init(void) {
  if (g_on) return 0;
  // Cheap gate: four getenv calls, nothing else, when unconfigured.
  const char *file = env("OBS_OTLP_FILE");
  const char *dsn = env("SENTRY_DSN");
  Config c;
  c.otlp_url = file ? std::string() : traces_url_from_env();
  if (file) c.otlp_file = file;
  if (dsn) c.sentry_dsn = dsn;
  if (!c.otel_on() && !c.sentry_on()) return 0;
  B = load_backend();
  if (!B) return 0;  // backend library missing: stay disabled

  if (const char *v = env("OTEL_SERVICE_NAME")) c.service_name = v;
  if (const char *v = env("OTEL_RESOURCE_ATTRIBUTES")) c.resource_attrs = v;
  if (const char *v = env("OBS_OTLP_PROTOCOL")) c.otlp_json = std::strstr(v, "json") != nullptr;
  else if (const char *v2 = env("OTEL_EXPORTER_OTLP_PROTOCOL")) c.otlp_json = std::strstr(v2, "json") != nullptr;
  if (const char *v = env("OBS_EXPORT_TIMEOUT_MS")) {
    int ms = std::atoi(v);
    if (ms > 0 && ms < 250) c.timeout_ms = ms;  // never above 250
  }
  if (const char *v = env("OBS_RELEASE")) c.release = v;
  else c.release = std::string("couple-relay@") + OBS_GIT_SHA;
  if (const char *v = env("SENTRY_ENVIRONMENT")) c.environment = v;
  if (const char *v = env("OBS_SENTRY_DB")) c.sentry_db = v;

  g_otel = c.otel_on() && B->otel_init(c);
  g_sentry = c.sentry_on() && B->sn_init(c);
  g_on = (g_otel || g_sentry) ? 1 : 0;
  return 0;
}

int obs_request_begin(const char *traceparent, int len) {
  if (!g_on) return 0;
  TraceParent tp = parse_traceparent(traceparent, len);
  g_in_request = true;
  g_depth = 0;
  if (g_otel) {
    B->otel_request_begin(tp);
    if (!B->otel_ids(g_trace, g_span)) { g_trace.clear(); g_span.clear(); }
  }
  if (g_trace.empty()) {
    g_trace = tp.valid ? std::string(tp.trace_id) : random_hex(16);
    g_span = random_hex(8);
  }
  if (g_sentry) B->sn_set_trace(g_trace, g_span);
  return 0;
}

int obs_attr_str(const char *key, const char *val, int len) {
  if (!g_on) return 0;
  std::string k = name_from(key);
  if (!key_allowed(k)) { g_dropped.fetch_add(1, std::memory_order_relaxed); return 0; }
  std::string v = scrub_string(value_from(val, len), 256);
  if (g_otel) B->otel_attr_str(k, v);
  if (g_sentry) B->sn_tag(k, v);
  return 0;
}

int obs_attr_int(const char *key, long long val) {
  if (!g_on) return 0;
  std::string k = name_from(key);
  if (!key_allowed(k)) { g_dropped.fetch_add(1, std::memory_order_relaxed); return 0; }
  if (g_otel) B->otel_attr_int(k, val);
  if (g_sentry) B->sn_tag(k, std::to_string(val));
  return 0;
}

int obs_span_begin(const char *name) {
  if (!g_on) return 0;
  std::string n = scrub_string(name_from(name), 128);
  ++g_depth;
  if (g_otel) B->otel_span_begin(n);
  if (g_sentry) B->sn_crumb("span:" + n);
  return 0;
}

int obs_span_end(void) {
  if (!g_on || g_depth <= 0) return 0;
  --g_depth;
  if (g_otel) B->otel_span_end();
  return 0;
}

int obs_event(const char *name) {
  if (!g_on) return 0;
  std::string n = scrub_string(name_from(name), 128);
  if (g_otel) B->otel_event(n);
  if (g_sentry) B->sn_crumb(n);
  return 0;
}

int obs_error(const char *code, const char *message, int len) {
  if (!g_on) return 0;
  std::string c = scrub_string(name_from(code, 64), 64);
  std::string m = scrub_string(value_from(message, len, 512), 512);
  if (g_otel) B->otel_error(c, m);
  if (g_sentry) B->sn_capture(c, m);
  return 0;
}

int obs_request_end(int http_status, int is_error) {
  if (!g_on) return 0;
  while (g_depth > 0) { --g_depth; if (g_otel) B->otel_span_end(); }
  if (g_otel) B->otel_request_end(http_status, is_error != 0);
  g_in_request = false;
  return 0;
}

int obs_shutdown(void) {
  if (!g_on) return 0;
  if (g_in_request) obs_request_end(0, 0);
  if (g_otel) B->otel_shutdown();
  if (g_sentry) B->sn_shutdown();
  g_on = 0; g_otel = g_sentry = false;
  return 0;
}

int obs_enabled(void) { return g_on; }
long obs_dropped_attrs(void) { return g_dropped.load(std::memory_order_relaxed); }

}  // extern "C"
