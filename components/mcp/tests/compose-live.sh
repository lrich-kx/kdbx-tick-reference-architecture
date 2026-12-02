#!/bin/bash
# components/mcp/tests/compose-live.sh — the MCP component's Compose file, live: the stack and the server come
# up from components/mcp/compose.yaml, the server answers /health, lists its tools, and a kdbx_query tool call
# returns rows from the GW's RDB tier. Then `down -v`. Needs Docker, q on the host and a licence.
#
# Usage: bash components/mcp/tests/compose-live.sh [-c components]     KEEP=1 leaves it running
#
# With dual-mode in -c (compose.sh then runs the mcp-search image), it also loads a corpus and makes a search
# call: the sample DUKES PDF is chunked on the host (uv run --with pypdf), batch-loaded as a content partition
# inside the HDB's container, embedded with the real model in a throwaway mcp-search container (the same image,
# offline, from the Hugging Face cache that compose.yaml mounts), loaded as vectors (enrich-load.q), and the HDB
# refreshed; then kdbx_search_content must return DUKES chunks. Needs uv, and the model pre-staged:
#   components/dual-mode/scripts/prestage-models.sh
#
# TLS=1 (or 2) runs the stack with TLS_MODE=1 (mixed) or 2 (TLS only): a certificate set from
# core/scripts/makeCerts.sh, valid for every service name of the resolved stack and localhost, goes to compose.sh
# through an env file (SSL_CERT_FILE, SSL_KEY_FILE, SSL_CA_CERT_FILE), so every q process listens and dials with
# it and the server verifies the GW against the stack's CA. The server must then report tls=True.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
C="$HERE/../scripts/compose.sh"
URL="http://127.0.0.1:${MCP_PORT:-8000}/mcp"
fails=0
check() { if [ "$1" = 0 ]; then echo "  [PASS] $2"; else echo "  [FAIL] $2"; fails=$((fails+1)); fi; }
export FH_TIMER="${FH_TIMER:-1000}"

bash "$C" down >/dev/null 2>&1
if [ "${TLS:-0}" != 0 ]; then   # certificates for every service the stack resolves to, and an env file naming them
  RA_HOME="$(cd "$HERE/../../.." && pwd)"; Q="${Q:-$(command -v q || echo "$HOME/.kx/bin/q")}"
  T="$HERE/../.run/certs"; rm -rf "$T"; mkdir -p "$T/resolve"
  comps=""; [ "${1:-}" = -c ] && comps=",$2"
  "$Q" "$RA_HOME/core/scripts/resolve.q" -out "$T/resolve" -components "mcp$comps" -hostMode service < /dev/null > /dev/null 2>&1
  names=$(python3 -c "import json,sys;print(','.join([i['svc'] for i in json.load(open(sys.argv[1]))['instances']]+['localhost']))" "$T/resolve/stack.json")
  bash "$RA_HOME/core/scripts/makeCerts.sh" -o "$T" -n "$names" > "$T/makeCerts.log" 2>&1; check $? "certificates for $names"
  printf 'TLS_MODE=%s\nSSL_CERT_FILE=%s\nSSL_KEY_FILE=%s\nSSL_CA_CERT_FILE=%s\n' "$TLS" \
    "$T/server-cert.pem" "$T/server-private-key.pem" "$T/ca-cert.pem" > "$T/tls.env"
  set -- "$@" -e "$T/tls.env"
fi
echo "── compose.sh up $* ──"
bash "$C" up "$@"; check $? "docker compose up --wait: the q stack and the mcp service"
if [ "${TLS:-0}" != 0 ]; then
  docker compose -f "$HERE/../compose.yaml" logs mcp 2>/dev/null | grep -q "connectivity check with 'tls=True': SUCCESS"
  check $? "TLS_MODE=$TLS: the server reached the GW over TLS, verifying it against the stack's CA"
fi

MCP_URL="$URL"; . "$HERE/mcp-lib.sh"
mcp_probe

