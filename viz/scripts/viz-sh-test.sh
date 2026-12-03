#!/bin/bash
# viz/scripts/viz-sh-test.sh [PORT] — viz.sh end to end: serves, resolves, re-resolves, refuses. Needs q and curl, and a built
# viz/dist (viz.sh builds it when npm is on PATH). Starts one server (and a second for the -x case) on PORT and PORT+1,
# writes under a temporary directory, and kills only the servers it started.
set -u
RA_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PORT=${1:-5180}; P2=$((PORT+1))
T=$(mktemp -d "${TMPDIR:-/tmp}/viz-sh-test.XXXXXX"); pids=""
cleanup() { for p in $pids; do kill "$p" 2>/dev/null; done; rm -rf "$T"; }; trap cleanup EXIT
pass=0; fail=0
ok() { if [ "$2" = 1 ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1"; fi; }
get() { curl -s -o "$T/body" -w '%{http_code}' --path-as-is "$1"; }
has() { grep -q -- "$1" "$T/body" && echo 1 || echo 0; }
ninst() { python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print(len(d.get("instances",d)) )' "$1"; }
wait_up() { for _ in $(seq 1 60); do curl -s -o /dev/null "http://127.0.0.1:$1/api/info.json" && return 0; sleep 0.5; done; return 1; }

"$RA_HOME/viz/viz.sh" -c intraday-writedown -port "$PORT" -o "$T/o1" > "$T/log1" 2>&1 & pids="$!"
wait_up "$PORT" || { echo "server did not start"; cat "$T/log1"; exit 1; }
B=http://127.0.0.1:$PORT

c=$(get "$B/"); ok "/ is html ($c)" $([ "$c" = 200 ] && grep -qi '<html' "$T/body" && echo 1 || echo 0)
c=$(get "$B/stacks/index.json"); ok '/stacks/index.json is ["local"]' $([ "$c" = 200 ] && [ "$(tr -d ' \n' < "$T/body")" = '["local"]' ] && echo 1 || echo 0)
c=$(get "$B/stacks/local/stack.json"); n=$(ninst "$T/body"); ok "stack.json has 8 instances ($n)" $([ "$n" = 8 ] && echo 1 || echo 0)
c=$(get "$B/stacks/local/schemas.json"); ok "schemas.json served, with the idb tier ($c)" $([ "$c" = 200 ] && [ "$(has '"tiers":\["rdb","hdb","idb"\]')" = 1 ] && echo 1 || echo 0)
c=$(get "$B/api/info.json"); ok "info: intraday-writedown resolved, query-scaling available" $([ "$(python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print("intraday-writedown" in d["components"] and "query-scaling" in d["available"] and "deploy" not in d["available"] and "_template" not in d["available"] and d["extra"]==[])' "$T/body")" = True ] && echo 1 || echo 0)
c=$(get "$B/api/resolve?components=query-scaling"); ok "resolve query-scaling -> 200 ($c)" $([ "$c" = 200 ] && [ "$(has '"ok":true')" = 1 ] && echo 1 || echo 0)
c=$(get "$B/stacks/local/stack.json"); n=$(ninst "$T/body"); ok "stack.json now 11 instances ($n)" $([ "$n" = 11 ] && echo 1 || echo 0)
c=$(get "$B/api/info.json"); ok "info components follow the resolve" $([ "$(has '"components":\["query-scaling"\]')" = 1 ] && echo 1 || echo 0)
c=$(get "$B/api/resolve?components=intraday-writedown,query-scaling"); ok "resolve both -> 409 naming HDB_DIR ($c)" $([ "$c" = 409 ] && [ "$(has HDB_DIR)" = 1 ] && echo 1 || echo 0)
c=$(get "$B/stacks/local/refused.txt"); ok "refused.txt served ($c)" $([ "$c" = 200 ] && [ "$(has HDB_DIR)" = 1 ] && echo 1 || echo 0)
c=$(get "$B/stacks/local/stack.json"); ok "stack.json gone while refused ($c)" $([ "$c" = 404 ] && echo 1 || echo 0)
c=$(get "$B/api/resolve?components=nope"); ok "resolve nope -> 400 ($c)" $([ "$c" = 400 ] && echo 1 || echo 0)
c=$(get "$B/api/resolve?components=x;touch%20$T/pwn"); ok "resolve injection -> 400, nothing run ($c)" $([ "$c" = 400 ] && [ ! -e "$T/pwn" ] && echo 1 || echo 0)
for u in /../CLAUDE.md /%2e%2e/CLAUDE.md /stacks/../../CLAUDE.md /stacks/%2e%2e/%2e%2e/CLAUDE.md /stacks/ /stacks /../../../etc/passwd; do
  c=$(get "$B$u"); ok "$u not served ($c)" $([ "$c" != 200 ] || ! grep -q -e 'root:' -e 'Project notes' "$T/body" && [ "$c" != 200 ] && echo 1 || echo 0); done
c=$(get "$B/api/resolve?components=intraday-writedown"); ok "resolve back -> 200 ($c)" $([ "$c" = 200 ] && echo 1 || echo 0)
cd "$RA_HOME" && git status --porcelain core components > "$T/git-before" 2>&1

"$RA_HOME/viz/viz.sh" -c '' -x tests/resolver/fixtures/probe -port "$P2" -o "$T/o2" > "$T/log2" 2>&1 & pids="$pids $!"
wait_up "$P2" || { echo "second server did not start"; cat "$T/log2"; exit 1; }
B=http://127.0.0.1:$P2
c=$(get "$B/stacks/local/stack.json"); ok "core + probe resolves ($c)" $([ "$c" = 200 ] && [ "$(has PROBE)" = 1 ] && echo 1 || echo 0)
c=$(get "$B/api/info.json"); ok "info lists the probe add-on, extra set" $([ "$(has '"probe"')" = 1 ] && [ "$(has 'fixtures/probe')" = 1 ] && echo 1 || echo 0)
c=$(get "$B/api/resolve?components=probe"); ok "naming the -x add-on in components keeps it attached ($c)" $([ "$c" = 200 ] && [ "$(get "$B/stacks/local/stack.json" >/dev/null; has PROBE)" = 1 ] && echo 1 || echo 0)

echo "viz-sh-test: $pass passed, $fail failed"
[ "$fail" = 0 ]
