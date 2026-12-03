#!/bin/bash
# viz/scripts/viz-sh-test.sh [PORT] — viz.sh end to end. Needs q and curl, and a built viz/dist (viz.sh builds it when
# npm is on PATH). Starts its servers on PORT and PORT+1, one after another, writes under a temporary directory (the
# per-user config directory included: KDBX_STACKS_CONFIG points there, so yours is never read or written), and kills
# only the servers it started.
#
# The start page: the model (/api/start.json), opening a composition at /api/open (a root stack, the command line's
# stack with more ticked, a refusal), the add-on repositories (register, list, remove, a missing one after a restart,
# who may ask and what is refused, viz.sh -r), stack files (viz.sh -f, Save and its refusals, the saved file reopened
# and read by stack.sh -f, also under viz.sh -e) and the commands a stack page offers.
#
# Then --live, on PORT+2 (the page) and PORT+3 (the bridge), against no stack: two stand-in q processes on PORT+10 and
# PORT+11 play an instance that serves /health, /ready and /metrics and one that serves none, and the other instances'
# ports (PORT+12..17) have no listener. Checks who may open the bridge's socket, what it sends, that it sends nothing
# without the token, that no process it or the server runs inherits the token, and that it stops with the server. The
# socket checks need a node with WebSocket (22 or later) and are skipped without one. Last, --live -f on the systemd
# runner (PORT+4 and PORT+5): the rendered stack has the stack file's settings.
set -u
RA_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PORT=${1:-5180}; P2=$((PORT+1))
T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/viz-sh-test.XXXXXX")" && pwd -P); pids=""
cleanup() { for p in $pids; do kill "$p" 2>/dev/null; done; rm -rf "$T"; }; trap cleanup EXIT
Q="${Q:-$HOME/.kx-modules/bin/q}"; [ -x "$Q" ] || Q=$(command -v q); export Q
PATH="$(dirname "$Q"):$PATH"; export PATH                      # stack.sh runs `q`
export KDBX_STACKS_CONFIG="$T/cfg"
unset RA_SCALE STACK_COMPONENTS STACK_ADDONS STACK_SCALE PROBE_PORT
pass=0; fail=0
ok() { if [ "$2" = 1 ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1"; fi; }
# get URL [curl args] — as the page asks: with X-Viz: 1, which /api/open and a refresh require; bare is without it
get() { curl -s -o "$T/body" -w '%{http_code}' --path-as-is -H 'X-Viz: 1' "$@"; }
bare() { curl -s -o "$T/body" -w '%{http_code}' --path-as-is "$@"; }
has() { grep -q -- "$1" "$T/body" && echo 1 || echo 0; }
ninst() { python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print(len(d.get("instances",d)) )' "$1"; }
# py EXPR — EXPR over d, the JSON in the last body; prints 1 when it is true
py() { python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print(1 if eval(sys.argv[2]) else 0)' "$T/body" "$1" 2>/dev/null || echo 0; }
val() { python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print(eval(sys.argv[2]))' "$T/body" "$1" 2>/dev/null; }
# post PATH JSON [curl args] — as the page sends it: JSON, with the page's own Origin
post() { local p=$1 j=$2; shift 2; curl -s -o "$T/body" -w '%{http_code}' -H 'Content-Type: application/json' -H "Origin: http://localhost:${B##*:}" "$@" -d "$j" "$B$p"; }
wait_up() { for _ in $(seq 1 60); do curl -s -o /dev/null "http://127.0.0.1:$1/api/info.json" && return 0; sleep 0.5; done; return 1; }
stop() { kill "$1" 2>/dev/null; for _ in $(seq 1 20); do curl -s -m 1 -o /dev/null "http://127.0.0.1:$2/api/info.json" || return 0; sleep 0.25; done; }
names() { grep -v -e '^    ' -e '^NAME ' -e '^resolve: ' | awk '{print $1}' | sort | tr '\n' ' '; }      # of stack.sh print
jnames() { python3 -c 'import json,sys;print(" ".join(sorted(i["name"] for i in json.load(open(sys.argv[1]))["instances"]))+" ")' "$1"; }
start=$(date +%s)

# what a builder has beside the repository: an add-on repository with one add-on at addons/probe, a copy of it in a
# worktree, one in a hidden directory and one under node_modules (not searched), and an add-on for another core major
PROBE="$RA_HOME/tests/resolver/fixtures/probe"
mkdir -p "$T/repo/addons" "$T/repo/worktrees/w1/addons" "$T/repo/.hidden" "$T/repo/node_modules" "$T/empty" "$T/gone"
cp -R "$PROBE" "$T/repo/addons/probe"; cp -R "$PROBE" "$T/repo/worktrees/w1/addons/probe"
for d in .hidden/hprobe node_modules/nprobe; do cp -R "$PROBE" "$T/repo/$d"; sed -i.bak "s/\`probe;/\`$(basename $d);/" "$T/repo/$d/component.q"; done
cp -R "$PROBE" "$T/repo/addons/writer"; sed -i.bak 's/`probe;/`writer;/' "$T/repo/addons/writer/component.q"; echo "(hsym \`\$\"$T/ran\") 0: enlist \"ran\";" >> "$T/repo/addons/writer/component.q"
cp -R "$PROBE" "$T/repo/addons/oldie"; sed -i.bak -e 's/`probe;/`oldie;/' -e 's/"2.0.0"/"1.0.0"/' "$T/repo/addons/oldie/component.q"
# an add-on whose directory is not its name: the resolver goes by .comp.name, and so must the page
cp -R "$PROBE" "$T/repo/addons/dir-of-named"; sed -i.bak 's/`probe;/`$"named-x";/' "$T/repo/addons/dir-of-named/component.q"
cd "$RA_HOME" && git status --porcelain core components config stacks > "$T/git-before" 2>&1

# ---- the start page, a composition, the command line's stack --------------------------------------------------------
"$RA_HOME/viz/viz.sh" -c intraday-writedown -port "$PORT" -o "$T/o1" > "$T/log1" 2>&1 & s1=$!; pids="$s1"
wait_up "$PORT" || { echo "server did not start"; cat "$T/log1"; exit 1; }
B=http://127.0.0.1:$PORT

c=$(get "$B/"); ok "/ is html ($c)" $([ "$c" = 200 ] && grep -qi '<html' "$T/body" && echo 1 || echo 0)
c=$(get "$B/stacks/index.json"); ok '/stacks/index.json is ["local"]' $([ "$c" = 200 ] && [ "$(tr -d ' \n' < "$T/body")" = '["local"]' ] && echo 1 || echo 0)
c=$(get "$B/stacks/local/stack.json"); n=$(ninst "$T/body"); ok "the command line's stack is stacks/local: 8 instances ($n)" $([ "$n" = 8 ] && echo 1 || echo 0)
c=$(get "$B/stacks/local/schemas.json"); ok "schemas.json served, with the idb tier ($c)" $([ "$c" = 200 ] && [ "$(has '"tiers":\["rdb","hdb","idb"\]')" = 1 ] && echo 1 || echo 0)
c=$(get "$B/api/info.json"); ok "info: local is intraday-writedown; query-scaling attachable, deploy and _template not" $(py '"intraday-writedown" in d["local"]["components"] and "query-scaling" in d["available"] and "deploy" not in d["available"] and "_template" not in d["available"] and d["local"]["addons"]==[] and d["repos"]==[]')
c=$(get "$B/api/start.json"); ok "start: the seven root stacks, from their snapshots ($c)" $(py '[r["name"] for r in d["roots"]]==["core","iw","qs2","iw-qs2","iw-qs3-dm","iw-qs3-dm-gpu","dm"] and not d["readOnly"]')
ok "start: iw resolves with 8 instances and exposes the gateway; iw-qs2 is refused (writers)" $(py '[(r["resolves"],r["instances"],r["exposed"]) for r in d["roots"] if r["name"]=="iw"]==[(True,8,["gateway"])] and [r["refusal"]["kind"] for r in d["roots"] if r["name"]=="iw-qs2"]==["writers"]')
ok "start: a component's name, directory and purpose, read from its card" $(py '[(c["dir"],c["purpose"][:6],sorted(c)) for c in d["components"] if c["name"]=="intraday-writedown"]==[("components/intraday-writedown","bounds",["copies","dir","name","purpose"])]')
ok "start: this core's version, and no repository yet" $(python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print(1 if d["core"]==open(sys.argv[2]).read().strip() and d["repos"]==[] and d["stackFiles"]==[] else 0)' "$T/body" "$RA_HOME/core/VERSION")
c=$(get "$B/api/open?stack=iw"); id=$(val 'd["id"]'); ok "open iw -> its own directory ($id)" $([ "$c" = 200 ] && [ "$(py 'd["resolved"] and d["components"]==["intraday-writedown"] and d["id"].startswith("c-")')" = 1 ] && echo 1 || echo 0)
c=$(get "$B/stacks/$id/stack.json"); cp "$T/body" "$T/iw1.json"; ok "... which is iw's snapshot, byte for byte" $(cmp -s "$T/body" "$RA_HOME/stacks/iw/stack.json" && echo 1 || echo 0)
c=$(get "$B/api/open?stack=iw"); ok "opening it again gives the same directory (reloading the URL redraws it)" $([ "$(val 'd["id"]')" = "$id" ] && get "$B/stacks/$id/stack.json" > /dev/null && cmp -s "$T/body" "$T/iw1.json" && echo 1 || echo 0)
for _ in $(seq 1 60); do c=$(get "$B/stacks/$id/deploy-pending"); [ "$c" = 200 ] || break; sleep 0.5; done   # rendered in the background
c=$(get "$B/stacks/$id/deploy/index.json"); ok "an opened composition has its deployment views, rendered after it opens ($c)" $([ "$c" = 200 ] && [ "$(py 'sorted(d)==["compose","helm","supervisord","systemd"]')" = 1 ] && get "$B/stacks/$id/deploy/compose/units.json" > /dev/null && echo 1 || echo 0)
c=$(get "$B/api/open?stack=qs2&c=intraday-writedown"); id=$(val 'd["id"]'); ok "open qs2 + intraday-writedown -> refused, at scale 2 ($c)" $([ "$c" = 200 ] && [ "$(py 'not d["resolved"] and d["scale"]=="2" and d["components"]==["query-scaling","intraday-writedown"]')" = 1 ] && echo 1 || echo 0)
c=$(get "$B/stacks/$id/refusal.json"); ok "... and it opens from its refusal record: kind writers, with the rows that resolved" $(py 'd["kind"]=="writers" and len(d["stack"]["instances"])>8 and "HDB_DIR" in d["message"]')
c=$(get "$B/stacks/$id/stack.json"); ok "... with no stack.json ($c)" $([ "$c" = 404 ] && echo 1 || echo 0)
c=$(get "$B/api/open?stack=local&c=query-api"); id=$(val 'd["id"]'); ok "open local + query-api keeps the command line's components ($c)" $(py 'd["resolved"] and d["components"]==["intraday-writedown","query-api"]')
c=$(get "$B/api/open?stack=local"); ok "open local alone is the command line's stack, not resolved again" $(py 'd["id"]=="local" and d["resolved"]')
c=$(get "$B/stacks/local/stack.json"); n=$(ninst "$T/body"); ok "... which other compositions left as it was ($n instances)" $([ "$n" = 8 ] && echo 1 || echo 0)
c=$(get "$B/api/open?stack=qs2&scale=3"); id=$(val 'd["id"]'); get "$B/stacks/$id/stack.json" > /dev/null; ok "scale= replaces the base's scale (HDB_2 exists)" $(has '"HDB_2"')
for u in 'stack=nope' 'stack=core&c=nope' 'stack=core&x=nope:probe' 'stack=core&x=/etc' 'stack=core&x=probe' 'stack=core&scale=0' 'stack=core&scale=x' 'stack=core&file=a' 'c=query-api' 'file=nope' 'file=../../etc/passwd' 'stack=..'; do
  c=$(get "$B/api/open?$u"); ok "open ?$u is refused ($c)" $([ "$c" = 400 ] || [ "$c" = 404 ] && echo 1 || echo 0); done
c=$(get "$B/api/open?stack=core&c=x;touch%20$T/pwn"); ok "a shell character in a name -> 400, nothing run ($c)" $([ "$c" = 400 ] && [ ! -e "$T/pwn" ] && echo 1 || echo 0)
c=$(get "$B/api/open?stack=core&x=a:\$(touch%20$T/pwn)"); ok "... also in an add-on's name ($c)" $([ "$c" = 400 ] && [ ! -e "$T/pwn" ] && echo 1 || echo 0)
c=$(get -H 'Origin: http://evil.example' "$B/api/open?stack=core"); ok "open from another site's page is refused ($c)" $([ "$c" = 403 ] && echo 1 || echo 0)
c=$(get -H 'Sec-Fetch-Site: cross-site' "$B/api/open?stack=core"); ok "... also when the browser says it is cross-site ($c)" $([ "$c" = 403 ] && echo 1 || echo 0)
c=$(get -H 'Host: evil.example' "$B/api/start.json"); ok "a request with a foreign Host is refused ($c)" $([ "$c" = 403 ] && echo 1 || echo 0)
# /api/open and a refresh are GETs that write and run registered code: taken only with X-Viz: 1, which a page elsewhere cannot send unasked
n0=$(ls "$T/o1/stacks" | wc -l | tr -d ' ')
c=$(bare "$B/api/open?stack=core&c=query-api"); ok "open without X-Viz: 1 is refused ($c)" $([ "$c" = 403 ] && echo 1 || echo 0)
c=$(bare -H "Origin: http://localhost:$PORT" -H 'Sec-Fetch-Site: same-origin' "$B/api/open?stack=core&c=query-api"); ok "... also with the page's own Origin ($c)" $([ "$c" = 403 ] && echo 1 || echo 0)
c=$(bare -H 'X-Viz: 0' "$B/api/open?stack=core&c=query-api"); ok "... and with another value of the header ($c)" $([ "$c" = 403 ] && echo 1 || echo 0)
ok "... and none of those resolved anything" $([ "$(ls "$T/o1/stacks" | wc -l | tr -d ' ')" = "$n0" ] && echo 1 || echo 0)
t0=$(cksum < "$T/o1/private/start.json"); echo '# touched' >> "$T/o1/private/start.json"
c=$(bare "$B/api/start.json?refresh=1"); ok "a refresh without X-Viz: 1 is refused, and the model is not built again ($c)" $([ "$c" = 403 ] && tail -1 "$T/o1/private/start.json" | grep -q '^# touched$' && echo 1 || echo 0)
c=$(get "$B/api/start.json?refresh=1"); ok "... and with it the model is built again ($c)" $([ "$c" = 200 ] && [ "$(cksum < "$T/o1/private/start.json")" = "$t0" ] && echo 1 || echo 0)
c=$(bare "$B/api/start.json"); ok "... the model itself, which changes nothing, needs no header ($c)" $([ "$c" = 200 ] && [ "$(py 'len(d["roots"])==7')" = 1 ] && echo 1 || echo 0)
for u in /../CLAUDE.md /%2e%2e/CLAUDE.md /stacks/../../CLAUDE.md /stacks/%2e%2e/%2e%2e/CLAUDE.md /stacks/ /stacks /../../../etc/passwd \
         /private/start.json /stacks/../private/addons.tsv /meta/local /stacks/../meta/local /api/../private/roots.tsv; do
  c=$(get "$B$u"); ok "$u not served ($c)" $([ "$c" != 200 ] && echo 1 || echo 0); done

# ---- add-on repositories ---------------------------------------------------------------------------------------------
R="{\"path\":\"$T/repo\"}"
c=$(curl -s -o "$T/body" -w '%{http_code}' -H 'Content-Type: application/json' -d "$R" "$B/api/repos"); ok "register with no Origin is refused ($c)" $([ "$c" = 403 ] && echo 1 || echo 0)
c=$(curl -s -o "$T/body" -w '%{http_code}' -H 'Content-Type: application/json' -H 'Origin: http://evil.example' -d "$R" "$B/api/repos"); ok "register from another site's page is refused ($c)" $([ "$c" = 403 ] && echo 1 || echo 0)
c=$(curl -s -o "$T/body" -w '%{http_code}' -H 'Content-Type: application/json' -H "Origin: http://localhost:$P2" -d "$R" "$B/api/repos"); ok "... also from a page on another local port ($c)" $([ "$c" = 403 ] && echo 1 || echo 0)
c=$(post /api/repos "$R" -H 'Host: evil.example'); ok "a non-loopback request to register is refused ($c)" $([ "$c" = 403 ] && echo 1 || echo 0)
c=$(curl -s -o "$T/body" -w '%{http_code}' -H "Origin: http://localhost:$PORT" -d "$R" "$B/api/repos"); ok "register as a form post (no preflight) is refused ($c)" $([ "$c" = 415 ] && echo 1 || echo 0)
c=$(get "$B/api/repos?path=$T/repo"); ok "register is not a GET ($c)" $([ "$c" = 404 ] && echo 1 || echo 0)
ok "... and none of those registered anything" $([ ! -e "$T/cfg/viz.json" ] && echo 1 || echo 0)
for j in '{"path":"repo"}' "{\"path\":\"$T/nonesuch\"}" "{\"path\":\"$T/repo/addons/probe/component.q\"}" '{"path":"https://example.com/x.git"}' '{"path":"git@example.com:x/y.git"}' '{}' '[1]' 'not json' "{\"path\":\"$T/repo\",\"name\":\"a/b\"}" "{\"path\":\"$T/repo\",\"name\":\"..\"}"; do
  c=$(post /api/repos "$j"); ok "register $j is refused ($c)" $([ "$c" = 400 ] && echo 1 || echo 0); done
c=$(post /api/repos "$R"); ok "register a directory -> named after it ($c)" $([ "$c" = 200 ] && [ "$(py 'd["name"]=="repo"')" = 1 ] && echo 1 || echo 0)
c=$(post /api/repos "$R"); ok "registering it again changes nothing ($c)" $([ "$c" = 200 ] && [ "$(grep -o '"name"' "$T/cfg/viz.json" | wc -l | tr -d ' ')" = 1 ] && echo 1 || echo 0)
c=$(post /api/repos "{\"path\":\"$T/empty\",\"name\":\"repo\"}"); ok "a name already taken is refused until another is given ($c)" $([ "$c" = 409 ] && [ "$(has 'choose another name')" = 1 ] && echo 1 || echo 0)
c=$(post /api/repos "{\"path\":\"$T/empty\",\"name\":\"bare\"}"); ok "... and taken under another name ($c)" $([ "$c" = 200 ] && echo 1 || echo 0)
c=$(post /api/repos "{\"path\":\"$T/gone\"}"); ok "a third repository ($c)" $([ "$c" = 200 ] && echo 1 || echo 0)
ok "viz.json in the config directory remembers the three, by name and path" $(python3 -c 'import json,sys;d=json.load(open(sys.argv[1]))["repositories"];print(1 if [(r["name"],r["path"]) for r in d]==[("repo",sys.argv[2]+"/repo"),("bare",sys.argv[2]+"/empty"),("gone",sys.argv[2]+"/gone")] else 0)' "$T/cfg/viz.json" "$T")
c=$(get "$B/api/start.json"); cp "$T/body" "$T/start1.json"
ok "start: the repository's add-ons, the worktree's copy listed once" $(py '[(r["name"],r["missing"],sorted(a["name"] for a in r["addons"])) for r in d["repos"]][0]==("repo",False,["named-x","oldie","probe","writer"]) and [a["copies"] for a in d["repos"][0]["addons"] if a["name"]=="probe"]==[2] and [a["dir"] for a in d["repos"][0]["addons"] if a["name"]=="probe"]==["addons/probe"]')
ok "start: nothing from a hidden directory or node_modules" $(py 'not any(a["name"] in ("hprobe","nprobe") for r in d["repos"] for a in r["addons"])')
ok "start: an add-on is listed with nothing that needs its component.q loaded" $(py 'all(sorted(a)==["copies","dir","name","purpose"] for a in d["repos"][0]["addons"])')
ok "start: ... under the name its component.q gives it (read as text), not its directory's" $(py '[(a["name"],a["dir"]) for a in d["repos"][0]["addons"] if "named" in a["dir"]]==[("named-x","addons/dir-of-named")]')
ok "start: listing ran no component.q (one that would write a file is listed, and the file is not there)" $([ "$(py 'any(a["name"]=="writer" for a in d["repos"][0]["addons"])')" = 1 ] && [ ! -e "$T/ran" ] && echo 1 || echo 0)
ok "start: a repository with no add-ons stays listed, empty" $(py '[(r["missing"],r["addons"]) for r in d["repos"] if r["name"]=="bare"]==[(False,[])]')
c=$(get "$B/api/open?stack=iw&x=repo:probe"); id=$(val 'd["id"]'); pc=$(val 'd["stackCommand"]'); pv=$(val 'd["vizCommand"]')
ok "open iw + repo:probe resolves with the add-on, named by repository and name ($c)" $([ "$(py 'd["resolved"]')" = 1 ] && [ "$(val 'd["addons"][0]')" = "$T/repo/addons/probe" ] && echo 1 || echo 0)
c=$(get "$B/stacks/$id/stack.json"); cp "$T/body" "$T/iwprobe.json"; ok "... PROBE is an instance, and stack.json says probe is an add-on" $(py 'any(i["name"]=="PROBE" for i in d["instances"]) and list(d["addons"])==["probe"]')
c=$(get "$B/api/open?stack=core&x=repo:oldie"); id=$(val 'd["id"]'); get "$B/stacks/$id/refusal.json" > /dev/null
ok "a refused add-on opens from its refusal record, which names it (kind pin) and holds the stack without it" $(py 'd["kind"]=="pin" and d["component"]=="oldie" and d["addon"] and d["componentCore"]=="1.0.0" and len(d["stack"]["instances"])==6')
c=$(get "$B/api/open?stack=core&x=repo:named-x"); id=$(val 'd["id"]'); get "$B/stacks/$id/stack.json" > /dev/null
ok "an add-on opens by that name, the one stack.json's addons holds (what the page's add-on marks match)" $(python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print(1 if d["addons"]=={"named-x":sys.argv[2]} and d["components"]==["named-x"] else 0)' "$T/body" "$T/repo/addons/dir-of-named")
c=$(get "$B/api/open?stack=core&x=repo:dir-of-named"); ok "... and not by its directory's name ($c)" $([ "$c" = 404 ] && echo 1 || echo 0)
rmdir "$T/gone"

# ---- the commands a stack page offers ----------------------------------------------------------------------------------
ok "the command to start iw + probe names the add-on's directory as registered" $([ "$pc" = "core/scripts/stack.sh up -c intraday-writedown -x $T/repo/addons/probe" ] && echo 1 || echo 0)
a=$(cd "$RA_HOME" && eval "${pc/ up/ print}" 2>&1 | names); ok "... and resolves to the stack on screen: $a" $([ -n "$a" ] && [ "$a" = "$(jnames "$T/iwprobe.json")" ] && echo 1 || echo 0)
ok "the command to draw it is viz.sh with the same flags" $([ "$pv" = "viz/viz.sh -c intraday-writedown -x $T/repo/addons/probe" ] && echo 1 || echo 0)
for s in core iw qs2 dm; do
  get "$B/api/open?stack=$s" > /dev/null; id=$(val 'd["id"]'); cmd=$(val 'd["stackCommand"]'); get "$B/stacks/$id/stack.json" > /dev/null
  a=$(cd "$RA_HOME" && eval "${cmd/ up/ print}" 2>&1 | names)
  ok "root stack $s: '$cmd' resolves to the stack on screen" $([ -n "$a" ] && [ "$a" = "$(jnames "$T/body")" ] && echo 1 || echo 0)
done
get "$B/api/open?stack=iw-qs3-dm" > /dev/null; ok "a root stack's other scale settings lead its command" $([ "$(val 'd["stackCommand"]')" = "VECTOR_HDB_COUNT=2 core/scripts/stack.sh up -c intraday-writedown,query-scaling,dual-mode -m 3" ] && echo 1 || echo 0)
get "$B/api/start.json" > /dev/null; ok "start.json carries each root stack's command too (the static pages show it)" $(py '[r["command"] for r in d["roots"] if r["name"]=="qs2"]==["core/scripts/stack.sh up -c query-scaling -m 2"]')

# ---- Save as a stack file -----------------------------------------------------------------------------------------------
S='{"stack":"iw","x":"repo:probe","name":"mine"}'
c=$(curl -s -o "$T/body" -w '%{http_code}' -H 'Content-Type: application/json' -H 'Origin: http://evil.example' -d "$S" "$B/api/save"); ok "save from another site's page is refused ($c)" $([ "$c" = 403 ] && [ ! -e "$T/cfg/mine.stack.env" ] && echo 1 || echo 0)
for n in '../x' 'a/b' '.x' '' 'a..b' 'x y'; do
  c=$(post /api/save "{\"stack\":\"iw\",\"name\":\"$n\"}"); ok "save as '$n' is refused ($c)" $([ "$c" = 400 ] && echo 1 || echo 0); done
c=$(post /api/save '{"stack":"iw","name":"x","repo":"nope"}'); ok "save into a repository is not offered ($c)" $([ "$c" = 400 ] && echo 1 || echo 0)
c=$(post /api/save '{"stack":"qs2","c":"intraday-writedown","name":"bad"}'); ok "a refused composition is not saved ($c)" $([ "$c" = 409 ] && [ ! -e "$T/cfg/bad.stack.env" ] && echo 1 || echo 0)
c=$(post /api/save "$S"); ok "save iw + probe to the config directory ($c)" $([ "$c" = 200 ] && [ -f "$T/cfg/mine.stack.env" ] && [ "$(val 'd["file"]')" = "$T/cfg/mine.stack.env" ] && echo 1 || echo 0)
ok "... its reply carries the command that starts it, and echoes no repo" $([ "$(val 'd["stackCommand"]')" = "core/scripts/stack.sh up -f $T/cfg/mine.stack.env" ] && [ "$(py '"repo" not in d')" = 1 ] && echo 1 || echo 0)
ok "... plain NAME=value lines: the components and the add-on's directory" $(grep -q '^STACK_COMPONENTS=intraday-writedown$' "$T/cfg/mine.stack.env" && grep -q '^STACK_ADDONS=\.\./repo/addons/probe$' "$T/cfg/mine.stack.env" && echo 1 || echo 0)
c=$(post /api/save "$S"); ok "saving over it asks first ($c)" $([ "$c" = 409 ] && [ "$(py 'd["exists"]')" = 1 ] && echo 1 || echo 0)
c=$(post /api/save '{"stack":"iw","x":"repo:probe","name":"mine","overwrite":true}'); ok "... and overwrites when told to ($c)" $([ "$c" = 200 ] && echo 1 || echo 0)
c=$(post /api/save '{"stack":"qs2","c":"query-api","scale":"3","name":"team","repo":"repo"}'); ok "... also a registered one: to the config directory only ($c)" $([ "$c" = 400 ] && [ ! -e "$T/repo/team.stack.env" ] && [ ! -e "$T/cfg/team.stack.env" ] && echo 1 || echo 0)
printf 'STACK_COMPONENTS=query-scaling,query-api\nSTACK_SCALE=3\n' > "$T/repo/team.stack.env"
# a stack file as a shell reads it: its STACK_ lines indented, `export` followed by several blanks or a tab
printf '  STACK_COMPONENTS=query-api\nexport   STACK_SCALE=1\n\texport\tSTACK_ADDONS=\n  export  PROBE_INTERVAL=333\n# a comment\nPROBE_PORT=5991\n' > "$T/repo/odd.stack.env"
printf 'STACK_COMPONENTS=query-api\nDATA_DIR="$(dirname "${BASH_SOURCE[0]}")/data"\n' > "$T/repo/here.stack.env"
c=$(get "$B/api/start.json?refresh=1"); ok "start: both stack files are listed, the repository's with its repository" $(py '[(f["name"],f["repo"],f["components"]) for f in d["stackFiles"]]==[("mine",None,["intraday-writedown"])] and [(f["name"],f["repo"],f["scale"]) for f in d["repos"][0]["stackFiles"] if f["name"]=="team"]==[("team","repo",3)]')
ok "start: a stack file's indented and export-spaced STACK_ lines are read as the shell reads them" $(py '[(f["components"],f["scale"],f["addons"]) for f in d["repos"][0]["stackFiles"] if f["name"]=="odd"]==[(["query-api"],1,[])]')
c=$(get "$B/api/open?file=mine"); id=$(val 'd["id"]'); fc=$(val 'd["stackCommand"]'); get "$B/stacks/$id/stack.json" > /dev/null
ok "the saved composition reopens the same stack.json" $(cmp -s "$T/body" "$T/iwprobe.json" && echo 1 || echo 0)
ok "... and its command is stack.sh -f the file" $([ "$fc" = "core/scripts/stack.sh up -f $T/cfg/mine.stack.env" ] && echo 1 || echo 0)
( cd /; . "$RA_HOME/core/scripts/stackfile.sh"; stackfile_load "$T/cfg/mine.stack.env" || exit 1
  "$Q" "$RA_HOME/core/scripts/resolve.q" -out "$T/sf" -components "$SF_COMPONENTS" -hostMode local ${SF_SCALE:+-scale "$SF_SCALE"} ${SF_ADDONS:+-extra "$SF_ADDONS"} < /dev/null > /dev/null 2>&1 )
ok "stack.sh -f's reader and the resolver give that stack.json from the saved file" $(cmp -s "$T/sf/stack.json" "$T/iwprobe.json" && echo 1 || echo 0)
a=$(cd / && "$RA_HOME/core/scripts/stack.sh" print -f "$T/cfg/mine.stack.env" 2>&1 | names); ok "stack.sh print -f the saved file: $a" $([ "$a" = "$(jnames "$T/iwprobe.json")" ] && echo 1 || echo 0)
c=$(get "$B/api/open?file=repo:team&c=intraday-writedown"); ok "a stack file is a base too: its components stand, a tick adds ($c)" $(py 'd["components"]==["query-scaling","query-api","intraday-writedown"] and d["scale"]=="3" and " -f " in d["stackCommand"] and " -c query-scaling,query-api,intraday-writedown" in d["stackCommand"]')
c=$(get "$B/api/open?file=repo:odd&x=repo:probe"); id=$(val 'd["id"]'); get "$B/stacks/$id/stack.json" > /dev/null; cp "$T/body" "$T/odd.json"
c=$(post /api/save '{"file":"repo:odd","x":"repo:probe","name":"odd2"}'); f="$T/cfg/odd2.stack.env"
ok "save over a base file with indented and export-spaced STACK_ lines ($c): none of them is copied" $([ "$c" = 200 ] && [ "$(grep -c 'STACK_COMPONENTS' "$f")" = 1 ] && [ "$(grep -c 'STACK_SCALE' "$f")" = 1 ] && [ "$(grep -c 'STACK_ADDONS' "$f")" = 1 ] && echo 1 || echo 0)
ok "... its settings are, and the composition is the file's last word" $(grep -q 'PROBE_INTERVAL=333' "$f" && grep -q '^PROBE_PORT=5991$' "$f" && [ "$(tail -3 "$f" | tr '\n' ' ')" = "STACK_COMPONENTS=query-api STACK_ADDONS=../repo/addons/probe STACK_SCALE=1 " ] && echo 1 || echo 0)
( cd /; . "$RA_HOME/core/scripts/stackfile.sh"; stackfile_load "$f" || exit 1
  "$Q" "$RA_HOME/core/scripts/resolve.q" -out "$T/sfo" -components "$SF_COMPONENTS" -hostMode local ${SF_SCALE:+-scale "$SF_SCALE"} ${SF_ADDONS:+-extra "$SF_ADDONS"} < /dev/null > /dev/null 2>&1 )
ok "... and stack.sh -f's reader and the resolver give the page's stack.json from it (PROBE on 5991)" $(cmp -s "$T/sfo/stack.json" "$T/odd.json" && grep -q '5991' "$T/odd.json" && echo 1 || echo 0)
c=$(post /api/save '{"file":"repo:here","name":"here2"}'); ok "a base file with a line that asks where its file is cannot move: not saved, and the line is named ($c)" $([ "$c" = 409 ] && [ "$(has 'BASH_SOURCE')" = 1 ] && [ ! -e "$T/cfg/here2.stack.env" ] && echo 1 || echo 0)

# ---- remove, and a repository whose directory has gone, after a restart ----------------------------------------------------
c=$(post /api/repos/remove '{"name":"bare"}'); ok "remove a repository ($c)" $([ "$c" = 200 ] && ! grep -q '"bare"' "$T/cfg/viz.json" && [ -d "$T/empty" ] && echo 1 || echo 0)
c=$(post /api/repos/remove '{"name":"bare"}'); ok "removing it twice says there is none ($c)" $([ "$c" = 404 ] && echo 1 || echo 0)
c=$(curl -s -o "$T/body" -w '%{http_code}' -H 'Content-Type: application/json' -d '{"name":"repo"}' "$B/api/repos/remove"); ok "remove with no Origin is refused ($c)" $([ "$c" = 403 ] && grep -q '"repo"' "$T/cfg/viz.json" && echo 1 || echo 0)
stop "$s1" "$PORT"
"$RA_HOME/viz/viz.sh" -port "$PORT" -o "$T/o1b" > "$T/log1b" 2>&1 & s1=$!; pids="$pids $s1"
wait_up "$PORT" || { echo "server did not restart"; cat "$T/log1b"; exit 1; }
c=$(get "$B/stacks/index.json"); ok "with no -c the server has no stack of its own" $([ "$(tr -d ' \n' < "$T/body")" = '[]' ] && get "$B/api/info.json" > /dev/null && [ "$(py 'd["local"] is None')" = 1 ] && echo 1 || echo 0)
c=$(get "$B/api/start.json"); ok "after a restart the repositories are remembered, the one whose directory has gone as missing" $(py '[(r["name"],r["missing"]) for r in d["repos"]]==[("repo",False),("gone",True)] and len(d["repos"][0]["addons"])==4')
c=$(post /api/repos/remove '{"name":"gone"}'); get "$B/api/start.json" > /dev/null; ok "... and removing it forgets it" $([ "$(py '[r["name"] for r in d["repos"]]==["repo"]')" = 1 ] && ! grep -q '"gone"' "$T/cfg/viz.json" && echo 1 || echo 0)
stop "$s1" "$PORT"
ok "the checkout's stack files and the test's own add-ons are as they were" $([ ! -e "$RA_HOME/config/team.stack.env" ] && [ -f "$T/repo/addons/probe/component.q" ] && echo 1 || echo 0)

# ---- viz.sh -x, -r and -f -------------------------------------------------------------------------------------------------
( cd "$RA_HOME" && exec viz/viz.sh -c '' -x tests/resolver/fixtures/probe -r "$T/empty" -r "fx=$T/repo/addons" -port "$P2" -o "$T/o2" ) > "$T/log2" 2>&1 & s2=$!; pids="$pids $s2"
wait_up "$P2" || { echo "second server did not start"; cat "$T/log2"; exit 1; }
B=http://127.0.0.1:$P2
c=$(get "$B/stacks/local/stack.json"); ok "core + probe resolves ($c)" $([ "$c" = 200 ] && [ "$(has PROBE)" = 1 ] && echo 1 || echo 0)
c=$(get "$B/api/info.json"); ok "info: local holds the -x add-on by name" $(py 'd["local"]["addons"]==["probe"] and d["local"]["components"]==[]')
ok "viz.sh -r registered both, one under the name given; the earlier one is still there" $(py '[r["name"] for r in d["repos"]]==["repo","empty","fx"]')
ok "... and says which directory it registered, and ran no component.q to list it" $(grep -q "viz: add-on repository fx: $T/repo/addons" "$T/log2" && [ ! -e "$T/ran" ] && echo 1 || echo 0)
c=$(get "$B/api/open?stack=local&c=query-api"); id=$(val 'd["id"]'); xc=$(val 'd["stackCommand"]'); get "$B/stacks/$id/stack.json" > /dev/null
ok "a tick on the command line's stack keeps its -x add-on attached" $(has '"PROBE"')
ok "... and the command names the add-on path viz.sh was given" $([ "$xc" = "core/scripts/stack.sh up -c query-api -x $RA_HOME/tests/resolver/fixtures/probe" ] && echo 1 || echo 0)
stop "$s2" "$P2"
c=$("$RA_HOME/viz/viz.sh" -r "repo=$T/repo/worktrees" -port "$P2" -o "$T/o2r" > "$T/log2r" 2>&1; echo $?); ok "viz.sh -r under a name already taken is refused ($c)" $([ "$c" = 1 ] && grep -q 'choose another name' "$T/log2r" && echo 1 || echo 0)
c=$("$RA_HOME/viz/viz.sh" -r "$T/repo/team.stack.env" -port "$P2" -o "$T/o2r" > "$T/log2r" 2>&1; echo $?); ok "viz.sh -r of something that is not a directory is refused ($c)" $([ "$c" = 1 ] && echo 1 || echo 0)

"$RA_HOME/viz/viz.sh" -f "$T/cfg/mine.stack.env" -port "$P2" -o "$T/o2f" > "$T/log2f" 2>&1 & s2=$!; pids="$pids $s2"
wait_up "$P2" || { echo "the -f server did not start"; cat "$T/log2f"; exit 1; }
c=$(get "$B/stacks/local/stack.json"); ok "viz.sh -f and stack.sh -f resolve the same stack.json" $(cmp -s "$T/body" "$T/sf/stack.json" && echo 1 || echo 0)
get "$B/api/open?stack=local" > /dev/null; ok "... and the page offers stack.sh -f the file" $([ "$(val 'd["stackCommand"]')" = "core/scripts/stack.sh up -f $T/cfg/mine.stack.env" ] && echo 1 || echo 0)
stop "$s2" "$P2"
"$RA_HOME/viz/viz.sh" -f "$T/cfg/mine.stack.env" -c query-api -x '' -m 1 -port "$P2" -o "$T/o2g" > "$T/log2g" 2>&1 & s2=$!; pids="$pids $s2"
wait_up "$P2" || { echo "the -f -c server did not start"; cat "$T/log2g"; exit 1; }
c=$(get "$B/stacks/local/stack.json"); ok "flags beside -f replace the file's lines (query-api, no add-on)" $([ "$(py 'd["components"]==["query-api"] and d["addons"]=={}')" = 1 ] && echo 1 || echo 0)
get "$B/api/open?stack=local" > /dev/null; ok "... and the command says so" $([ "$(val 'd["stackCommand"]')" = "core/scripts/stack.sh up -f $T/cfg/mine.stack.env -c query-api -x '' -m 1" ] && echo 1 || echo 0)
stop "$s2" "$P2"
printf 'STACK_COMPONENTS=query-api\nSTACK_ADDONS=nowhere\n' > "$T/broken.stack.env"
c=$("$RA_HOME/viz/viz.sh" -f "$T/broken.stack.env" -port "$P2" -o "$T/o2h" > "$T/log2h" 2>&1; echo $?); ok "viz.sh -f a file that names a missing add-on directory is refused, by the file's name ($c)" $([ "$c" = 1 ] && grep -q "Stack file $T/broken.stack.env" "$T/log2h" && echo 1 || echo 0)
c=$("$RA_HOME/viz/viz.sh" -f "$T/nonesuch.stack.env" -port "$P2" > "$T/log2h" 2>&1; echo $?); ok "viz.sh -f a file that is not there is refused ($c)" $([ "$c" = 1 ] && echo 1 || echo 0)

# ---- viz.sh -e: its settings apply to every stack the server resolves, and Save writes them into the file --------------
printf 'export PROBE_PORT=5993\n  export   STACK_SCALE=7\nPROBE_INTERVAL=444\n' > "$T/e.env"
"$RA_HOME/viz/viz.sh" -c query-api -e "$T/e.env" -port "$P2" -o "$T/o2e" > "$T/log2e" 2>&1 & s2=$!; pids="$pids $s2"
wait_up "$P2" || { echo "the -e server did not start"; cat "$T/log2e"; exit 1; }
c=$(get "$B/api/open?stack=local&x=repo:probe"); id=$(val 'd["id"]'); ec=$(val 'd["stackCommand"]'); get "$B/stacks/$id/stack.json" > /dev/null; cp "$T/body" "$T/e.json"
ok "under viz.sh -e the page's stack has -e's settings, and its command names -e" $(grep -q '5993' "$T/e.json" && [ "$ec" = "core/scripts/stack.sh up -c query-api -x $T/repo/addons/probe -e $T/e.env" ] && echo 1 || echo 0)
c=$(post /api/save '{"stack":"local","x":"repo:probe","name":"withenv"}'); f="$T/cfg/withenv.stack.env"; sc=$(val 'd["stackCommand"]')
ok "save under viz.sh -e writes -e's settings into the file, its STACK_ line left out ($c)" $([ "$c" = 200 ] && grep -q '^export PROBE_PORT=5993$' "$f" && grep -q '^PROBE_INTERVAL=444$' "$f" && ! grep -q 'STACK_SCALE' "$f" && echo 1 || echo 0)
ok "... so the command shown after saving needs no -e" $([ "$sc" = "core/scripts/stack.sh up -f $f" ] && echo 1 || echo 0)
( cd /; . "$RA_HOME/core/scripts/stackfile.sh"; stackfile_load "$f" || exit 1
  "$Q" "$RA_HOME/core/scripts/resolve.q" -out "$T/sfe" -components "$SF_COMPONENTS" -hostMode local ${SF_SCALE:+-scale "$SF_SCALE"} ${SF_ADDONS:+-extra "$SF_ADDONS"} < /dev/null > /dev/null 2>&1 )
ok "... stack.sh -f's reader and the resolver give the page's stack.json from the saved file alone" $(cmp -s "$T/sfe/stack.json" "$T/e.json" && echo 1 || echo 0)
a=$(cd / && eval "$RA_HOME/${sc/ up/ print}" 2>&1 | names); ok "... and that command resolves to the stack on screen: $a" $([ -n "$a" ] && [ "$a" = "$(jnames "$T/e.json")" ] && echo 1 || echo 0)
a=$(cd / && "$RA_HOME/core/scripts/stack.sh" print -f "$f" 2>&1 | grep -c '^PROBE  *5993'); ok "... with the add-on on the port -e gave" $([ "$a" = 1 ] && echo 1 || echo 0)
stop "$s2" "$P2"
ok "the user's own config directory was never used" $([ -f "$T/cfg/viz.json" ] && echo 1 || echo 0)

# ---- --live -----------------------------------------------------------------------------------------------------
P3=$((PORT+2)); PB=$((PORT+3)); I0=$((PORT+10))
{ printf 'export %s\n' "PROCESS_LOG_DIR=$T/proclogs" "HDB_DIR=$T/hdb" "TPLOG_DIR=$T/tplogs" "IDB_DIR=$T/idb" METRICS_ENABLED=1 \
    "TICK_PORT=$I0" "RDB_PORT=$((I0+1))" "HDB_PORT=$((I0+2))" "GW_PORT=$((I0+3))" "FH_PORT=$((I0+4))" "IDB_PORT=$((I0+5))" "RTE_PORT=$((I0+6))" "CHAINED_RDB_PORT=$((I0+7))"; } > "$T/live.env"
# a stand-in for an instance with METRICS_ENABLED=1 (the TP's port), and one that answers HTTP with no such routes (the RDB's)
cat > "$T/stub.q" <<'EOF'
.z.ph:{[x] p:first "?" vs first x;
  $[p~"health";.h.hn["200 OK";`txt;"ok\n"]; p~"ready";.h.hn["200 OK";`txt;"ready\n"];
    p~"metrics";.h.hn["200 OK";`txt;"# TYPE kdbx_tick_up gauge\nkdbx_tick_up{proc=\"TP\"} 1\nkdbx_tick_tp_day{proc=\"TP\"} 20790\n"];
    .h.hn["404 Not Found";`txt;"not found\n"]]};
.z.pp:{[x] -2 "POST"; exit 3};            / the bridge only reads: a POST ends the stand-in, and the test sees it gone
.z.pg:{[x] -2 "IPC"; exit 3}; .z.ps:{[x] -2 "IPC"; exit 3};
EOF
printf '.z.ph:{[x] .h.hn["404 Not Found";`txt;"not found\\n"]};\n' > "$T/plain.q"
"$Q" "$T/stub.q" -p "127.0.0.1:$I0" < /dev/null > "$T/stub.log" 2>&1 & stub=$!; pids="$pids $stub"
"$Q" "$T/plain.q" -p "127.0.0.1:$((I0+1))" < /dev/null > "$T/plain.log" 2>&1 & pids="$pids $!"
# every q the live server and its bridge run goes through a wrapper that notes whether it was handed the bridge's token
mkdir -p "$T/wrap"
cat > "$T/wrap/q" <<'EOF'
#!/bin/bash
if [ -n "${VIZ_LIVE_TOKEN-}" ]; then t=token; else t=none; fi
printf '%s %s\n' "$t" "$*" >> "$QWRAP_LOG"
exec "$REALQ" "$@"
EOF
chmod +x "$T/wrap/q"
QWRAP_LOG="$T/qwrap.log" REALQ="$Q" Q="$T/wrap/q" PATH="$T/wrap:$PATH" "$RA_HOME/viz/viz.sh" --live -c intraday-writedown -e "$T/live.env" -port "$P3" -live-port "$PB" -o "$T/o3" > "$T/log3" 2>&1 & live=$!; pids="$pids $live"
wait_up "$P3" || { echo "live server did not start"; cat "$T/log3"; exit 1; }
B=http://127.0.0.1:$P3; W=http://127.0.0.1:$PB
UP='-H Connection:\ Upgrade -H Upgrade:\ websocket -H Sec-WebSocket-Version:\ 13 -H Sec-WebSocket-Key:\ dGhlIHNhbXBsZSBub25jZQ=='
upg() { eval curl -s -m 3 -o /dev/null -w '%{http_code}' $UP '"$@"'; }
for _ in $(seq 1 20); do [ "$(curl -s -m 2 -o /dev/null -w '%{http_code}' "$W/")" = 404 ] && break; sleep 0.5; done
c=$(get "$B/api/info.json"); ok "live: info carries the bridge's port, a 32-hex token and the runner" $([ "$(python3 -c 'import json,sys,re;d=json.load(open(sys.argv[1]))["live"];print(d["port"]==int(sys.argv[2]) and bool(re.fullmatch("[0-9a-f]{32}",d["token"])) and d["runner"]=="bash")' "$T/body" "$PB")" = True ] && echo 1 || echo 0)
tok=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["live"]["token"])' "$T/body")
c=$(get "$B/api/open?stack=local&c=query-scaling"); ok "live: composing is refused ($c)" $([ "$c" = 409 ] && echo 1 || echo 0)
c=$(get "$B/api/open?stack=local"); ok "live: the stack that runs opens ($c)" $([ "$c" = 200 ] && [ "$(py 'd["id"]=="local"')" = 1 ] && echo 1 || echo 0)
c=$(get "$B/stacks/local/stack.json"); n=$(ninst "$T/body"); ok "live: the stack is drawn ($n instances)" $([ "$n" = 8 ] && echo 1 || echo 0)
for u in /live/stack.env /stacks/../live/stack.env /stacks/local/stack.env /live/poll/poll.cfg /live/bridge.log; do
  c=$(get "$B$u"); ok "live: $u is not served ($c)" $([ "$c" != 200 ] && echo 1 || echo 0); done
ok "live: the token is not in the bridge's log or the server's" $(! grep -q "$tok" "$T/o3/live/bridge.log" "$T/log3" && echo 1 || echo 0)
c=$(curl -s -m 3 -o /dev/null -w '%{http_code}' "$W/"); ok "bridge: a GET is not served ($c)" $([ "$c" = 404 ] && echo 1 || echo 0)
c=$(curl -s -m 3 -o /dev/null -w '%{http_code}' -X POST -d x "$W/"); ok "bridge: a POST is refused ($c)" $([ "$c" = 405 ] && echo 1 || echo 0)
c=$(upg -H "Host: evil.example" "$W/"); ok "bridge: an upgrade with a foreign Host is refused ($c)" $([ "$c" = 403 ] && echo 1 || echo 0)
c=$(upg -H "Host: 127.0.0.1.evil.example:$PB" "$W/"); ok "bridge: ... also a name that starts like the loopback ($c)" $([ "$c" = 403 ] && echo 1 || echo 0)
c=$(upg -H "Host;" "$W/"); ok "bridge: ... an empty Host ($c)" $([ "$c" = 403 ] && echo 1 || echo 0)
c=$(upg -H "Host: x" "$W/"); ok "bridge: ... and a one-character Host ($c)" $([ "$c" = 403 ] && echo 1 || echo 0)
c=$(upg -H "Origin: x" "$W/"); ok "bridge: ... and a one-character Origin ($c)" $([ "$c" = 403 ] && echo 1 || echo 0)
c=$(upg -H "Origin: http://evil.example" "$W/"); ok "bridge: an upgrade from another site's page is refused ($c)" $([ "$c" = 403 ] && echo 1 || echo 0)
c=$(upg -H "Origin: http://localhost:$((P3+50))" "$W/"); ok "bridge: ... also from another local port ($c)" $([ "$c" = 403 ] && echo 1 || echo 0)
c=$(upg -H "Origin: http://localhost:$P3" "$W/"); ok "bridge: the page's own upgrade is accepted ($c)" $([ "$c" = 101 ] && echo 1 || echo 0)
if command -v lsof > /dev/null; then
  l=$(lsof -nP -iTCP:"$PB" -sTCP:LISTEN 2>/dev/null | awk 'NR>1{print $9}' | sort -u | tr '\n' ' ')
  ok "bridge: it listens on the loopback only ($l)" $([ "$l" = "127.0.0.1:$PB " ] && echo 1 || echo 0)
else echo "skip the bridge's listening address: no lsof"; fi
if node -e 'process.exit(typeof WebSocket === "function" ? 0 : 1)' 2>/dev/null; then
  cat > "$T/ws.mjs" <<'EOF'
// node ws.mjs PORT FIRST-MESSAGE SECONDS -> one JSON line: what the socket received
const [port, first, secs] = process.argv.slice(2);
const got = [];
const ws = new WebSocket(`ws://127.0.0.1:${port}/`);
let closed = false;
ws.onopen = () => ws.send(first);
ws.onmessage = e => got.push(JSON.parse(e.data));
ws.onclose = () => { closed = true; };
ws.onerror = () => {};
setTimeout(() => {
  const s = got.filter(m => m.type === 'sample').pop(), h = got.find(m => m.type === 'hello'), u = got.find(m => m.type === 'units');
  console.log(JSON.stringify({ n: got.length, closed, hello: h ?? null, units: u ? { runner: u.runner, error: u.error, n: Object.keys(u.units).length } : null,
    states: s ? Object.fromEntries(Object.entries(s.instances).map(([k, v]) => [k, v.state])) : null, tp: s ? s.instances.TP.metrics : null,
    details: s ? Object.fromEntries(Object.entries(s.instances).map(([k, v]) => [k, v.detail])) : null }));
  process.exit(0);
}, Number(secs) * 1000);
EOF
  j() { python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));print(eval(sys.argv[2]))' "$T/ws.json" "$1" 2>/dev/null; }
  node "$T/ws.mjs" "$PB" '{"token":"00000000000000000000000000000000"}' 3 > "$T/ws.json"
  ok "bridge: a socket with a wrong token receives nothing and is closed" $([ "$(j 'd["n"]==0 and d["closed"]')" = True ] && echo 1 || echo 0)
  node "$T/ws.mjs" "$PB" 'hello' 3 > "$T/ws.json"
  ok "bridge: a socket that says anything else receives nothing and is closed" $([ "$(j 'd["n"]==0 and d["closed"]')" = True ] && echo 1 || echo 0)
  node "$T/ws.mjs" "$PB" "{\"token\":\"$tok\"}" 5 > "$T/ws.json"
  ok "bridge: with the token, hello names the runner and the 8 instances" $([ "$(j 'd["hello"]["runner"]=="bash" and len(d["hello"]["instances"])==8 and d["hello"]["tls"]==False and d["hello"]["prefix"]=="kdbx_tick_"')" = True ] && echo 1 || echo 0)
  ok "bridge: an instance that serves /ready and /metrics is ready, with its exposition" $([ "$(j 'd["states"]["TP"]=="ready" and "kdbx_tick_tp_day" in d["tp"]')" = True ] && echo 1 || echo 0)
  ok "bridge: an instance that answers without /health serves no metrics, and says so" $([ "$(j 'd["states"]["RDB"]=="nometrics" and "METRICS_ENABLED" in d["details"]["RDB"]')" = True ] && echo 1 || echo 0)
  ok "bridge: an instance with no listener is dead" $([ "$(j 'all(d["states"][k]=="dead" for k in ("HDB","GW","FH","IDB","RTE","CHAINED_RDB"))')" = True ] && echo 1 || echo 0)
  ok "bridge: the unit report says no stack is installed (stack.sh summary's own words)" $([ "$(j 'd["units"]["runner"]=="bash" and d["units"]["n"]==0 and "No stack installed" in d["units"]["error"]')" = True ] && echo 1 || echo 0)
  ok "bridge: it only read: the stand-in instance saw no POST and no q IPC" $(kill -0 "$stub" 2>/dev/null && [ ! -s "$T/stub.log" ] && echo 1 || echo 0)
  ok "bridge: nothing was created where the stack keeps its state" $([ ! -e "$T/proclogs" ] && [ ! -e "$T/hdb" ] && [ ! -e "$T/tplogs" ] && [ ! -e "$T/idb" ] && echo 1 || echo 0)
else
  echo "skip the bridge's socket checks: no node with WebSocket (22 or later) on PATH"
fi
ok "live: the server and the bridge were handed the token; no q either of them ran was (start.q, the resolver under stack.sh summary)" $(grep -q '^token .*serve\.q' "$T/qwrap.log" && grep -q '^token .*bridge\.q' "$T/qwrap.log" && grep -q '^none .*start\.q' "$T/qwrap.log" && ! grep '^token' "$T/qwrap.log" | grep -v -e 'serve\.q' -e 'bridge\.q' | grep -q . && echo 1 || echo 0)
kill "$live" 2>/dev/null
gone=0; for _ in $(seq 1 16); do curl -s -m 1 -o /dev/null "$W/" || { gone=1; break; }; sleep 0.5; done
ok "bridge: it stops when the server does" $gone
c=$("$RA_HOME/viz/viz.sh" --live -runner nope -c '' -o "$T/o4" > "$T/log4" 2>&1; echo $?); ok "live: an unknown -runner is refused before anything starts ($c)" $([ "$c" = 1 ] && grep -q "runner" "$T/log4" && echo 1 || echo 0)
c=$("$RA_HOME/viz/viz.sh" --live -runner compose -project 'a;b' -c '' -o "$T/o4" > "$T/log4" 2>&1; echo $?); ok "live: a -project that is not a name is refused ($c)" $([ "$c" = 1 ] && echo 1 || echo 0)
c=$("$RA_HOME/viz/viz.sh" --live -runner kubernetes -prometheus 'http://x/$(id)' -c '' -o "$T/o4" > "$T/log4" 2>&1; echo $?); ok "live: a -prometheus with shell characters is refused ($c)" $([ "$c" = 1 ] && echo 1 || echo 0)
# the program an adapter runs is a name or a path: one with a space would carry arguments past the fixed verb
c=$(VIZ_OUT="$T/o3" VIZ_LIVE_TOKEN=0123456789abcdef0123456789abcdef VIZ_LIVE_DOCKER='docker system' "$Q" "$RA_HOME/viz/scripts/bridge.q" < /dev/null > "$T/log4" 2>&1; echo $?)
ok "bridge: a program setting with a space (an argument) is refused ($c)" $([ "$c" = 1 ] && grep -q "not a usable program" "$T/log4" && echo 1 || echo 0)
# --live -f on a runner that renders: the stack file's settings reach the rendered stack, and -e's override them
P5=$((PORT+4)); P6=$((PORT+5))
printf 'STACK_COMPONENTS=intraday-writedown\nMETRICS_ENABLED=1\nGW_PORT=%s\nRDB_PORT=%s\n' "$((I0+23))" "$((I0+24))" > "$T/lf.stack.env"
printf 'export RDB_PORT=%s\n' "$((I0+25))" > "$T/lf.env"
"$RA_HOME/viz/viz.sh" --live -runner systemd -f "$T/lf.stack.env" -e "$T/lf.env" -port "$P5" -live-port "$P6" -o "$T/o5" > "$T/log5" 2>&1 & s5=$!; pids="$pids $s5"
if wait_up "$P5"; then
  B=http://127.0.0.1:$P5
  port_of() { python3 -c 'import json,sys;print([i["port"] for i in json.load(open(sys.argv[1]))["instances"] if i["name"]==sys.argv[2]][0])' "$T/body" "$1" 2>/dev/null; }
  c=$(get "$B/stacks/local/deploy/systemd/stack.json"); g=$(port_of GW); r=$(port_of RDB)
  ok "live -f on systemd: the rendered stack has the stack file's settings (GW on $g), -e's over them (RDB on $r)" $([ "$g" = "$((I0+23))" ] && [ "$r" = "$((I0+25))" ] && echo 1 || echo 0)
  c=$(get "$B/stacks/local/stack.json"); ok "... as the drawn stack has" $([ "$(port_of GW)" = "$((I0+23))" ] && [ "$(port_of RDB)" = "$((I0+25))" ] && echo 1 || echo 0)
  c=$(get "$B/stacks/local/deploy/systemd/units.json"); ok "... with units.json beside it ($c)" $([ "$c" = 200 ] && echo 1 || echo 0)
else ok "live -f on systemd: the server started: $(tail -3 "$T/log5" | tr '\n' ' ')" 0; fi
stop "$s5" "$P5"
for _ in $(seq 1 16); do curl -s -m 1 -o /dev/null "http://127.0.0.1:$P6/" || break; sleep 0.5; done   # its bridge follows it
cd "$RA_HOME" && git status --porcelain core components config stacks > "$T/git-after" 2>&1
ok "the checkout's core, components, config and stacks are as they were" $(cmp -s "$T/git-before" "$T/git-after" && echo 1 || echo 0)

echo "viz-sh-test: $pass passed, $fail failed"
[ "$fail" = 0 ]
