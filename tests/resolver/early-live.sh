#!/bin/bash
# tests/resolver/early-live.sh — the `early extension stage in a live process. A GW is started alone with an
# early file (RA_EXT_EARLY_GW) and an analytics dir whose analytic reads a name only the early file defines,
# as kx.auth's protect-at-definition analytics do. It passes only if the early file loads before the analytics.
#
# Usage: bash tests/resolver/early-live.sh      (exits non-zero on any failed check)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_HOME="$(cd "$HERE/../.." && pwd)"
Q="${Q:-$HOME/.kx/bin/q}"
PORT="${EARLY_LIVE_PORT:-15913}"
T=$(mktemp -d); trap 'kill $pid 2>/dev/null; rm -rf "$T"' EXIT
mkdir -p "$T/analytics" "$T/logs"
echo '.early.loaded:1b; .early.order:enlist `early;' > "$T/early.q"
echo '.an.sawEarly:.early.loaded; .early.order,:`analytics;' > "$T/analytics/needs-early.q"
echo '.early.order,:`process;' > "$T/process.q"
# A script, not stdin: q reading a heredoc as its console never exits.
echo "h:@[hopen;(\`::$PORT;1000);0i]; if[h; -1 .Q.s1 @[h;\"(@[value;\`.an.sawEarly;0b];.early.order)\";{x}]]; exit 0" > "$T/probe.q"

fails=0
check() { if [ "$1" = 0 ]; then echo "  ok    $2"; else echo "  FAIL  $2"; fails=$((fails+1)); fi; }

cd "$RA_HOME" || exit 2
RA_EXT_EARLY_GW="$T/early.q" RA_EXT_GW="$T/process.q" PROCESS_LOG_DIR="$T/logs" \
  "$Q" core/src/gw.q -p "$PORT" -analyticsDir "$T/analytics:$RA_HOME/samples/analytics" \
  -rdbPort 1 -hdbPort 1 -procName GW < /dev/null > "$T/gw.out" 2>&1 &
pid=$!
got=""
for _ in $(seq 1 40); do
  got=$("$Q" "$T/probe.q" -q < /dev/null 2>/dev/null)
  [ -n "$got" ] && break
  kill -0 $pid 2>/dev/null || break
  sleep 0.25
done
[ "$got" = '(1b;`early`analytics`process)' ]; check $? "early loads before the analytics, process after: ${got:-GW did not come up}"
[ -n "$got" ] || tail -5 "$T/gw.out"

echo "---- early-live: $([ $fails = 0 ] && echo PASS || echo "$fails failed")"
[ $fails = 0 ]
