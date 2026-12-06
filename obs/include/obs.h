/* obs.h - observability shim for couple-relay (COBOL-callable C API).
 *
 * Every parameter is a pointer, int or long long, so COBOL can call with
 *   CALL "obs_attr_str" USING BY REFERENCE key BY REFERENCE val BY VALUE len
 * Strings are NOT NUL terminated unless stated; explicit lengths are used
 * and the shim copies. Keys and names (obs_attr_*, obs_span_begin,
 * obs_event, obs_error code) may be NUL terminated OR space padded: the
 * shim stops at the first NUL and trims trailing spaces.
 *
 * With no telemetry configured every function returns immediately.
 *
 * RETURN VALUE: every obs_* function returns int 0 (they never fail). This is
 * deliberate: gcobol copies the C return value of a CALL into RETURN-CODE, so
 * a void function would leave garbage in RETURN-CODE and STOP RUN would exit
 * with a random status. Still, put MOVE 0 TO RETURN-CODE before STOP RUN.
 */
#ifndef OBS_H
#define OBS_H
#ifdef __cplusplus
extern "C" {
#endif

#if defined(__GNUC__)
#define OBS_API __attribute__((visibility("default")))
#else
#define OBS_API
#endif

/* Read env (OTEL_EXPORTER_OTLP_[TRACES_]ENDPOINT, OBS_OTLP_FILE, SENTRY_DSN,
 * OTEL_SERVICE_NAME, OTEL_RESOURCE_ATTRIBUTES, SENTRY_ENVIRONMENT,
 * OBS_RELEASE). No-op (enabled flag stays 0) if nothing is configured. */
OBS_API int  obs_init(void);

/* Start the server span. traceparent (W3C, 55 chars) may be NULL or len 0.
 * Malformed / all-zero / unsupported-version values are ignored and a new
 * trace is started. */
OBS_API int  obs_request_begin(const char *traceparent, int len);

/* Attributes: ONLY keys on the privacy allowlist are recorded; others are
 * dropped silently and counted (obs_dropped_attrs()). val is copied. */
OBS_API int  obs_attr_str(const char *key, const char *val, int len);
OBS_API int  obs_attr_int(const char *key, long long val);

/* Child spans (nest LIFO). Names are not allowlisted; use fixed literals. */
OBS_API int  obs_span_begin(const char *name);
OBS_API int  obs_span_end(void);

/* Breadcrumb / span event. Name should be a fixed literal. */
OBS_API int  obs_event(const char *name);

/* Unexpected condition: span status=error + Sentry event carrying trace id.
 * message is scrubbed of token-like /mcp/ paths before leaving the process. */
OBS_API int  obs_error(const char *code, const char *message, int len);

/* End the server span (and any open children). */
OBS_API int  obs_request_end(int http_status, int is_error);

/* Flush and release. Call before STOP RUN. */
OBS_API int  obs_shutdown(void);

/* Extras (not needed by COBOL). */
OBS_API int  obs_enabled(void);          /* 1 if any backend is active */
OBS_API long obs_dropped_attrs(void);    /* count of attributes rejected by allowlist */

#ifdef __cplusplus
}
#endif
#endif
