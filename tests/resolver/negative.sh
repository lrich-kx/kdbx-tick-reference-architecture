#!/bin/bash
# tests/resolver/negative.sh — each negative/<case>/component.q, added to the core stack through
# -extra, must make resolve.q exit 1 with "resolve: ..." containing negative/<case>/expect. A case's stand-in role
# runs core/src/tick.q, which declares no @needs, so it needs no needs.q; the cases about needs have their own
# scripts, and tests/resolver/catalog.sh keeps their needs.q current (stale-needs' is stale on purpose).
# A case is an add-on here, so its refusal.json also names it (component, addon, dir); the block after the cases
# checks that, and that the record's stack is the stack without the add-on.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_HOME="$(cd "$HERE/../.." && pwd)"
export RESOLVER_TMP="$HERE/.tmp"
Q="${Q:-$HOME/.kx/bin/q}"
# shellcheck disable=SC1091
. "$HERE/stacks.sh"
pass=0; fail=0
run() (
  stack_env core
  stack_resolve "$HERE/out/negative" core local "$1" 2>&1 >/dev/null
)
# refusal.json (written beside the others when -out is given): its kind, its message (the one printed), and that no
# stack file was written. refusal_kind CASE gives the kind a case must have; any other case is `other.
refusal_kind() { case $1 in
  two-writers|writer-ext-differs) echo writers ;; unmet-need) echo unmet ;; cycle) echo cycle ;;
  reader-without-writer) echo reader ;; dup-port) echo port ;; many-zero) echo ambiguous ;;
  core-major) echo pin ;; stale-needs|needs-without-file) echo stale ;; *) echo other ;; esac; }
# refusal_check DIR KIND MSG — DIR/refusal.json is JSON of that kind whose message is MSG (the line after "resolve: ")
refusal_check() {
  [ -f "$1/refusal.json" ] || { echo "no refusal.json"; return 1; }
  ls "$1"/stack.json "$1"/stack.tsv "$1"/stack.env > /dev/null 2>&1 && { echo "a stack file was written"; return 1; }
  python3 -I - "$1/refusal.json" "$2" "$3" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); kind, msg = sys.argv[2], sys.argv[3]
