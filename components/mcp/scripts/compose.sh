#!/bin/bash
# components/mcp/scripts/compose.sh — the q stack and the MCP server on Docker Compose.
#
# Usage: ./components/mcp/scripts/compose.sh {render|up|down} [-c components] [-x dirs] [-e envfile]
#
#   render  resolve core + mcp (+ -c components, -x add-on dirs) for containers, render it into
#           components/mcp/.run/stack/, and write the two .env files the Compose files interpolate:
#           .run/stack/.env (RA_REPO, QLIC, for the rendered file) and components/mcp/.env (the
#           resolved stack's GW_PORT, MCP_*, EMBED_*, for compose.yaml's mcp service). After it, plain
#           `docker compose -f components/mcp/compose.yaml up -d --wait` runs the whole thing.
#   up      render, build the images (RA_IMAGE from core/scripts/render/docker, MCP_IMAGE from
#           mcp.Dockerfile), and `docker compose up -d --wait`
#   down    `docker compose down -v --remove-orphans` (the data volume goes too)
#
# The server's image is kdbx-ra:mcp, or kdbx-ra:mcp-search when dual-mode is in the stack (the search tools
# need torch and sentence-transformers); MCP_IMAGE overrides it. The settings are the resolved stack's, so -e
# sets MCP_PORT, MCP_HOST (the host address it is published on, 127.0.0.1 by default) or EMBED_* exactly as
# it does for the bash runner.
#
# TLS: with TLS_MODE not 0, SSL_CERT_FILE, SSL_KEY_FILE and SSL_CA_CERT_FILE (host paths, from the environment or
# -e; core/scripts/makeCerts.sh -n writes a set) are copied into .run/tls/, which every q container sees under
# the mounted repo, and the stack resolves with those container paths, so each q process listens and dials with
# them. The mcp service mounts the same directory and verifies the GW against the stack's CA
# (KX_SSL_CA_CERT_FILE), with KDBX_DB_TLS=true. The server certificate must name every service a peer dials
# (and localhost, for the readiness checks), or set SSL_VERIFY_SERVER=NO. The copies are for a local stack:
# .run/ is gitignored, and the key is made readable by the containers' user.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RA_HOME="$(cd "$HERE/../.." && pwd)"
Q="${Q:-$(command -v q || echo "$HOME/.kx/bin/q")}"
RUN="$HERE/.run"
STACK="$RUN/stack"
RA_IMAGE="${RA_IMAGE:-kdbx-ra:dev}"
LIC="${QLIC:-$HOME/.kx}"   # the licence directory, mounted at the images' QLIC (/run/secrets/kx), as kdbx-docker does

action=${1:-}; [ $# -gt 0 ] && shift
comps=""; extra=""; envfile=""
while [ $# -gt 0 ]; do
  case $1 in
    -c) comps=$2; shift 2 ;;
    -x) for d in ${2//,/ }; do d=$(cd "$d" && pwd) || exit 1; extra="${extra:+$extra,}$d"; done; shift 2 ;;
    -e) [ -f "$2" ] || { echo "Config file not found: $2" >&2; exit 1; }; envfile=$(cd "$(dirname "$2")" && pwd)/$(basename "$2"); shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done
dc() { docker compose -f "$HERE/compose.yaml" "$@"; }

