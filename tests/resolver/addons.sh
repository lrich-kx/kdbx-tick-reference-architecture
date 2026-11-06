#!/bin/bash
# tests/resolver/addons.sh — stacks 7 and 9: out-of-repo add-ons resolved on top of the reference stacks.
#
#   7  iw-qs2 + kx-auth-envoy      the auth add-on's q side: one extension of the GW (a file, an arg, env,
#                                   mounts, a healthcheck and loopback exposure), and nothing else
#   9  core / iw-qs2 + gpu-runtime + gpu-rte
#                                   a GPU RTE added to any topology: exactly one added row, every other
#                                   instance byte-identical; a second extension changing its resources is refused
#
# Usage: bash tests/resolver/addons.sh        (exits non-zero on any failed check)

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_HOME="$(cd "$HERE/../.." && pwd)"
export RESOLVER_TMP="$HERE/.tmp"
Q="${Q:-$HOME/.kx/bin/q}"
FIX="$HERE/fixtures"
. "$HERE/stacks.sh"

# resolve OUT BASE HOSTMODE [extra-dir...]: BASE's settings, plus the extras
resolve() (
  out=$1 base=$2 mode=$3; shift 3
  stack_env "$base" "$mode"
  stack_resolve "$HERE/out/$out" "$base" "$mode" "$@"
)

fails=0
check() { if [ "$1" = 0 ]; then echo "  ok    $2"; else echo "  FAIL  $2"; fails=$((fails+1)); fi; }

echo "── stack 7: iw-qs2 + kx-auth-envoy ──"
resolve addon-auth iw-qs2 local "$FIX/kx-auth-envoy" >/dev/null 2>"$HERE/out/.err"; check $? "resolves (local)"
resolve addon-auth-svc iw-qs2 service "$FIX/kx-auth-envoy" >/dev/null 2>>"$HERE/out/.err"; check $? "resolves (service)"
python3 - "$HERE/out/addon-auth/stack.json" "$HERE/out/addon-auth-svc/stack.json" <<'EOF'
import json, sys
loc, svc = (json.load(open(p)) for p in sys.argv[1:3])
by = lambda j: {r["name"]: r for r in j["instances"]}
L, S = by(loc), by(svc)
def ok(cond, msg):
    print(("  ok    " if cond else "  FAIL  ") + msg)
    return 0 if cond else 1
f = 0
gw = L["GW"]
f += ok(gw["load"][-1].endswith("/auth-ext.q") and gw["env"]["RA_EXT_GW"].split()[-1].endswith("/auth-ext.q"),
        "the GW loads auth-ext.q last, after the RA's own GW extensions: " + " ".join(x.split("/")[-3] for x in gw["load"]))
f += ok(not any(k.startswith("RA_EXT_EARLY_") for r in L.values() for k in r["env"]), "no instance carries an RA_EXT_EARLY_ variable (the stage is gone)")
f += ok("--nocompile" in gw["cmd"], "the GW carries the add-on's arg (--nocompile)")
f += ok(gw["from"][-1] == "kx-auth-envoy", "-show names the add-on among the GW's contributors: " + ",".join(gw["from"]))
f += ok(gw["expose"] == "loopback" and L["REST_GW_0"]["expose"] == "public", "the GW is loopback only; the REST adapters keep their own exposure")
f += ok(gw["ready"][0] == "cmd" and any(m.endswith("/q-scripts:rw") for m in gw["mounts"]), "the GW gets the add-on's healthcheck and mounts")
f += ok(gw["env"].get("DEMO_USERPASS", "").endswith("/.run/userpass") and S["GW"]["env"] == gw["env"], "the GW gets the add-on's env, the same in both host modes")
sys.exit(f)
EOF
check $? "stack 7 assertions"
resolve addon-base iw-qs2 local >/dev/null 2>>"$HERE/out/.err"
python3 - "$HERE/out/addon-base/stack.json" "$HERE/out/addon-auth/stack.json" <<'EOF'
import json, sys
B, A = ({r["name"]: r for r in json.load(open(p))["instances"]} for p in sys.argv[1:3])
added = sorted(set(A) - set(B)); removed = sorted(set(B) - set(A))
changed = sorted(n for n in set(A) & set(B) if json.dumps(A[n], sort_keys=True) != json.dumps(B[n], sort_keys=True))
ok = not added and not removed and changed == ["GW"]
print(("  ok    " if ok else "  FAIL  ") + "the add-on adds %s and changes only %s; every other instance is byte-identical" % (added or "nothing", changed))
sys.exit(0 if ok else 1)
EOF
check $? "stack 7 blast radius"

