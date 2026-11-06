# components/mcp/mcp.Dockerfile — the MCP server's image, on kdbx-docker's standard PyKX image.
#
# Build from the repository root, with the server's directory as the context:
#   docker build --target mcp        -t kdbx-ra:mcp        -f components/mcp/mcp.Dockerfile components/mcp/kdb-x-mcp-server
#   docker build --target mcp-search -t kdbx-ra:mcp-search -f components/mcp/mcp.Dockerfile components/mcp/kdb-x-mcp-server
#
# mcp        the structured tools (kdbx_query, kdbx_meta, kdbx_run_q_sql_query): the server's base dependencies
#            from uv.lock, on the image's own Python 3.12 and PyKX (which matches the image's KDB-X, so the lock's
#            pykx is left out). The image keeps kdbx-docker's licence convention: QLIC=/run/secrets/kx, where the
#            rendered stack mounts the licence directory.
# mcp-search adds the `search` extra (torch, sentence-transformers, transformers), for a stack with dual-mode.
#            torch comes from TORCH_INDEX, the CPU wheels by default: the lock's Linux torch pulls the CUDA
#            toolkit (several GB). Set TORCH_INDEX=https://download.pytorch.org/whl/cu130 for EMBED_DEVICE=cuda.
#            Model weights load offline from HF_HOME (/opt/hf-cache), which compose.yaml mounts read-only.
ARG PYKX_IMAGE=portal.dl.kx.com/kdbx-pykx:5.0.20260723-pykx4.0-python3.12-rocky9-r1

FROM ${PYKX_IMAGE} AS mcp
USER root
WORKDIR /opt/mcp
COPY pyproject.toml uv.lock README.md ./
COPY src ./src
# uv ships in kdbx-pykx. --no-deps: the export is the lock's complete, pinned closure.
RUN uv export --frozen --no-dev --no-emit-project --no-emit-package pykx --no-hashes -o /tmp/requirements.txt \
 && uv pip install --system --no-cache --no-deps -r /tmp/requirements.txt \
 && uv pip install --system --no-cache --no-deps . \
 && rm -rf /tmp/requirements.txt build \
 && uv pip check --system
# (no import check: importing pykx needs the licence, which is mounted only at run time)
ENV HF_HOME=/opt/hf-cache HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 \
    KDBX_MCP_HOST=0.0.0.0 KDBX_MCP_PORT=8000 KDBX_MCP_TRANSPORT=streamable-http
USER kx
EXPOSE 8000
HEALTHCHECK --interval=5s --timeout=3s --start-period=10s --retries=24 CMD curl -fsS "http://127.0.0.1:${KDBX_MCP_PORT}/health" || exit 1
CMD ["mcp-server"]

FROM mcp AS mcp-search
ARG TORCH_INDEX=https://download.pytorch.org/whl/cpu
USER root
RUN uv pip install --system --no-cache --index-url "${TORCH_INDEX}" torch==2.11.0 \
 && uv pip install --system --no-cache sentence-transformers==5.4.1 transformers==5.7.0 \
 && uv pip check --system
USER kx
