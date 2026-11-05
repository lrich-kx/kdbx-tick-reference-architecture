#!/bin/bash
# components/mcp/tests/mcp-lib.sh — a minimal streamable-HTTP MCP client for the live tests (sourced, never run).
# compose-live.sh and tests/resolver/helm-live.sh share it. The caller defines check() and sets MCP_URL
# (http://host:port/mcp).
#
#   mcp_init                 initialize + notifications/initialized; sets MCP_SID
#   mcp_tools                the tool names, sorted, on one line
#   mcp_call NAME ARGS-JSON  the tools/call result (JSON)
#   mcp_probe                /health, a session, tools/list has kdbx_query, and kdbx_query counts the RDB's
#                            energy rows through the GW (retried for a minute while the feed starts)
MCP_HDRS=$(mktemp); trap 'rm -f "$MCP_HDRS"' EXIT
MCP_SID=""
mcp_post() { curl -sS --max-time "${MCP_TIMEOUT:-30}" -D "$MCP_HDRS" -H 'Content-Type: application/json' \
  -H 'Accept: application/json, text/event-stream' ${MCP_SID:+-H "mcp-session-id: $MCP_SID"} -d "$1" "$MCP_URL" | sed -n 's/^data: //p'; }
mcp_init() {
  MCP_SID=""
  mcp_post '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"live-test","version":"0"}}}' >/dev/null
  MCP_SID=$(tr -d '\r' < "$MCP_HDRS" | sed -n 's/^[Mm]cp-[Ss]ession-[Ii]d: //p')
  mcp_post '{"jsonrpc":"2.0","method":"notifications/initialized"}' >/dev/null
  [ -n "$MCP_SID" ]
}
mcp_tools() { mcp_post '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  | python3 -c "import json,sys;print(' '.join(sorted(t['name'] for t in json.load(sys.stdin)['result']['tools'])))"; }
mcp_call() { mcp_post "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"$1\",\"arguments\":$2}}"; }
# the last number in a tool result's text (after its header line), 0 on an error
mcp_last_number() { python3 -c "
import json,re,sys
r=json.load(sys.stdin)['result']; t=' '.join(c.get('text','') for c in r.get('content',[]))
m=re.findall(r'\d+', t.split('\n',1)[-1]) if not r.get('isError') else []
print(m[-1] if m else 0)" 2>/dev/null || echo 0; }

mcp_probe() {
  local out n=0 i=0 tools
  curl -fsS --max-time 5 "${MCP_URL%/mcp}/health" >/dev/null; check $? "/health answers"
  mcp_init; check $? "initialize: session $MCP_SID"
  tools=$(mcp_tools); echo "        tools: $tools"
  case " $tools " in *" kdbx_query "*) i=0 ;; *) i=1 ;; esac; check $i "tools/list has kdbx_query"
  i=0
  while [ "$i" -lt 30 ]; do
    out=$(mcp_call kdbx_query '{"table":"energy","target":"rdb","aggs":{"n":["count","i"]}}')
    n=$(printf '%s' "$out" | mcp_last_number)
    [ "${n:-0}" -gt 0 ] && break
    sleep 2; i=$((i+1))
  done
  echo "        kdbx_query: ${out:0:300}"
  [ "${n:-0}" -gt 0 ]; check $? "kdbx_query counts $n energy rows in the RDB, through the GW"
}