assert d["kind"] == kind, "kind %s, wanted %s" % (d["kind"], kind)
assert d["message"] == msg, "message differs from the printed one"
assert isinstance(d["stack"]["instances"], list) and "capabilities" in d["stack"] and "components" in d["stack"]
PY
}
for d in "$HERE"/negative/*/; do
  c=$(basename "$d"); want=$(cat "$d/expect")
  msg=$(run "$d"); rc=$?
  line=$(echo "$msg" | grep '^resolve: ' | head -1)
  if [ "$rc" -eq 1 ] && echo "$msg" | grep -q "^resolve: " && echo "$msg" | grep -qi -- "$want"; then
    if why=$(refusal_check "$HERE/out/negative" "$(refusal_kind "$c")" "${line#resolve: }" 2>&1); then
      echo "PASS $c: $(echo "$line" | cut -c1-150)"; pass=$((pass+1))
    else echo "FAIL $c refusal.json: $why" | head -3; fail=$((fail+1)); fi
  else
    echo "FAIL $c (rc=$rc, wanted '$want'): $msg" | head -3; fail=$((fail+1))
  fi
done
# A refused add-on names itself (ticket 106): a refusal raised while an -extra dir loads carries `component`, `addon`
# and `dir`, the facts of its kind (`pin`: componentCore and core; `stale`: fix, the catalog.sh line; `missing`: no
# component.q), and `stack` is the stack resolved without that add-on, so a reader can draw the rest.
# addon_refusal LABEL KIND NAME EXTRA-DIRS [python assertions on d (the record), st (its stack), n (the instance
# names) and x (the first extra dir)]
addon_refusal() {
  local label=$1 kind=$2 name=$3 dirs=$4 more=${5:-} out="$HERE/out/negative-addon" msg rc
  # shellcheck disable=SC2086
  msg=$( cd "$RA_HOME"; stack_env iw; stack_resolve "$out" iw local $dirs 2>&1 >/dev/null ); rc=$?
  if [ "$rc" -eq 1 ] && python3 -I - "$out/refusal.json" "${msg#resolve: }" "$kind" "$name" "${dirs%% *}" "$more" "$RA_HOME" <<'PY'
import json, os, sys
d = json.load(open(sys.argv[1])); msg, kind, name, x, more, home = sys.argv[2:8]
x = x.rstrip("/")
assert d["message"] == msg.strip().splitlines()[0], "message differs from the printed one"
assert d["kind"] == kind, "kind %s, wanted %s" % (d["kind"], kind)
assert d["component"] == name and d["addon"] is True and d["dir"] == x, (d["component"], d["addon"], d["dir"])
st = d["stack"]; n = [i["name"] for i in st["instances"]]
assert {"TP", "RDB", "IDB", "GW"} <= set(n), "the stack without the add-on is not in the record: %s" % n
assert x in st["extras"] and name not in st["addons"] and name not in st["components"], (st["extras"], st["addons"])
assert not any(name in i["from"] for i in st["instances"])
exec(more)
assert not os.path.exists(os.path.dirname(sys.argv[1]) + "/stack.json")
PY
  then echo "PASS add-on refusal, $label: $kind, names $name"; pass=$((pass+1))
  else echo "FAIL add-on refusal, $label (rc=$rc): $msg" | cut -c1-300; fail=$((fail+1)); fi
}
addon_refusal "another core major" pin core-major "$HERE/negative/core-major" \
  'assert d["componentCore"] == "3.0.0" and d["core"] == open(home + "/core/VERSION").read().strip() and "fix" not in d'
addon_refusal "a stale needs.q" stale stale-needs "$HERE/negative/stale-needs" \
  'assert d["fix"] == "core/scripts/catalog.sh " + x and d["fix"] in d["message"], d["fix"]'
mkdir -p "$HERE/out/negative-nocomp"; rm -f "$HERE/out/negative-nocomp/component.q"
addon_refusal "a directory with no component.q" missing negative-nocomp "$HERE/out/negative-nocomp" 'assert "fix" not in d'
addon_refusal "a table that is not one" other not-a-table "$HERE/negative/not-a-table"
# the first refused add-on is the record, whatever is refused after it; an add-on that loads is in the stack
addon_refusal "then a second refusal" pin core-major "$HERE/negative/core-major $HERE/negative/two-writers $HERE/negative/stale-needs"
addon_refusal "beside one that loads" stale stale-needs "$HERE/negative/stale-needs $HERE/fixtures/probe" \
  'assert st["addons"] == {"probe": home + "/tests/resolver/fixtures/probe"} and "PROBE" in n, st["addons"]'
# An internal error after an add-on was refused is not hidden behind that refusal: the add-on's refusal is still the
# record and the first line, the error is printed after it and is the record's `note`. The fault is a stand-in: an
# add-on that breaks a resolver function as it loads (.res.order, which runs once every instance is built).
fa="$HERE/out/negative-fault"; rm -rf "$fa"; cp -R "$HERE/fixtures/probe" "$fa"
sed -i.bak 's/`probe;/`fault;/' "$fa/component.q"; rm -f "$fa/component.q.bak"
echo '.res.order:{[res] '"'"'"simulated fault"};' >> "$fa/component.q"
out="$HERE/out/negative-addon"
msg=$( cd "$RA_HOME"; stack_env iw; stack_resolve "$out" iw local "$HERE/negative/core-major" "$fa" 2>&1 >/dev/null ); rc=$?
if [ "$rc" -eq 1 ] && [ "$(echo "$msg" | grep -c '^resolve: internal error: simulated fault$')" = 1 ] && python3 -I - "$out/refusal.json" "$msg" <<'PY'
import json, os, sys
d = json.load(open(sys.argv[1])); lines = sys.argv[2].strip().splitlines()
assert lines[0] == "resolve: " + d["message"] and lines[1] == "resolve: internal error: simulated fault", lines
assert d["kind"] == "pin" and d["component"] == "core-major" and d["addon"] is True, d
assert d["note"] == "internal error: simulated fault", d.get("note")
assert not os.path.exists(os.path.dirname(sys.argv[1]) + "/stack.json")
PY
then echo "PASS an internal error after a refused add-on: the add-on's refusal is the record, the error is printed and is its note"; pass=$((pass+1))
else echo "FAIL an internal error after a refused add-on (rc=$rc): $msg" | cut -c1-400; fail=$((fail+1)); fi
msg=$( cd "$RA_HOME"; stack_env iw; stack_resolve "$out" iw local "$fa" 2>&1 >/dev/null ); rc=$?
if [ "$rc" -eq 1 ] && [ "$msg" = "resolve: internal error: simulated fault" ]; then
  echo "PASS an internal error with no refused add-on is printed as one"; pass=$((pass+1))
else echo "FAIL an internal error with no refused add-on (rc=$rc): $msg" | cut -c1-400; fail=$((fail+1)); fi
# the Envoy add-on (outside this repository, written against core 1.0.0), where a checkout of it is on this machine
ENVOY_RA="${ENVOY_RA:-$HOME/Documents/coding/gitlab-repos/kx-auth/.claude/worktrees/envoy-on-ra-resolver/public/demos/envoy-gateway-ra}"
if [ -f "$ENVOY_RA/component.q" ] && grep -q '\.comp\.core:"1\.' "$ENVOY_RA/component.q"; then
  addon_refusal "the Envoy add-on (core 1.0.0)" pin envoy-gateway-ra "$ENVOY_RA" 'assert d["componentCore"].startswith("1.")'
else echo "SKIP add-on refusal, the Envoy add-on: no checkout pinned to core 1 at $ENVOY_RA (set ENVOY_RA)"; fi
# a component of the repository refused as it loads is named too, and is no add-on: the stale-needs case, copied
# into a scratch repo's components/
sr=$(mktemp -d); mkdir -p "$sr/components"
for e in "$RA_HOME"/*; do [ "$(basename "$e")" = components ] || ln -s "$e" "$sr/"; done
for e in "$RA_HOME"/components/*; do ln -s "$e" "$sr/components/"; done
cp -R "$HERE/negative/stale-needs" "$sr/components/stale-needs"
msg=$(RA_HOME=$sr "$Q" "$sr/core/scripts/resolve.q" -out "$sr/out" -components stale-needs < /dev/null 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && python3 -I - "$sr/out/refusal.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["kind"] == "stale" and d["component"] == "stale-needs" and d["addon"] is False, d
assert d["dir"] == "$RA_HOME/components/stale-needs" and d["fix"] == "core/scripts/catalog.sh", (d["dir"], d["fix"])
PY
then echo "PASS a repository component's refusal names it: stale, addon false, fix core/scripts/catalog.sh"; pass=$((pass+1))
else echo "FAIL a repository component's refusal (rc=$rc): $msg" | cut -c1-300; fail=$((fail+1)); fi
rm -rf "$sr"
# iw-qs2 (intraday-writedown + query-scaling, RA_SCALE=2) is refused by the writer rule, which runs once every
# instance is resolved: refusal.json names the two writers and the setting, and carries the whole instance list
iwq() ( cd "$RA_HOME"; stack_env iw-qs2; stack_resolve "$HERE/out/negative-iw-qs2" iw-qs2 local 2>&1 >/dev/null )
msg=$(iwq); rc=$?
if python3 -I - "$HERE/out/negative-iw-qs2/refusal.json" "${msg#resolve: }" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["kind"] == "writers" and d["setting"] == "HDB_DIR", d["kind"]
assert d["message"] == sys.argv[2].strip()
n = [i["name"] for i in d["stack"]["instances"]]
assert d["instances"][0] in n and d["instances"][1] in n and len(n) == len(set(n)) > 10, n
assert {"RDB", "RDB_0", "RDB_1", "HDB_1", "QP_1"} <= set(n), n
r = [i for i in d["stack"]["instances"] if i["name"] == "RDB"][0]
assert r["replaces"] == "core" and "replaces" not in d["stack"]["instances"][0]
assert d["stack"]["components"] == ["intraday-writedown", "query-scaling"]
PY
then echo "PASS iw-qs2 refusal.json: writers, HDB_DIR, every instance listed"; pass=$((pass+1))
else echo "FAIL iw-qs2 refusal.json (rc=$rc): $msg" | cut -c1-200; fail=$((fail+1)); fi
# a stack that resolves removes a stale refusal.json from -out, and a refusal writes none without -out
mkdir -p "$HERE/out/negative-ok"; echo '{}' > "$HERE/out/negative-ok/refusal.json"
( cd "$RA_HOME"; stack_env core; "$Q" core/scripts/resolve.q -out "$HERE/out/negative-ok" -components "" < /dev/null >/dev/null 2>&1 )
rm -rf "$HERE/out/negative-nout"; mkdir -p "$HERE/out/negative-nout"
( cd "$RA_HOME"; stack_env core; "$Q" core/scripts/resolve.q -show -components nonesuch < /dev/null >/dev/null 2>&1 )
if [ ! -e "$HERE/out/negative-ok/refusal.json" ] && [ -f "$HERE/out/negative-ok/stack.json" ] && [ -z "$(ls "$HERE/out/negative-nout")" ]; then
  echo "PASS refusal.json: removed when a stack resolves, not written without -out"; pass=$((pass+1))
else echo "FAIL refusal.json: stale file kept, or written without -out"; fail=$((fail+1)); fi
# -env is gone: the caller sources the file (stack.sh -e), so the resolver refuses the flag and says so
msg=$("$Q" "$RA_HOME/core/scripts/resolve.q" -out "$HERE/out/negative" -env /dev/null < /dev/null 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && echo "$msg" | grep -q "^resolve: -env is gone: source the file"; then echo "PASS -env: $msg"; pass=$((pass+1))
else echo "FAIL -env (rc=$rc): $msg"; fail=$((fail+1)); fi
# no arguments: the usage, and exit 1
msg=$("$Q" "$RA_HOME/core/scripts/resolve.q" < /dev/null 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && echo "$msg" | grep -q "^resolve: usage: "; then echo "PASS no arguments: $msg" | cut -c1-150; pass=$((pass+1))
else echo "FAIL no arguments (rc=$rc): $msg"; fail=$((fail+1)); fi
# components that are not attachable, named explicitly: deploy and a template (_*)
for c in deploy _template; do
  msg=$("$Q" "$RA_HOME/core/scripts/resolve.q" -show -components "$c" < /dev/null 2>&1 >/dev/null); rc=$?
  if [ "$rc" -eq 1 ] && echo "$msg" | grep -q "^resolve: component $c is not attachable"; then echo "PASS -components $c: $msg" | cut -c1-150; pass=$((pass+1))
  else echo "FAIL -components $c (rc=$rc): $msg"; fail=$((fail+1)); fi
done
# components that require each other: a scratch repo of links to this one, plus two that form a cycle
cy=$(mktemp -d); mkdir -p "$cy/components"
for e in "$RA_HOME"/*; do [ "$(basename "$e")" = components ] || ln -s "$e" "$cy/"; done
for e in "$RA_HOME"/components/*; do ln -s "$e" "$cy/components/"; done
for p in "ring-a ring-b" "ring-b ring-a"; do set -- $p; mkdir "$cy/components/$1"
  printf '.comp.name:`$"%s";\n.comp.requires:enlist `$"%s";\n.comp.version:"0.1.0";\n.comp.core:"%s";\n.comp.modules:`symbol$();\n' \
    "$1" "$2" "$(cat "$RA_HOME/core/VERSION")" > "$cy/components/$1/component.q"; done
msg=$(RA_HOME=$cy "$Q" "$cy/core/scripts/resolve.q" -show -components ring-a < /dev/null 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && echo "$msg" | grep -q "^resolve: components require each other: ring-a -> ring-b -> ring-a"; then echo "PASS requires cycle: $msg" | cut -c1-150; pass=$((pass+1))
else echo "FAIL requires cycle (rc=$rc): $msg"; fail=$((fail+1)); fi
rm -rf "$cy"
# an add-on outside the repository (a copy of fixtures/probe in a scratch directory), with core/scripts/catalog.sh:
# a stale needs.q is refused by the resolver, which names the command; that command with -check fails, without it
# regenerates, and then both pass. A qdoc problem, and a component.q path that is not a file (a path relative to
# the repository, as an in-repo component writes it), are reported with the file and the line.
ao=$(cd "$(mktemp -d)" && pwd -P); cp -R "$HERE/fixtures/probe" "$ao/probe"; ap="$ao/probe"
cat_ao() { Q="$Q" bash "$RA_HOME/core/scripts/catalog.sh" "$@" "$ap" 2>&1; }
res_ao() { "$Q" "$RA_HOME/core/scripts/resolve.q" -show -extra "$ap" < /dev/null 2>&1 >/dev/null; }
sed -i.bak 's|^// @needs gateway$|// @needs gateway nowait|' "$ap/probe.q"; rm -f "$ap/probe.q.bak"
m1=$(res_ao); r1=$?; m2=$(cat_ao -check); r2=$?; m3=$(cat_ao); r3=$?; m4=$(cat_ao -check); r4=$?; m5=$(res_ao); r5=$?
if [ "$r1" -eq 1 ] && echo "$m1" | grep -qF "resolve: component probe: ./probe.q: its qdoc header has changed since needs.q was generated; run core/scripts/catalog.sh $ap" \
  && [ "$r2" -eq 1 ] && echo "$m2" | grep -qF "generate: $ap/needs.q: stale; run core/scripts/catalog.sh $ap" \
  && [ "$r3" -eq 0 ] && echo "$m3" | grep -qF "generate: wrote $ap/needs.q" && grep -qF '(`PROBE;"-gwPort";`gateway;0b;0b;0b;0b;`pull)' "$ap/needs.q" \
  && [ "$r4" -eq 0 ] && [ "$r5" -eq 0 ]; then
  echo "PASS add-on outside the repo, stale needs.q: refused, catalog.sh -check fails, catalog.sh regenerates, then both pass"; pass=$((pass+1))
else echo "FAIL add-on outside the repo, stale needs.q (rc $r1 $r2 $r3 $r4 $r5): $m1 | $m2 | $m3 | $m4 | $m5" | cut -c1-900; fail=$((fail+1)); fi
sed -i.bak 's|^// @needs gateway nowait$|// @needs gateway sideways|' "$ap/probe.q"; rm -f "$ap/probe.q.bak"
msg=$(cat_ao); rc=$?
if [ "$rc" -eq 1 ] && echo "$msg" | grep -qF "generate: $ap/probe.q:5: @needs gateway sideways: unknown word sideways" && ! echo "$msg" | grep -q "internal error"; then
  echo "PASS add-on outside the repo, qdoc problem: $(echo "$msg" | grep '^generate: ' | sed "s|$ao/||" | cut -c1-120)"; pass=$((pass+1))
else echo "FAIL add-on outside the repo, qdoc problem (rc=$rc): $msg" | cut -c1-600; fail=$((fail+1)); fi
cp "$HERE/fixtures/probe/probe.q" "$ap/probe.q"
sed -i.bak 's|\.comp\.dir,"/probe\.q"|"components/probe/probe.q"|' "$ap/component.q"; rm -f "$ap/component.q.bak"
msg=$(cat_ao); rc=$?
if [ "$rc" -eq 1 ] && echo "$msg" | grep -qF "generate: $ap/component.q:5: role PROBE's script components/probe/probe.q is not a file" \
  && echo "$msg" | grep -qF '.comp.dir,"/probe.q"' && ! echo "$msg" | grep -q "internal error"; then
  echo "PASS add-on outside the repo, a path relative to the repo: $(echo "$msg" | grep '^generate: ' | sed "s|$ao/||" | cut -c1-120)"; pass=$((pass+1))
else echo "FAIL add-on outside the repo, a path relative to the repo (rc=$rc): $msg" | cut -c1-600; fail=$((fail+1)); fi
rm -rf "$ao"
echo "---- negative: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
