// Verifies the before_send scrubber on real sentry_value_t trees.
#include <gtest/gtest.h>
#include <sentry.h>

#include <string>

#include "backend.h"

static std::string json(sentry_value_t v) {
  char *j = sentry_value_to_json(v);
  std::string s = j;
  sentry_free(j);
  return s;
}

TEST(SentryScrub, StripsBodiesTokensAndDenyListedKeys) {
  sentry_value_t ev = sentry_value_new_message_event(SENTRY_LEVEL_ERROR, "couple-relay",
                                                     "store failed at /mcp/tok3nSECRET9876/x");
  sentry_value_t req = sentry_value_new_object();
  sentry_value_set_by_key(req, "url", sentry_value_new_string("http://h/mcp/tok3nSECRET9876"));
  sentry_value_set_by_key(req, "data", sentry_value_new_string("{\"text\":\"SECRET-NOTE-BODY\"}"));
  sentry_value_set_by_key(ev, "request", req);
  sentry_value_t user = sentry_value_new_object();
  sentry_value_set_by_key(user, "ip_address", sentry_value_new_string("203.0.113.9"));
  sentry_value_set_by_key(ev, "user", user);
  sentry_value_set_by_key(ev, "server_name", sentry_value_new_string("my-home-box"));
  sentry_value_t extra = sentry_value_new_object();
  sentry_value_set_by_key(extra, "mood", sentry_value_new_string("wistful"));
  sentry_value_set_by_key(extra, "Authorization", sentry_value_new_string("Bearer abc123"));
  sentry_value_set_by_key(extra, "relay.caller", sentry_value_new_string("alice"));
  sentry_value_set_by_key(extra, "note", sentry_value_new_string("SECRET-NOTE-BODY"));
  sentry_value_set_by_key(extra, "nested", [] {
    sentry_value_t n = sentry_value_new_object();
    sentry_value_set_by_key(n, "wants", sentry_value_new_string("more"));
    sentry_value_set_by_key(n, "path", sentry_value_new_string("GET /mcp/zzTOKENzz HTTP/1.1"));
    return n;
  }());
  sentry_value_t list = sentry_value_new_list();
  sentry_value_append(list, sentry_value_new_string("open /mcp/listTOKEN1 failed"));
  sentry_value_append(list, [] {
    sentry_value_t o = sentry_value_new_object();
    sentry_value_set_by_key(o, "about", sentry_value_new_string("secret topic"));
    return o;
  }());
  sentry_value_set_by_key(extra, "crumbs", list);
  sentry_value_set_by_key(ev, "extra", extra);

  ev = obs::sn_scrub_event(ev);
  std::string j = json(ev);

  for (const char *bad : {"tok3nSECRET9876", "SECRET-NOTE-BODY", "203.0.113.9", "my-home-box", "wistful",
                          "Bearer abc123", "zzTOKENzz", "listTOKEN1", "secret topic", "\"more\"",
                          "\"request\"", "\"user\"", "\"mood\"", "\"wants\"", "\"about\"", "\"note\""})
    EXPECT_EQ(j.find(bad), std::string::npos) << bad << " leaked in " << j;
  // Useful data survives.
  EXPECT_NE(j.find("/mcp/[redacted]"), std::string::npos) << j;
  EXPECT_NE(j.find("\"relay.caller\":\"alice\""), std::string::npos) << j;
  EXPECT_NE(j.find("couple-relay"), std::string::npos);
  sentry_value_decref(ev);
}

TEST(SentryScrub, LeavesTraceContextAlone) {
  sentry_value_t ev = sentry_value_new_event();
  sentry_value_t ctx = sentry_value_new_object();
  sentry_value_t tr = sentry_value_new_object();
  sentry_value_set_by_key(tr, "trace_id", sentry_value_new_string("0af7651916cd43dd8448eb211c80319c"));
  sentry_value_set_by_key(tr, "span_id", sentry_value_new_string("b7ad6b7169203331"));
  sentry_value_set_by_key(ctx, "trace", tr);
  sentry_value_set_by_key(ev, "contexts", ctx);
  ev = obs::sn_scrub_event(ev);
  std::string j = json(ev);
  EXPECT_NE(j.find("0af7651916cd43dd8448eb211c80319c"), std::string::npos);
  EXPECT_NE(j.find("b7ad6b7169203331"), std::string::npos);
  sentry_value_decref(ev);
}
