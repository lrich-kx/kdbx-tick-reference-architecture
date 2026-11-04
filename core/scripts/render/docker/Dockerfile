# core/scripts/render/docker/Dockerfile — the images every rendered q container runs. Build from the repo root:
#
#   docker build --target runtime -t kdbx-ra:dev -f core/scripts/render/docker/Dockerfile .   # Compose (code mounted)
#   docker build --target app     -t kdbx-ra:app -f core/scripts/render/docker/Dockerfile .   # Helm (code baked in)
#
# runtime: the official KDB-X image plus the two modules the core loads (kx.log and printf), vendored exactly
#   as tick-x/docker/Dockerfile does on main. It carries no stack: compose.yaml mounts the repo at /opt/ra.
# app: runtime plus the repo's core/, components/, config/ and samples/ at /opt/ra, for clusters, where nothing can be
#   mounted from the build host. Dockerfile.dockerignore (beside this file) keeps tests and state out.
#
# /data is created owned by kx. Docker seeds a NEW named volume from the image's contents at its mount
# point, ownership included, so the Compose data volume comes up writable by kx with no chown at run time.
# Kubernetes does not seed volumes; the chart sets fsGroup to kx's gid instead.
ARG BASE_IMAGE=portal.dl.kx.com/kdbx-q:5.0.20260723-rocky9-r1

FROM scratch AS modules
ARG KX_LOGGING_REF=main
ARG KX_PRINTF_REF=main
ADD --chmod=644 https://raw.githubusercontent.com/KxSystems/logging/${KX_LOGGING_REF}/log.q /kx/log.q
ADD --chmod=644 https://raw.githubusercontent.com/KxSystems/printf/${KX_PRINTF_REF}/printf.q /kx/printf.q

FROM ${BASE_IMAGE} AS runtime
USER root
COPY --from=modules /kx/ /opt/kx/mod/kx/
RUN mkdir -p /data && chown kx:kx /data
ENV TZ=UTC
USER kx
WORKDIR /opt/ra

# The code is root-owned and read-only to kx, as the Compose mount is (:ro); state lives under /data.
FROM runtime AS app
COPY core/ /opt/ra/core/
COPY components/ /opt/ra/components/
COPY config/ /opt/ra/config/
COPY samples/ /opt/ra/samples/
