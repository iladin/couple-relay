# syntax=docker/dockerfile:1
# couple-relay container image. Two stages: build with gcobol, run on a slim base.
# Build:  docker build --build-arg VERSION=0.1.0 -t couple-relay .            (with the obs shim)
#         docker build --build-arg VERSION=0.1.0 --build-arg OBS=0 -t couple-relay:lean .

ARG UBUNTU_TAG=26.04

# ---------------------------------------------------------------- build stage
# OBS=1 (default) builds the relay with the observability shim (obs/: libobs.so
# and libobs_backend.so, OpenTelemetry + Sentry). OBS=0 builds the lean image
# without it. The shim stays inert unless OTEL_* / SENTRY_* variables are set.
FROM ubuntu:${UBUNTU_TAG} AS build
ARG OBS=1
ARG VERSION=dev
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends gcobol-16 make ca-certificates \
 && if [ "$OBS" = 1 ]; then \
      apt-get install -y -qq --no-install-recommends cmake g++ git pkg-config \
        libcurl4-openssl-dev libssl-dev libprotobuf-dev protobuf-compiler; \
    fi \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY Makefile ./
COPY scripts/version.sh ./scripts/
COPY src/ ./src/
COPY obs/ ./obs/
# The build context has no .git (docs/PACKAGING.md), so VERSION is passed in.
# OBS_JOBS=2 keeps the OpenTelemetry/Sentry compile within a small builder's memory.
# hadolint ignore=DL4006
RUN if [ "$OBS" = 1 ]; then make OBS=1 COBOL=gcobol-16 VERSION="$VERSION" OBS_JOBS=2; \
    else make COBOL=gcobol-16 VERSION="$VERSION"; fi \
 && mkdir -p /out/lib /out/app \
 # Collect the gcobol runtime libraries the binary links against. Copying them
 # from the build stage avoids guessing the runtime package name (libgcobol1?).
 && ldd ./relay | awk '/libgcobol|libquadmath/ {print $3}' | xargs -r -I{} cp -L {} /out/lib/ \
 && test -n "$(ls /out/lib)" \
 && cp relay /out/app/relay \
 && : > /out/runtime-pkgs.txt \
 && if [ "$OBS" = 1 ]; then \
      # relay is linked with rpath $ORIGIN and $ORIGIN/lib: ship the shim next to it.
      cp build/obs/libobs.so build/obs/libobs_backend.so /out/app/ \
      # The shim's non-base shared libraries (libcurl, libssl, libprotobuf, ...) are
      # installed in the runtime stage from their Debian packages, found with
      # dpkg -S on the ldd output (no guessing of t64 / soversion package names).
      # libgcobol/libquadmath are copied above; libobs*.so are not packaged.
      && for f in /out/app/relay /out/app/libobs.so /out/app/libobs_backend.so; do \
           LD_LIBRARY_PATH=/out/app ldd "$f" | awk '$3 ~ /^\// {print $3}'; \
         done | sort -u | grep -Ev 'libgcobol|libquadmath|/out/app/' \
         | while read -r lib; do dpkg -S "$(readlink -f "$lib")" 2>/dev/null || dpkg -S "$lib" 2>/dev/null || true; done \
         | sed 's/: .*//; s/, /\n/g' | sed 's/:[a-z0-9]*$//' | sort -u > /out/runtime-pkgs.txt \
      && ! LD_LIBRARY_PATH=/out/app ldd /out/app/libobs_backend.so | grep 'not found'; \
    fi

# -------------------------------------------------------------- runtime stage
FROM ubuntu:${UBUNTU_TAG} AS runtime
ARG OBS=1
ARG VERSION=dev
ARG REVISION=unknown
ARG CREATED=unknown
LABEL org.opencontainers.image.title="couple-relay" \
      org.opencontainers.image.description="MCP server in COBOL that lets two AI assistants pass notes" \
      org.opencontainers.image.source="https://github.com/iladin/couple-relay" \
      org.opencontainers.image.url="https://github.com/iladin/couple-relay" \
      org.opencontainers.image.licenses="NOASSERTION" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${REVISION}" \
      org.opencontainers.image.created="${CREATED}" \
      org.opencontainers.image.base.name="docker.io/library/ubuntu:26.04"

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends socat util-linux ca-certificates libstdc++6 libgcc-s1 \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --uid 10001 --user-group --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin relay \
 && mkdir -p /data /app && chown 10001:10001 /data

COPY --from=build /out/lib/ /usr/local/lib/
COPY --from=build /out/runtime-pkgs.txt /tmp/runtime-pkgs.txt
# Runtime packages the shim needs (empty for OBS=0). Already-installed ones are no-ops.
RUN ldconfig \
 && if [ -s /tmp/runtime-pkgs.txt ]; then \
      apt-get update -qq \
      && xargs -a /tmp/runtime-pkgs.txt apt-get install -y -qq --no-install-recommends \
      && rm -rf /var/lib/apt/lists/*; \
    fi \
 && rm -f /tmp/runtime-pkgs.txt
# /app holds relay plus (OBS=1) libobs.so and libobs_backend.so, found via rpath $ORIGIN.
COPY --from=build /out/app/ /app/
COPY docker/entrypoint.sh docker/serve.sh docker/healthcheck.sh /app/
RUN chmod 0555 /app/relay /app/entrypoint.sh /app/serve.sh /app/healthcheck.sh \
 && chmod 0444 /app/*.so 2>/dev/null || true

ENV PORT=8787 BIND=0.0.0.0 DATA_DIR=/data
# Telemetry is OFF by default (no OTEL_* / SENTRY_* defaults here). Pass at run time:
#   OTEL_EXPORTER_OTLP_ENDPOINT / OTEL_EXPORTER_OTLP_TRACES_ENDPOINT, OBS_OTLP_FILE,
#   OBS_OTLP_PROTOCOL, OBS_EXPORT_TIMEOUT_MS, OTEL_SERVICE_NAME, OTEL_RESOURCE_ATTRIBUTES,
#   SENTRY_DSN, SENTRY_ENVIRONMENT, OBS_RELEASE, OBS_SENTRY_DB, OBS_SENTRY_DEBUG.
# Allow-lists (comma separated, written to relay.conf by entrypoint.sh):
#   RELAY_ALLOW_HOSTS, RELAY_ALLOW_ORIGINS. See docs/PACKAGING.md and docs/OBSERVABILITY.md.
WORKDIR /data
VOLUME /data
EXPOSE 8787
USER 10001:10001

HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
  CMD ["/app/healthcheck.sh"]

ENTRYPOINT ["/app/entrypoint.sh"]