# ---- dual-mode: a corpus, then a search tool call ---------------------------------------------------------
case ",$*," in *dual-mode*) DUAL=1 ;; *) DUAL=0 ;; esac
if [ "$DUAL" = 1 ]; then
  RA_HOME="$(cd "$HERE/../../.." && pwd)"
  dc() { docker compose -f "$HERE/../compose.yaml" "$@"; }
  W="$HERE/../.run/corpus"; rm -rf "$W"; mkdir -p "$W"            # under the repo: the q containers see it at /opt/ra
  CORP=/opt/ra/components/mcp/.run/corpus; D=2025.06.30
  MODEL=$(sed -n "s/^EMBED_MODEL='\(.*\)'$/\1/p" "$HERE/../.env")
  HF="${HF_CACHE:-$HOME/.cache/huggingface}"
  [ -d "$HF/hub/models--${MODEL//\//--}" ]; check $? "the embedding model $MODEL is cached in $HF (prestage-models.sh)"
  uv run --quiet --no-project --with pypdf python "$RA_HOME/components/dual-mode/scripts/chunk-pdf.py" \
    --input "$RA_HOME/samples/data/unstructured/DUKES_2025_Chapter_1.pdf" --output "$W/content.csv" --max-pages 6 < /dev/null > "$W/chunk.log" 2>&1
  check $? "chunk-pdf.py: $(tail -1 "$W/chunk.log")"
  dc exec -T hdb sh -c "cd /opt/ra && q components/batch-ingest/src/batch.q -file $CORP/content.csv -table content -date $D -delimiter , \
    -hdbDir \$HDB_DIR -schemaDir \$SCHEMA_DIR -mode overwrite -sym dukes -procName BATCH" < /dev/null > "$W/batch.log" 2>&1
  check $? "content batch-loaded for $D (in the HDB's container)"
  docker run --rm -v "$RA_HOME/components/dual-mode/scripts:/opt/dm:ro" -v "$HF:/opt/hf-cache:ro" -v "$W:/work" \
    -e EMBED_MODEL="$MODEL" "$(sed -n "s/^MCP_IMAGE='\(.*\)'$/\1/p" "$HERE/../.env")" \
    python /opt/dm/embed_text.py --input /work/content.csv --output /work/vectors.csv --date "$D" --devices cpu < /dev/null > "$W/embed.log" 2>&1
  check $? "embed_text.py, offline in the mcp-search image: $(grep -o 'wrote [0-9]* vectors' "$W/embed.log")"
  dc exec -T hdb sh -c "cd /opt/ra && q components/dual-mode/src/enrich-load.q -file $CORP/vectors.csv -date $D -mode overwrite -procName ENRICH_LOAD \
    && q components/batch-ingest/utils/reload-hdb-helper.q -port \$HDB_PORT -fn refresh" < /dev/null > "$W/load.log" 2>&1
  [ "$(tail -1 "$W/load.log")" = OK ]; check $? "vectors loaded and the HDB refreshed"
  out=$(MCP_TIMEOUT=120 mcp_call kdbx_search_content '{"query":"electricity generated from renewable sources","n":3}')
  echo "        kdbx_search_content: ${out:0:300}"
  n=$(printf '%s' "$out" | python3 -c "
import json,re,sys
r=json.load(sys.stdin)['result']; t=' '.join(c.get('text','') for c in r.get('content',[]))
m=re.search(r'records\[(\d+)\]', t)
print(int(m.group(1)) if m and not r.get('isError') and 'DUKES_2025' in t else 0)" 2>/dev/null || echo 0)
  [ "${n:-0}" -gt 0 ]; check $? "kdbx_search_content returns $n DUKES chunks (query embedded by the server, searched through the GW)"
fi

if [ "${KEEP:-0}" = 1 ]; then echo "kept: bash $C down"; else bash "$C" down >/dev/null 2>&1; fi
echo "---- mcp compose-live: $([ $fails = 0 ] && echo PASS || echo "$fails failed")"
[ $fails = 0 ]
