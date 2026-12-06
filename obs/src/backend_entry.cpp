// backend_entry.cpp - the single exported symbol of libobs_backend.so.
#include "backend.h"

extern "C" __attribute__((visibility("default"))) const obs::Backend *obs_backend_entry(int abi) {
  static const obs::Backend table = {
      obs::otel_init,        obs::otel_request_begin, obs::otel_attr_str, obs::otel_attr_int,
      obs::otel_span_begin,  obs::otel_span_end,      obs::otel_event,    obs::otel_error,
      obs::otel_request_end, obs::otel_ids,           obs::otel_shutdown, obs::sn_init,
      obs::sn_set_trace,     obs::sn_tag,             obs::sn_crumb,      obs::sn_capture,
      obs::sn_shutdown};
  return abi == obs::kBackendAbi ? &table : nullptr;
}
