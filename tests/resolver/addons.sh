#!/bin/bash
# tests/resolver/addons.sh — stacks 7 and 9: out-of-repo add-ons resolved on top of parity stacks.
#
#   7  iw-qs2 + kx-auth-envoy      the fronting-proxy add-on: Envoy and Keycloak (command roles),
#                                   an auth extension on whatever provides `gateway
#   9  core / iw-qs2 + gpu-runtime + gpu-rte
#                                   a GPU RTE added to any topology: exactly one added row, every other
#                                   instance byte-identical; a duplicate producer is refused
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
  stack_env "$base"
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
f += ok(L["ENVOY"]["kind"] == "command" and L["ENVOY"]["cmd"][0] == "envoy", "ENVOY is a command-kind role")
f += ok(L["KEYCLOAK"]["kind"] == "command" and L["KEYCLOAK"]["cmd"][0] == "start-dev" and "idp" in L["KEYCLOAK"]["provides"], "KEYCLOAK is a command-kind role that provides the idp")
f += ok(L["ENVOY"]["env"].get("KX_GATEWAY_ADDR") == "localhost:5013", "ENVOY gets the GW address by env (local): " + L["ENVOY"]["env"].get("KX_GATEWAY_ADDR", "-"))
f += ok(S["ENVOY"]["env"].get("KX_GATEWAY_ADDR") == "gw:5013", "ENVOY gets the GW address by env (service): " + S["ENVOY"]["env"].get("KX_GATEWAY_ADDR", "-"))
f += ok("GW" in L["ENVOY"]["after"], "ENVOY starts after the GW")
f += ok(any("auth-ext.q" in v for v in L["GW"]["env"].get("RA_EXT_GW", "").split()), "the GW carries the auth extension in RA_EXT_GW")
early = {n: r["env"]["RA_EXT_EARLY_" + n] for n, r in L.items() if "RA_EXT_EARLY_" + n in r["env"]}
f += ok(list(early) == ["GW"] and early["GW"].endswith("/auth-early.q"), "only the GW carries an early file, in RA_EXT_EARLY_GW: " + json.dumps(early))
f += ok("auth-early.q" not in L["GW"]["env"].get("RA_EXT_GW", "") and "auth-early.q" not in L["GW"]["env"].get("RA_EXT_ALL", ""), "the early file is in neither RA_EXT_GW nor RA_EXT_ALL")
f += ok("--nocompile" in L["GW"]["cmd"], "the GW carries the add-on's arg (--nocompile)")
f += ok(L["REST_GW_0"]["expose"] == "internal" and L["GW"]["expose"] == "loopback", "REST_GW_0 is internal, and the GW loopback only")
f += ok(L["ENVOY"]["env"].get("KX_REST_ADDR") == "localhost:5019" and S["ENVOY"]["env"].get("KX_IDP_ADDR") == "keycloak:8081", "ENVOY's optional REST need is filled, and the IdP is the compose-network address")
pub = sorted(n for n, r in L.items() if r.get("expose") == "public")
f += ok(pub == ["ENVOY", "KEYCLOAK"], "only ENVOY and KEYCLOAK (its login page) are public: " + ",".join(pub))
sys.exit(f)
EOF
check $? "stack 7 assertions"
resolve addon-base iw-qs2 local >/dev/null 2>>"$HERE/out/.err"
python3 - "$HERE/out/addon-base/stack.json" "$HERE/out/addon-auth/stack.json" <<'EOF'
import json, sys
B, A = ({r["name"]: r for r in json.load(open(p))["instances"]} for p in sys.argv[1:3])
added = sorted(set(A) - set(B)); removed = sorted(set(B) - set(A))
changed = sorted(n for n in set(A) & set(B) if json.dumps(A[n], sort_keys=True) != json.dumps(B[n], sort_keys=True))
ok = added == ["ENVOY", "KEYCLOAK"] and not removed and changed == ["GW", "REST_GW_0"]
print(("  ok    " if ok else "  FAIL  ") + "the add-on adds %s and changes only %s; every other instance is byte-identical" % (added, changed))
sys.exit(0 if ok else 1)
EOF
check $? "stack 7 blast radius"

echo "── stack 9: a GPU RTE added to core and to iw-qs2 ──"
for base in core iw-qs2; do
  resolve "$base-base" "$base" local >/dev/null 2>>"$HERE/out/.err"
  resolve "$base-gpurte" "$base" local "$FIX/gpu-runtime" "$FIX/gpu-rte" >/dev/null 2>>"$HERE/out/.err"; check $? "$base + gpu-rte resolves"
  added=$(comm -13 <(cut -f1,6,7 "$HERE/out/$base-base/stack.tsv" | sort) <(cut -f1,6,7 "$HERE/out/$base-gpurte/stack.tsv" | sort) | cut -f1 | tr '\n' ' ')
  removed=$(comm -23 <(cut -f1,6,7 "$HERE/out/$base-base/stack.tsv" | sort) <(cut -f1,6,7 "$HERE/out/$base-gpurte/stack.tsv" | sort) | cut -f1 | tr '\n' ' ')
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
[ $rc -ne 0 ] && grep -q 'single-producer' "$HERE/out/.dup"; check $? "a second producer of energy is refused: $msg"

echo "---- addons: $([ $fails = 0 ] && echo PASS || echo "$fails failed")"
[ $fails = 0 ]
