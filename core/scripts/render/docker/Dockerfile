# core/scripts/render/docker/Dockerfile — the images every rendered q container runs. Build from the repo root:
#
#   docker build --target runtime  -t kdbx-ra:dev       -f core/scripts/render/docker/Dockerfile .   # Compose (code mounted)
#   docker build --target app      -t kdbx-ra:app       -f core/scripts/render/docker/Dockerfile .   # Helm (code baked in)
#   docker build --target app-pykx -t kdbx-ra:app-pykx  -f core/scripts/render/docker/Dockerfile .   # PYKX_IMAGE (doc-ingest)
#   docker build --target app-cuvs -t kdbx-ra:app-cuvs  -f core/scripts/render/docker/Dockerfile .   # GPU_IMAGE (gpu; amd64)
#
# Each app target is a kdbx-docker standard image (Q_IMAGE, PYKX_IMAGE, CUVS_IMAGE) with one layout on top:
#   - the modules the core loads at /opt/kx/mod/: kx.log and printf at kx/, vendored as tick-x/docker/Dockerfile does,
#     and prom (prometheus-kdb-exporter 2.x, what metrics.q serves /metrics with) at prom/. PROM_REF is the
#     unreleased 2.0.0 line (v2 plus the collector registry, request metrics and summaries opt-out) on lrich-kx's
#     fork until KxSystems/prometheus-kdb-exporter#31 merges and is tagged: then point PROM_REPO and PROM_REF there;
#   - /data, owned by kx. Docker seeds a NEW named volume from the image's contents at its mount point, ownership
#     included; a volume mounted below it (each shared directory's, /data/hdb) does not, so render.q's ra-volumes
#     service makes those kx's on Compose and the chart sets fsGroup on Kubernetes;
#   - the repo's core/, components/, config/ and samples/ at /opt/ra, root-owned and read-only to kx, as the Compose
#     mount (:ro) is, which shadows it there. Dockerfile.dockerignore keeps tests and state out.
# runtime is the first two only: compose.yaml mounts the repo at /opt/ra.
# The tags are kdbx-docker's pinned rocky9 tags (its README, "Image tags"). kdbx-q-cuvs's tag shape is not in that
# table: CUVS_IMAGE follows scripts/build-cuvs-images.sh (<kdbx>-cuvs<module>-cuda13-rocky9-r<rev>) for kx.cuvs 1.0.0.
ARG Q_IMAGE=portal.dl.kx.com/kdbx-q:5.0.20260723-rocky9-r1
ARG PYKX_IMAGE=portal.dl.kx.com/kdbx-pykx:5.0.20260723-pykx4.0-python3.12-rocky9-r1
ARG CUVS_IMAGE=portal.dl.kx.com/kdbx-q-cuvs:5.0.20260723-cuvs1.0.0-cuda13-rocky9-r1

FROM scratch AS modules
ARG KX_LOGGING_REF=main
ARG KX_PRINTF_REF=main
ARG PROM_REPO=lrich-kx/prometheus-kdb-exporter
ARG PROM_REF=c06ee659792234778f81456c23d5b7df7747be86
ADD --chmod=644 https://raw.githubusercontent.com/KxSystems/logging/${KX_LOGGING_REF}/log.q /kx/log.q
ADD --chmod=644 https://raw.githubusercontent.com/KxSystems/printf/${KX_PRINTF_REF}/printf.q /kx/printf.q
ADD --chmod=644 https://raw.githubusercontent.com/${PROM_REPO}/${PROM_REF}/prom/init.q /prom/init.q
ADD --chmod=644 https://raw.githubusercontent.com/${PROM_REPO}/${PROM_REF}/prom/prom.q /prom/prom.q
ADD --chmod=644 https://raw.githubusercontent.com/${PROM_REPO}/${PROM_REF}/prom/evhdlr.q /prom/evhdlr.q

FROM scratch AS code
COPY core/ /ra/core/
COPY components/ /ra/components/
COPY config/ /ra/config/
COPY samples/ /ra/samples/

FROM ${Q_IMAGE} AS runtime
USER root
COPY --from=modules /kx/ /opt/kx/mod/kx/
COPY --from=modules /prom/ /opt/kx/mod/prom/
RUN mkdir -p /data && chown kx:kx /data
ENV TZ=UTC
USER kx
WORKDIR /opt/ra

FROM runtime AS app
COPY --from=code /ra/ /opt/ra/

FROM ${PYKX_IMAGE} AS app-pykx
USER root
COPY --from=modules /kx/ /opt/kx/mod/kx/
COPY --from=modules /prom/ /opt/kx/mod/prom/
COPY --from=code /ra/ /opt/ra/
RUN mkdir -p /data && chown kx:kx /data
# q-first PyKX (\l pykx.q, as doc-ingest's INGEST does) looks for python3 and its libpython, which kdbx-pykx
# names python and does not point at
ENV TZ=UTC PYKX_EXECUTABLE=/usr/local/bin/python PYKX_PYTHON_LIB_PATH=/usr/lib64/libpython3.12.so.1.0
USER kx
WORKDIR /opt/ra

FROM ${CUVS_IMAGE} AS app-cuvs
USER root
COPY --from=modules /kx/ /opt/kx/mod/kx/
COPY --from=modules /prom/ /opt/kx/mod/prom/
COPY --from=code /ra/ /opt/ra/
RUN mkdir -p /data && chown kx:kx /data
ENV TZ=UTC
USER kx
WORKDIR /opt/ra