echo "── stack 9: a GPU RTE added to core and to iw-qs2 ──"
for base in core iw-qs2; do
  resolve "$base-base" "$base" local >/dev/null 2>>"$HERE/out/.err"
  resolve "$base-gpurte" "$base" local "$FIX/gpu-runtime" "$FIX/gpu-rte" >/dev/null 2>>"$HERE/out/.err"; check $? "$base + gpu-rte resolves"
  added=$(comm -13 <(cut -f1,4,5 "$HERE/out/$base-base/stack.tsv" | sort) <(cut -f1,4,5 "$HERE/out/$base-gpurte/stack.tsv" | sort) | cut -f1 | tr '\n' ' ')
  removed=$(comm -23 <(cut -f1,4,5 "$HERE/out/$base-base/stack.tsv" | sort) <(cut -f1,4,5 "$HERE/out/$base-gpurte/stack.tsv" | sort) | cut -f1 | tr '\n' ' ')
  [ "$added" = "RTE_GPU " ] && [ -z "$removed" ]; check $? "$base: exactly one row added (${added:-none}), none changed (${removed:-none})"
done
python3 - "$HERE/out/core-gpurte/stack.json" <<'EOF'
import json, sys
r = {x["name"]: x for x in json.load(open(sys.argv[1]))["instances"]}["RTE_GPU"]
ok = bool(r.get("resources")) and "OMP_NUM_THREADS" in r["env"] and "-tpPort" in r["cmd"]
print(("  ok    " if ok else "  FAIL  ") + "RTE_GPU carries GPU resources %s and the runtime env, and needs only the TP" % json.dumps(r.get("resources")))
sys.exit(0 if ok else 1)
EOF
check $? "RTE_GPU shape"
resolve core-gpurte-dup core local "$FIX/gpu-runtime" "$FIX/gpu-rte-dup" >/dev/null 2>"$HERE/out/.dup"
rc=$?; msg=$(cat "$HERE/out/.dup")
[ $rc -ne 0 ] && grep -q 'both set resources on RTE_GPU' "$HERE/out/.dup" && grep -q 'gpu-runtime' "$HERE/out/.dup" && grep -q 'gpu-rte-dup' "$HERE/out/.dup"
check $? "a second extension changing RTE_GPU's resources is refused, naming both: $msg"

echo "── settings: .comp.defaults, overridden by the environment ──"
set_show=$(stack_env core; GW_PORT=6000 "$Q" "$RA_HOME/core/scripts/resolve.q" -show settings -components dual-mode -extra "$FIX/kx-auth-envoy" < /dev/null)
echo "$set_show" | grep -Eq '^GW_PORT +6000 +env *$'; check $? "-show settings: the environment overrides a default, and says so"
echo "$set_show" | grep -Eq '^SCHEMA_DIR +\$RA_HOME/samples/schemas:\$RA_HOME/components/dual-mode/schemas +core\+dual-mode *$'; check $? "-show settings: dual-mode's .comp.schemas join core's SCHEMA_DIR, each part's source shown"
env_sd=$(stack_env core; SCHEMA_DIR=/tmp/my-schemas "$Q" "$RA_HOME/core/scripts/resolve.q" -show -components dual-mode < /dev/null)
[ "$(echo "$env_sd" | grep -Ec -- '-schemaDir /tmp/my-schemas:\$RA_HOME/components/dual-mode/schemas ')" -ge 4 ]; check $? "SCHEMA_DIR from the environment: the processes still see dual-mode's schemas"
echo "$set_show" | grep -Eq "^KX_AUTH_ENVOY_DIR +$FIX/kx-auth-envoy +kx-auth-envoy *\$"; check $? "-show settings: an add-on's default from .comp.dir"
gw=$(stack_env core; GW_PORT=6000 "$Q" "$RA_HOME/core/scripts/resolve.q" -show < /dev/null | grep '^GW ')
echo "$gw" | grep -q -- '-p 6000 '; check $? "the overridden setting reaches the GW's command line"

