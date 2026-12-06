// backend_otel.cpp - OpenTelemetry tracing backend.
// SimpleSpanProcessor + OTLP/HTTP exporter (or OTLP file exporter): one export
// per ended span, synchronous, bounded by a short timeout.
#include "backend.h"

#ifdef OBS_HAVE_OTEL
#include <chrono>
#include <map>
#include <memory>
#include <vector>

#include "opentelemetry/exporters/otlp/otlp_file_exporter_factory.h"
#include "opentelemetry/exporters/otlp/otlp_file_exporter_options.h"
#include "opentelemetry/exporters/otlp/otlp_http_exporter_factory.h"
#include "opentelemetry/exporters/otlp/otlp_http_exporter_options.h"
#include "opentelemetry/sdk/common/exporter_utils.h"
#include "opentelemetry/sdk/resource/resource.h"
#include "opentelemetry/sdk/trace/exporter.h"
#include "opentelemetry/sdk/trace/simple_processor_factory.h"
#include "opentelemetry/sdk/trace/tracer_provider.h"
#include "opentelemetry/sdk/trace/tracer_provider_factory.h"
#include "opentelemetry/trace/span.h"
#include "opentelemetry/trace/span_context.h"
#include "opentelemetry/trace/tracer.h"

namespace trace_api = opentelemetry::trace;
namespace trace_sdk = opentelemetry::sdk::trace;
namespace otlp = opentelemetry::exporter::otlp;
namespace nostd = opentelemetry::nostd;

namespace obs {
namespace {

std::shared_ptr<trace_sdk::TracerProvider> g_provider;
nostd::shared_ptr<trace_api::Tracer> g_tracer;
std::vector<nostd::shared_ptr<trace_api::Span>> g_stack;  // [0] = server span

nostd::string_view sv(const std::string &s) { return nostd::string_view(s.data(), s.size()); }

std::string toks(const std::string &s, size_t &pos, char sep) {
  size_t e = s.find(sep, pos);
  std::string r = s.substr(pos, e == std::string::npos ? std::string::npos : e - pos);
  pos = (e == std::string::npos) ? s.size() : e + 1;
  return r;
}

void parse_resource_attrs(const std::string &raw, std::map<std::string, std::string> &out) {
  size_t pos = 0;
  while (pos < raw.size()) {
    std::string kv = toks(raw, pos, ',');
    size_t eq = kv.find('=');
    if (eq == std::string::npos || eq == 0) continue;
    out[kv.substr(0, eq)] = kv.substr(eq + 1);
  }
}

// Circuit breaker: the first failed or timed-out export disables further
// exports in this process, so a dead collector costs at most ONE timeout
// (<= 250 ms) per request instead of one per span.
class TrippingExporter : public trace_sdk::SpanExporter {
 public:
  explicit TrippingExporter(std::unique_ptr<trace_sdk::SpanExporter> in) : in_(std::move(in)) {}
  std::unique_ptr<trace_sdk::Recordable> MakeRecordable() noexcept override { return in_->MakeRecordable(); }
  opentelemetry::sdk::common::ExportResult Export(
      const nostd::span<std::unique_ptr<trace_sdk::Recordable>> &spans) noexcept override {
    if (tripped_) return opentelemetry::sdk::common::ExportResult::kFailure;
    auto r = in_->Export(spans);
    if (r != opentelemetry::sdk::common::ExportResult::kSuccess) tripped_ = true;
    return r;
  }
  bool ForceFlush(std::chrono::microseconds t) noexcept override { return tripped_ ? true : in_->ForceFlush(t); }
  bool Shutdown(std::chrono::microseconds t) noexcept override {
    return in_->Shutdown(tripped_ ? std::chrono::microseconds(10000) : t);
  }

