#!/usr/bin/env bash
# units-check.sh -- render the iw stack (intraday-writedown) for every target and check units.json: it exists, has one
# unit per stack.json instance (named as the target names it), and the volumes hdb, idb and tplog with their writers
# and readers. Compose and Helm render a stack resolved with -hostMode service, systemd and supervisord one resolved
# with -hostMode local. Called by render-check.sh; runnable on its own.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
export RA_HOME=$(cd "$HERE/../.." && pwd)
Q=${Q:-$HOME/.kx/bin/q}; export Q
export RESOLVER_TMP=${RESOLVER_TMP:-$(mktemp -d "${TMPDIR:-/tmp}/units-check.XXXXXX")}
trap 'rm -rf "$RESOLVER_TMP"' EXIT
. "$HERE/stacks.sh"
FAILS=0
for mode in service local; do
  d="$RESOLVER_TMP/iw-$mode"
  ( stack_env iw "$mode"
    [ "$mode" = service ] && export HDB_DIR=/data/hdb TPLOG_DIR=/data/tplogs PROCESS_LOG_DIR=/data/proclogs IDB_DIR=/data/idb
    stack_resolve "$d" iw "$mode" ) >/dev/null 2>&1 || { echo "FAIL  units/resolve $mode"; exit 1; }
done
for t in compose helm systemd supervisord; do
  case $t in compose|helm) mode=service ;; *) mode=local ;; esac
  out="$RESOLVER_TMP/$t"
  log="$RESOLVER_TMP/$t.log"
  "$Q" "$RA_HOME/core/scripts/render.q" -in "$RESOLVER_TMP/iw-$mode" -target "$t" -out "$out" -project kdbx-tick </dev/null >"$log" 2>&1 &&
  python3 -I - "$RESOLVER_TMP/iw-$mode/stack.json" "$out/units.json" "$t" >>"$log" 2>&1 <<'PY'
import json, sys
stack, units, target = json.load(open(sys.argv[1])), json.load(open(sys.argv[2])), sys.argv[3]
inst = {i["name"]: i for i in stack["instances"]}
assert units["target"] == target and units["project"] == "kdbx-tick", (units["target"], units["project"])
u = {x["instance"]: x for x in units["units"]}
assert len(units["units"]) == len(u) == len(inst) and set(u) == set(inst), "one unit per instance"
assert [x["instance"] for x in units["units"]] == [i["name"] for i in stack["instances"]], "stack.json order"
kind = {"compose": "service", "helm": "Deployment", "systemd": "unit", "supervisord": "program"}[target]
for n, i in inst.items():
    x = u[n]
    assert x["kind"] == kind and x["expose"] == i["expose"], n
    want = {"compose": i["svc"], "helm": i["svc"], "systemd": "kdbx-tick-%s.service" % i["svc"],
            "supervisord": "kdbx-tick-%s" % i["svc"]}[target]
    assert x["unit"] == want, (n, x["unit"], want)
    if target in ("compose", "helm"):
        assert x["image"] and x["group"] == "kdbx-tick", n
    if target == "systemd":
        assert x["group"] == "kdbx-tick.target", n
    if target == "supervisord":
        assert "group" not in x, n
    ports = [i["port"]] if i.get("port") else []
    if target == "compose":
        ports = ports if i["expose"] in ("public", "loopback") else []
    assert x["ports"] == ports, (n, x["ports"], ports)
    if target == "helm":
        assert x["replicas"] == 1 and x["serviceType"] == ("LoadBalancer" if i["expose"] == "public" else "ClusterIP"), n
assert "ingress" not in units
v = {x["name"]: x for x in units["volumes"]}
assert set(v) == {"hdb", "idb", "tplog"}, set(v)
want = {"hdb": ("HDB_DIR", ["RDB"], ["HDB", "IDB", "CHAINED_RDB"]),
        "idb": ("IDB_DIR", ["RDB"], ["IDB", "CHAINED_RDB"]),
        "tplog": ("TPLOG_DIR", ["TP"], ["RDB", "CHAINED_RDB"])}
for n, (setting, w, r) in want.items():
    x = v[n]
    assert x["setting"] == setting and x["path"] == stack["env"][setting], (n, x)
    assert sorted(x["writers"]) == sorted(w) and sorted(x["readers"]) == sorted(r), (n, x["writers"], x["readers"])
    assert x["kind"] == {"compose": "named", "helm": "pvc"}.get(target, "host"), n
    if target == "helm":
        assert x["claim"] == "kdbx-tick-" + n and x["accessMode"] == "ReadWriteOnce" and x["size"], x
PY
  rc=$?; if [ $rc -eq 0 ]; then echo "PASS  units.json $t"; else echo "FAIL  units.json $t"; sed 's/^/        /' "$log" | tail -25; FAILS=$((FAILS+1)); fi
done
[ $FAILS -eq 0 ]