echo "── contracts are data: a when is a setting, a role may be \"\$SETTING\" ──"
show() ( stack_env "$1"; shift; env "$@" "$Q" "$RA_HOME/core/scripts/resolve.q" -show -components "$(stack_components iw-qs3-dm)" < /dev/null )
show qs2 REST_GW_COUNT=1 | grep '^GW ' | grep -q -- '-noRest 1'; check $? "REST_GW_COUNT=1: the GW drops its REST listener"
! show qs2 REST_GW_COUNT=0 | grep '^GW ' | grep -q -- '-noRest'; check $? "REST_GW_COUNT=0: the GW keeps it"
w=$(show iw-qs3-dm INDEX_PER_HDB=1 | grep -c -- '-vectorWriter 1'); [ "$w" = 2 ]; check $? "INDEX_PER_HDB=1: both vector HDBs write their index ($w)"
w=$(show iw-qs3-dm RA_SCALE=0 | grep '^HDB ' | grep -c -- '-buildIndex 1 -vectorWriter 1'); [ "$w" = 1 ]; check $? "RA_SCALE=0: the core HDB holds the index"
w=$(show iw-qs3-dm REALTIME_PERSIST=0 | grep -c -- '-noPersist 1 '); [ "$w" = 6 ]; check $? "REALTIME_PERSIST=0: the TP and the five RDBs take -noPersist 1 ($w)"
! show iw-qs3-dm | grep -q -- '-noPersist'; check $? "REALTIME_PERSIST=1 (the default): no -noPersist"
g=$(stack_env iw-qs3-dm-gpu; GPU_IMAGE=registry.example/ra:app-cuvs-7 "$Q" "$RA_HOME/core/scripts/resolve.q" -show -components "$(stack_components iw-qs3-dm-gpu)" < /dev/null)
[ "$(echo "$g" | grep -c 'registry.example/ra:app-cuvs-7')" = 1 ] && echo "$g" | grep -q '^HDB_0 .*registry.example/ra:app-cuvs-7'; check $? "GPU_IMAGE pins the designated HDB's image, and only its (-show)"
w=$(show iw-qs3-dm TLS_MODE=2 | grep -c -- ' -E 2 -procName '); [ "$w" = 19 ]; check $? "TLS_MODE=2: every instance takes -E 2 ($w)"
! show iw-qs3-dm | grep -q -- ' -E '; check $? "TLS_MODE=0 (the default): no -E"
( stack_env core; SCHEMA_DIR="/tmp/a b" "$Q" "$RA_HOME/core/scripts/resolve.q" -out "$HERE/out/nosplit" < /dev/null ) &&
  grep '^TP' "$HERE/out/nosplit/stack.tsv" | tr '\037' '\n' | grep -qx '/tmp/a b'
check $? "a setting with a space stays one argument (no word-splitting)"

echo "── the sample add-on: ADDONS.md's worked example is fixtures/probe, file for file ──"
python3 - "$RA_HOME/ADDONS.md" "$FIX/probe" <<'EOF'
import os, re, sys
md = open(sys.argv[1]).read(); md = md[md.index("## Worked example"):]; md = md[:md.find("\n## ")]
blocks = re.findall(r"```q\n(.*?)```", md, re.S)
# a block's file is its first line's second word (/ component.q), or the last part of its qdoc @name
names = [(re.findall(r"^// @name \S*?([^/\s]+)$", b, re.M) or [b.split("\n")[0].split()[1]])[0] for b in blocks]
# needs.q and CARD.md are generated (core/scripts/catalog.sh), so the manual names them rather than showing them
f = sorted(names) == sorted(n for n in os.listdir(sys.argv[2]) if n not in ("needs.q", "CARD.md")) and all(open(os.path.join(sys.argv[2], n)).read() == b for n, b in zip(names, blocks))
print(("  ok    " if f else "  FAIL  ") + "the manual's " + ", ".join(names) + " are the fixture's files, byte for byte")
sys.exit(0 if f else 1)
EOF
check $? "manual = fixture"
resolve addon-probe iw local "$FIX/probe" >/dev/null 2>>"$HERE/out/.err"; check $? "iw + probe resolves"
grep -q '^PROBE.*-gwPort.5013' "$HERE/out/addon-probe/stack.tsv" && grep '^GW' "$HERE/out/addon-probe/stack.tsv" | grep -q 'probe/probe-gw.q'
check $? "PROBE gets -gwPort from the GW, and the GW loads probe-gw.q"

echo "── an image setting that is empty means the renderer's -image ──"
resolve addon-noimg core service "$FIX/empty-image" >/dev/null 2>>"$HERE/out/.err" &&
  python3 -c 'import json,sys; r=[i for i in json.load(open(sys.argv[1]))["instances"] if i["name"]=="RTE"][0]; sys.exit("image" in r)' "$HERE/out/addon-noimg/stack.json"
check $? "an empty EMPTY_IMAGE leaves RTE with no image in stack.json, not \"\""
q "$RA_HOME/core/scripts/render.q" -in "$HERE/out/addon-noimg" -target compose -out "$HERE/out/addon-noimg/compose" -raHome /opt/ra -image base:img </dev/null >/dev/null 2>&1 &&
  ! grep -q 'image: ""' "$HERE/out/addon-noimg/compose/compose.yaml"
check $? "the Compose render writes no empty image"

echo "---- addons: $([ $fails = 0 ] && echo PASS || echo "$fails failed")"
[ $fails = 0 ]