 private:
  std::unique_ptr<trace_sdk::SpanExporter> in_;
  bool tripped_ = false;
};

}  // namespace

bool otel_init(const Config &c) {
  try {
    std::unique_ptr<trace_sdk::SpanExporter> exporter;
    if (!c.otlp_file.empty()) {
      otlp::OtlpFileExporterOptions fo;
      otlp::OtlpFileClientFileSystemOptions fs;
      fs.file_pattern = c.otlp_file;
      fs.flush_count = 1;
      fs.flush_interval = std::chrono::microseconds(1000);
      fs.file_size = 1024ULL * 1024 * 1024;
      fs.rotate_size = 1;
      fo.backend_options = fs;
      exporter = otlp::OtlpFileExporterFactory::Create(fo);
    } else {
      otlp::OtlpHttpExporterOptions ho;
      ho.url = c.otlp_url;
      ho.content_type = c.otlp_json ? otlp::HttpRequestContentType::kJson
                                    : otlp::HttpRequestContentType::kBinary;
      ho.use_json_name = true;
      ho.timeout = std::chrono::milliseconds(c.timeout_ms);
      ho.retry_policy_max_attempts = 1;  // never retry: do not delay the response
      exporter = std::make_unique<TrippingExporter>(otlp::OtlpHttpExporterFactory::Create(ho));
    }
    auto processor = trace_sdk::SimpleSpanProcessorFactory::Create(std::move(exporter));

    std::map<std::string, std::string> ra;
    parse_resource_attrs(c.resource_attrs, ra);
    if (!ra.count("service.name") || c.service_name != "couple-relay") ra["service.name"] = c.service_name;
    ra["service.version"] = c.release;
    if (!c.environment.empty() && !ra.count("deployment.environment.name"))
      ra["deployment.environment.name"] = c.environment;
    opentelemetry::sdk::resource::ResourceAttributes attrs;
    for (auto &kv : ra) attrs.SetAttribute(kv.first, kv.second);
    auto resource = opentelemetry::sdk::resource::Resource::Create(attrs);

    auto prov = trace_sdk::TracerProviderFactory::Create(std::move(processor), resource);
    g_provider = std::shared_ptr<trace_sdk::TracerProvider>(std::move(prov));
    g_tracer = g_provider->GetTracer("couple-relay", c.release);
    return true;
  } catch (...) {
    return false;
  }
}

void otel_request_begin(const TraceParent &tp) {
  if (!g_tracer) return;
  g_stack.clear();
  trace_api::StartSpanOptions o;
  o.kind = trace_api::SpanKind::kServer;
  if (tp.valid) {
    uint8_t tb[16], sb[8];
    auto hv = [](char ch) { return ch <= '9' ? ch - '0' : ch - 'a' + 10; };
    for (int i = 0; i < 16; ++i) tb[i] = static_cast<uint8_t>(hv(tp.trace_id[2 * i]) * 16 + hv(tp.trace_id[2 * i + 1]));
    for (int i = 0; i < 8; ++i) sb[i] = static_cast<uint8_t>(hv(tp.span_id[2 * i]) * 16 + hv(tp.span_id[2 * i + 1]));
    o.parent = trace_api::SpanContext(trace_api::TraceId(tb), trace_api::SpanId(sb),
                                      trace_api::TraceFlags(tp.flags), true);
  }
  g_stack.push_back(g_tracer->StartSpan("relay.request", o));
}

void otel_attr_str(const std::string &k, const std::string &v) {
  if (g_stack.empty()) return;
  g_stack.back()->SetAttribute(sv(k), sv(v));
}
void otel_attr_int(const std::string &k, long long v) {
  if (g_stack.empty()) return;
  g_stack.back()->SetAttribute(sv(k), static_cast<int64_t>(v));
}

void otel_span_begin(const std::string &name) {
  if (g_stack.empty()) return;
  trace_api::StartSpanOptions o;
  o.parent = g_stack.back()->GetContext();
  g_stack.push_back(g_tracer->StartSpan(sv(name), o));
}

void otel_span_end() {
  if (g_stack.size() <= 1) return;
  g_stack.back()->End();
  g_stack.pop_back();
}

void otel_event(const std::string &name) {
  if (g_stack.empty()) return;
  g_stack.back()->AddEvent(sv(name));
}

void otel_error(const std::string &code, const std::string &msg) {
  if (g_stack.empty()) return;
  auto &sp = g_stack.back();
  sp->AddEvent("exception", {{"exception.type", sv(code)}, {"exception.message", sv(msg)}});
  sp->SetAttribute("relay.error.code", sv(code));
  sp->SetStatus(trace_api::StatusCode::kError, sv(code));
  if (g_stack.size() > 1) g_stack.front()->SetStatus(trace_api::StatusCode::kError, sv(code));
}

void otel_request_end(int http_status, bool is_error) {
  if (g_stack.empty()) return;
  auto &root = g_stack.front();
  if (http_status > 0) root->SetAttribute("http.response.status_code", static_cast<int64_t>(http_status));
  if (is_error || http_status >= 500) root->SetStatus(trace_api::StatusCode::kError);
  while (g_stack.size() > 1) otel_span_end();
  root->End();
  g_stack.clear();
}

bool otel_ids(std::string &trace_id, std::string &span_id) {
  if (g_stack.empty()) return false;
  auto ctx = g_stack.back()->GetContext();
  char t[32], s[16];
  ctx.trace_id().ToLowerBase16(t);
  ctx.span_id().ToLowerBase16(s);
  trace_id.assign(t, 32);
  span_id.assign(s, 16);
  return true;
}

void otel_shutdown() {
  if (g_provider) {
    g_provider->ForceFlush(std::chrono::milliseconds(200));
    g_provider->Shutdown(std::chrono::milliseconds(200));
  }
  g_stack.clear();
  g_tracer = nullptr;
  g_provider.reset();
}

}  // namespace obs

#else  // !OBS_HAVE_OTEL
namespace obs {
bool otel_init(const Config &) { return false; }
void otel_request_begin(const TraceParent &) {}
void otel_attr_str(const std::string &, const std::string &) {}
void otel_attr_int(const std::string &, long long) {}
void otel_span_begin(const std::string &) {}
void otel_span_end() {}
void otel_event(const std::string &) {}
void otel_error(const std::string &, const std::string &) {}
void otel_request_end(int, bool) {}
bool otel_ids(std::string &, std::string &) { return false; }
void otel_shutdown() {}
}  // namespace obs
#endif