render() {
  [ -x "$Q" ] || { echo "no q found (set Q=/path/to/q): the resolver runs on the host" >&2; return 1; }
  [ -f "$LIC/kc.lic" ] || [ -f "$LIC/k4.lic" ] || { echo "no kc.lic or k4.lic in $LIC (set QLIC to the licence directory)" >&2; return 1; }
  rm -rf "$STACK" "$RUN/tls"; mkdir -p "$STACK" "$RUN/tls"
  (
    if [ -n "$envfile" ]; then set -a; . "$envfile"; set +a; fi
    if [ "${TLS_MODE:-0}" != 0 ]; then   # the stack's certificates, where every container sees them
      for k in SSL_CERT_FILE SSL_KEY_FILE SSL_CA_CERT_FILE; do
        eval "f=\${$k:-}"
        [ -f "$f" ] || { echo "TLS_MODE=$TLS_MODE needs $k (a file; core/scripts/makeCerts.sh -n writes a set): '$f'" >&2; exit 1; }
        cp "$f" "$RUN/tls/$k.pem" && chmod 644 "$RUN/tls/$k.pem" || exit 1
        export "$k=/opt/ra/components/mcp/.run/tls/$k.pem"
      done
    fi
    # Container settings, as tests/resolver/compose-live.sh: state in the data volume, logs to stdout
    export HDB_DIR=/data/hdb TPLOG_DIR=/data/tplogs PROCESS_LOG_DIR=/data/proclogs IDB_DIR=/data/idb LOG_STDOUT=1
    "$Q" "$RA_HOME/core/scripts/resolve.q" -out "$STACK" -components "mcp${comps:+,$comps}" -hostMode service \
      ${extra:+-extra "$extra"} < /dev/null > "$RUN/resolve.log" 2>&1 \
    && "$Q" "$RA_HOME/core/scripts/render.q" -in "$STACK" -target compose -out "$STACK" -image "$RA_IMAGE" \
      < /dev/null >> "$RUN/resolve.log" 2>&1
  ) || { echo "the stack did not resolve or render:" >&2; sed 's/^/  /' "$RUN/resolve.log" >&2; return 1; }

  printf 'RA_REPO=%s\nQLIC=%s\n' "$RA_HOME" "$LIC" > "$STACK/.env"

  # The resolved settings, as the containers see them ($RA_HOME is /opt/ra there)
  local line k v gwhost image
  while IFS= read -r line; do
    case $line in *=*) k=${line%%=*}; v=${line#*=}; v=${v//\$\{RA_HOME\}//opt/ra}; v=${v//\$RA_HOME//opt/ra}; eval "S_$k=\$v" ;; esac
  done < "$STACK/stack.env"
  gwhost=$(python3 -c "import json,sys;print(next(i['svc'] for i in json.load(open(sys.argv[1]))['instances'] if i['name']=='GW'))" "$STACK/stack.json") || return 1
  image="${MCP_IMAGE:-}"
  if [ -z "$image" ]; then
    if python3 -c "import json,sys;sys.exit('dual-mode' not in json.load(open(sys.argv[1]))['components'])" "$STACK/stack.json"
    then image=kdbx-ra:mcp-search; else image=kdbx-ra:mcp; fi
  fi
  {
    echo "# written by components/mcp/scripts/compose.sh render from .run/stack/stack.env -- do not edit"
    echo "MCP_IMAGE='$image'"
    echo "GW_HOST='$gwhost'"
    echo "QLIC='$LIC'"
    # TLS: the server verifies the GW against the stack's CA, mounted from .run/tls (compose.yaml)
    if [ "${S_TLS_MODE:-0}" != 0 ]; then echo "KDBX_DB_TLS='true'"; echo "KX_SSL_CA_CERT_FILE='/run/secrets/tls/SSL_CA_CERT_FILE.pem'"
      echo "KX_SSL_VERIFY_SERVER='${S_SSL_VERIFY_SERVER:-YES}'"
    else echo "KDBX_DB_TLS='false'"; echo "KX_SSL_CA_CERT_FILE=''"; echo "KX_SSL_VERIFY_SERVER='YES'"; fi
    for k in GW_PORT MCP_HOST MCP_PORT MCP_LOG_LEVEL MCP_SERVER_NAME MCP_TOON_OUTPUT EMBED_MODEL EMBED_DIMS EMBED_QUERY_PREFIX EMBED_DEVICE; do
      eval "v=\${S_$k-}"
      case $v in *"'"*) echo "ERROR: $k contains a single quote, which a Compose .env cannot carry: $v" >&2; return 1 ;; esac
      echo "$k='$v'"
    done
  } > "$HERE/.env.tmp" && mv "$HERE/.env.tmp" "$HERE/.env"
  echo "rendered $STACK/compose.yaml ($(grep -c '^  [a-z0-9-]*:$' "$STACK/compose.yaml") q services) + mcp ($image)"
}

build() {
  local image target
  image=$(sed -n "s/^MCP_IMAGE='\(.*\)'$/\1/p" "$HERE/.env")
  case $image in *mcp-search) target=mcp-search ;; *) target=mcp ;; esac
  echo "── build $RA_IMAGE and $image ──"
  docker build -q --target runtime -t "$RA_IMAGE" -f "$RA_HOME/core/scripts/render/docker/Dockerfile" "$RA_HOME" > /dev/null \
    || { echo "could not build $RA_IMAGE" >&2; return 1; }
  docker build -q --target "$target" -t "$image" -f "$HERE/mcp.Dockerfile" "$HERE/kdb-x-mcp-server" > /dev/null \
    || { echo "could not build $image" >&2; return 1; }
}

case $action in
  render) render ;;
  up)     render && build && { dc up -d --wait --wait-timeout "${WAIT_TIMEOUT:-300}" || { dc ps -a; dc logs --tail 20 mcp; exit 1; }; } ;;
  down)   [ -f "$STACK/compose.yaml" ] || { echo "nothing rendered in $STACK"; exit 0; }; dc down -v --remove-orphans ;;
  *) echo "Usage: $0 {render|up|down} [-c components] [-x dirs] [-e envfile]" >&2; exit 2 ;;
esac
