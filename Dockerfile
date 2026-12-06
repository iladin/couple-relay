# syntax=docker/dockerfile:1
# couple-relay container image. Two stages: build with gcobol, run on a slim base.
# Build:  docker build --build-arg VERSION=0.1.0 -t couple-relay .

ARG UBUNTU_TAG=26.04

# ---------------------------------------------------------------- build stage
FROM ubuntu:${UBUNTU_TAG} AS build
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends gcobol gcobol-15 make ca-certificates \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY Makefile ./
COPY src/ ./src/
RUN make COBOL=gcobol-15 \
 # Collect the gcobol runtime libraries the binary links against. Copying them
 # from the build stage avoids guessing the runtime package name (libgcobol1?).
 && mkdir -p /out/lib \
 && ldd ./relay | awk '/libgcobol|libquadmath/ {print $3}' | xargs -r -I{} cp -L {} /out/lib/ \
 && cp relay /out/relay \
 && test -n "$(ls /out/lib)"

# ---------------------------------------------------------------------------
# EXTENSION POINT (not implemented): optional observability shim "libobs".
# When obs/ lands, add a stage here, for example:
#   FROM build AS obs
#   RUN apt-get update && apt-get install -y libopentelemetry-cpp-dev cmake g++ ...
#   COPY obs/ /src/obs/
#   RUN cmake -S obs -B obs/build && cmake --build obs/build
# then in the runtime stage:
#   COPY --from=obs /src/obs/build/libobs.so /usr/local/lib/
# and link relay against it in the build stage. Keep it optional: the relay must
# still start when no OTEL_* / SENTRY_* variables are set.
# ---------------------------------------------------------------------------

# -------------------------------------------------------------- runtime stage
FROM ubuntu:${UBUNTU_TAG} AS runtime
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
RUN ldconfig
COPY --from=build /out/relay /app/relay
COPY docker/entrypoint.sh docker/serve.sh docker/healthcheck.sh /app/
RUN chmod 0555 /app/relay /app/entrypoint.sh /app/serve.sh /app/healthcheck.sh

ENV PORT=8787 BIND=0.0.0.0 DATA_DIR=/data
WORKDIR /data
VOLUME /data
EXPOSE 8787
USER 10001:10001

HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
  CMD ["/app/healthcheck.sh"]

ENTRYPOINT ["/app/entrypoint.sh"]
