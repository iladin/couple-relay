// backend.h - internal interface between obs.cpp and the SDK backends.
#pragma once
#include <string>

#include "core.h"

#ifdef OBS_HAVE_SENTRY
#include <sentry.h>
#endif

namespace obs {

struct Config {
  std::string otlp_url;      // full traces URL (http://host:4318/v1/traces), "" if none
  std::string otlp_file;     // OBS_OTLP_FILE path, "" if none
  bool otlp_json = false;    // OBS_OTLP_PROTOCOL=http/json (default http/protobuf)
  int timeout_ms = 250;      // OBS_EXPORT_TIMEOUT_MS, capped at 250
  std::string service_name = "couple-relay";
  std::string resource_attrs;  // OTEL_RESOURCE_ATTRIBUTES
  std::string release;
  std::string environment;
  std::string sentry_dsn;
  std::string sentry_db;     // OBS_SENTRY_DB, where inproc keeps its run files
  bool otel_on() const { return !otlp_url.empty() || !otlp_file.empty(); }
  bool sentry_on() const { return !sentry_dsn.empty(); }
};

// ---- OpenTelemetry backend (backend_otel.cpp) -----------------------------
bool otel_init(const Config &c);
void otel_request_begin(const TraceParent &tp);
void otel_attr_str(const std::string &k, const std::string &v);
void otel_attr_int(const std::string &k, long long v);
void otel_span_begin(const std::string &name);
void otel_span_end();
void otel_event(const std::string &name);
void otel_error(const std::string &code, const std::string &msg);
void otel_request_end(int http_status, bool is_error);
bool otel_ids(std::string &trace_id, std::string &span_id);  // current span
void otel_shutdown();

// ---- Sentry backend (backend_sentry.cpp) ----------------------------------
bool sn_init(const Config &c);
void sn_set_trace(const std::string &trace_id, const std::string &span_id);
void sn_tag(const std::string &k, const std::string &v);
void sn_crumb(const std::string &name);
void sn_capture(const std::string &code, const std::string &msg);
void sn_shutdown();
#ifdef OBS_HAVE_SENTRY
// Scrub a Sentry event in place-ish; takes and returns ownership (before_send).
sentry_value_t sn_scrub_event(sentry_value_t event);
#endif

}  // namespace obs
