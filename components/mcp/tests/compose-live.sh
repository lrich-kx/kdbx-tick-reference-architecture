#!/bin/bash
# components/mcp/tests/compose-live.sh — the MCP component's Compose file, live: the stack and the server come
# up from components/mcp/compose.yaml, the server answers /health, lists its tools, and a kdbx_query tool call
# returns rows from the GW's RDB tier. Then `down -v`. Needs Docker, q on the host and a licence.
#
# Usage: bash components/mcp/tests/compose-live.sh [-c components]     KEEP=1 leaves it running
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
C="$HERE/../scripts/compose.sh"
URL="http://127.0.0.1:${MCP_PORT:-8000}/mcp"
fails=0
check() { if [ "$1" = 0 ]; then echo "  [PASS] $2"; else echo "  [FAIL] $2"; fails=$((fails+1)); fi; }
export FH_TIMER="${FH_TIMER:-1000}"

bash "$C" down >/dev/null 2>&1
echo "── compose.sh up $* ──"
bash "$C" up "$@"; check $? "docker compose up --wait: the q stack and the mcp service"

curl -fsS --max-time 5 "${URL%/mcp}/health" >/dev/null; check $? "/health answers"

# A minimal streamable-HTTP MCP client: initialize, initialized, then requests on the session
H=$(mktemp); trap 'rm -f "$H"' EXIT
post() { curl -sS --max-time 30 -D "$H" -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
  ${SID:+-H "mcp-session-id: $SID"} -d "$1" "$URL" | sed -n 's/^data: //p'; }
SID=""
post '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"compose-live","version":"0"}}}' >/dev/null
SID=$(tr -d '\r' < "$H" | sed -n 's/^[Mm]cp-[Ss]ession-[Ii]d: //p')
[ -n "$SID" ]; check $? "initialize: session $SID"
post '{"jsonrpc":"2.0","method":"notifications/initialized"}' >/dev/null

tools=$(post '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' | python3 -c "import json,sys;print(' '.join(sorted(t['name'] for t in json.load(sys.stdin)['result']['tools'])))")
echo "        tools: $tools"
case " $tools " in *" kdbx_query "*) r=0 ;; *) r=1 ;; esac; check $r "tools/list has kdbx_query"

call='{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"kdbx_query","arguments":{"table":"energy","target":"rdb","aggs":{"n":["count","i"]}}}}'
n=0; i=0
while [ "$i" -lt 30 ]; do
  out=$(post "$call")
  n=$(printf '%s' "$out" | python3 -c "
import json,re,sys
r=json.load(sys.stdin)['result']; t=' '.join(c.get('text','') for c in r.get('content',[]))
m=re.findall(r'\d+', t.split('\n',1)[-1]) if not r.get('isError') else []
print(m[-1] if m else 0)" 2>/dev/null || echo 0)
  [ "${n:-0}" -gt 0 ] && break
  sleep 2; i=$((i+1))
done
echo "        kdbx_query: ${out:0:300}"
[ "${n:-0}" -gt 0 ]; check $? "kdbx_query counts $n energy rows in the RDB, through the GW"

if [ "${KEEP:-0}" = 1 ]; then echo "kept: bash $C down"; else bash "$C" down >/dev/null 2>&1; fi
echo "---- mcp compose-live: $([ $fails = 0 ] && echo PASS || echo "$fails failed")"
[ $fails = 0 ]
