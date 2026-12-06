// backend_sentry.cpp - Sentry Native backend (inproc crash handler, no helper
// process). Every outgoing event passes through sn_scrub_event().
#include "backend.h"

#ifdef OBS_HAVE_SENTRY
#include <unistd.h>

#include <cstdlib>
#include <vector>

namespace obs {
namespace {

bool g_started = false;

struct KeyCollector {
  std::vector<std::string> keys;
};
int collect_key(const char *k, sentry_value_t, void *ud) {
  static_cast<KeyCollector *>(ud)->keys.emplace_back(k);
  return 0;
}

// Recursively scrub `v` in place. Strings are rewritten by the caller.
void scrub_value(sentry_value_t v) {
  sentry_value_type_t t = sentry_value_get_type(v);
  if (t == SENTRY_VALUE_TYPE_OBJECT) {
    KeyCollector kc;
    sentry_value_foreach_key_value(v, collect_key, &kc);
    for (const std::string &k : kc.keys) {
      if (key_denied(k)) {
        sentry_value_remove_by_key_n(v, k.data(), k.size());
        continue;
      }
      sentry_value_t child = sentry_value_get_by_key_owned_n(v, k.data(), k.size());
      sentry_value_type_t ct = sentry_value_get_type(child);
      if (ct == SENTRY_VALUE_TYPE_STRING) {
        const char *s = sentry_value_as_string(child);
        std::string in = s ? s : "";
        std::string out = scrub_string(in, 2048);
        if (out != in) sentry_value_set_by_key_n(v, k.data(), k.size(), sentry_value_new_string_n(out.data(), out.size()));
        sentry_value_decref(child);
      } else {
        scrub_value(child);
        sentry_value_decref(child);
      }
    }
  } else if (t == SENTRY_VALUE_TYPE_LIST) {
    size_t n = sentry_value_get_length(v);
    for (size_t i = 0; i < n; ++i) {
      sentry_value_t child = sentry_value_get_by_index(v, i);  // borrowed
      sentry_value_type_t ct = sentry_value_get_type(child);
      if (ct == SENTRY_VALUE_TYPE_STRING) {
        const char *s = sentry_value_as_string(child);
        std::string in = s ? s : "";
        std::string out = scrub_string(in, 2048);
        if (out != in) sentry_value_set_by_index(v, i, sentry_value_new_string_n(out.data(), out.size()));
      } else {
        scrub_value(child);
      }
    }
  }
}

sentry_value_t before_send(sentry_value_t event, sentry_hint_t *, void *) { return sn_scrub_event(event); }
sentry_value_t on_crash(const sentry_ucontext_t *, sentry_value_t event, sentry_hint_t *, void *) { return sn_scrub_event(event); }

}  // namespace

sentry_value_t sn_scrub_event(sentry_value_t event) {
  // Whole-subtree removals first: bodies, URLs, headers, user identity.
  static const char *const drop[] = {"request", "user", "server_name"};
  for (const char *k : drop) sentry_value_remove_by_key(event, k);
  scrub_value(event);
  return event;
}

bool sn_init(const Config &c) {
  sentry_options_t *o = sentry_options_new();
  sentry_options_set_dsn(o, c.sentry_dsn.c_str());
  sentry_options_set_release(o, c.release.c_str());
  if (!c.environment.empty()) sentry_options_set_environment(o, c.environment.c_str());
  std::string db = c.sentry_db.empty() ? "/tmp/couple-relay-sentry-" + std::to_string(getuid()) : c.sentry_db;
  sentry_options_set_database_path(o, db.c_str());
  sentry_options_set_auto_session_tracking(o, 0);
  sentry_options_set_shutdown_timeout(o, static_cast<uint64_t>(c.timeout_ms));
  sentry_options_set_max_breadcrumbs(o, 50);
  sentry_options_set_before_send(o, before_send, nullptr);
  sentry_options_set_on_crash(o, on_crash, nullptr);
  if (std::getenv("OBS_SENTRY_DEBUG")) sentry_options_set_debug(o, 1);
  g_started = sentry_init(o) == 0;
  return g_started;
}

void sn_set_trace(const std::string &trace_id, const std::string &span_id) {
  if (!g_started) return;
  sentry_value_t t = sentry_value_new_object();
  sentry_value_set_by_key(t, "type", sentry_value_new_string("trace"));
  sentry_value_set_by_key(t, "trace_id", sentry_value_new_string(trace_id.c_str()));
  sentry_value_set_by_key(t, "span_id", sentry_value_new_string(span_id.c_str()));
  sentry_set_context("trace", t);
  sentry_set_tag("trace_id", trace_id.c_str());
  sentry_set_tag("span_id", span_id.c_str());
}

void sn_tag(const std::string &k, const std::string &v) {
  if (!g_started) return;
  sentry_set_tag_n(k.data(), k.size(), v.data(), v.size());
}

void sn_crumb(const std::string &name) {
  if (!g_started) return;
  sentry_value_t b = sentry_value_new_breadcrumb("default", name.c_str());
  sentry_add_breadcrumb(b);
}

void sn_capture(const std::string &code, const std::string &msg) {
  if (!g_started) return;
  std::string m = code + ": " + msg;
  sentry_value_t ev = sentry_value_new_message_event(SENTRY_LEVEL_ERROR, "couple-relay", m.c_str());
  sentry_value_t fp = sentry_value_new_list();
  sentry_value_append(fp, sentry_value_new_string(code.c_str()));
  sentry_value_set_by_key(ev, "fingerprint", fp);
  sentry_value_t tags = sentry_value_new_object();
  sentry_value_set_by_key(tags, "relay.error.code", sentry_value_new_string(code.c_str()));
  sentry_value_set_by_key(ev, "tags", tags);
  sentry_capture_event(ev);
}

void sn_shutdown() {
  if (!g_started) return;
  sentry_close();
  g_started = false;
}

}  // namespace obs

#else  // !OBS_HAVE_SENTRY
namespace obs {
bool sn_init(const Config &) { return false; }
void sn_set_trace(const std::string &, const std::string &) {}
void sn_tag(const std::string &, const std::string &) {}
void sn_crumb(const std::string &) {}
void sn_capture(const std::string &, const std::string &) {}
void sn_shutdown() {}
}  // namespace obs
#endif
