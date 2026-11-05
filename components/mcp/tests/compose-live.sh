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

MCP_URL="$URL"; . "$HERE/mcp-lib.sh"
mcp_probe

if [ "${KEEP:-0}" = 1 ]; then echo "kept: bash $C down"; else bash "$C" down >/dev/null 2>&1; fi
echo "---- mcp compose-live: $([ $fails = 0 ] && echo PASS || echo "$fails failed")"
[ $fails = 0 ]
