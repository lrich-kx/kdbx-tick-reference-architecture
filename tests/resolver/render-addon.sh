#!/bin/bash
# tests/resolver/render-addon.sh — an out-of-repo add-on rendered for Compose and Helm needs nothing hand-written.
#
# iw-qs2 + the kx-auth-envoy fixture, resolved in service mode and rendered. Then `docker compose config`
# (Compose's own parser) reads it back as JSON, and the checks below read what Compose will actually run:
#   - the add-on's `mounts` become bind mounts (read-only unless :rw), and its directory is mounted at its own
#     path on the instances that reference it, so the absolute paths the resolver wrote hold there
#   - `ready (`cmd) becomes a healthcheck, and `expose loopback publishes on 127.0.0.1 only
#
# Usage: bash tests/resolver/render-addon.sh      (needs docker; exits non-zero on any failed check)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_HOME="$(cd "$HERE/../.." && pwd)"
export RESOLVER_TMP="$HERE/.tmp"
Q="${Q:-$HOME/.kx/bin/q}"
FIX="$HERE/fixtures/kx-auth-envoy"
. "$HERE/stacks.sh"
OUT="$HERE/out/render-addon"
rm -rf "$OUT"; mkdir -p "$OUT"

fails=0
check() { if [ "$1" = 0 ]; then echo "  ok    $2"; else echo "  FAIL  $2"; fails=$((fails+1)); fi; }

( stack_env iw-qs2 service; stack_resolve "$OUT" iw-qs2 service "$FIX" >/dev/null 2>"$OUT.err" ); check $? "resolves (service)"
"$Q" "$RA_HOME/core/scripts/render.q" -in "$OUT" -target compose -out "$OUT" -image kdbx-ra:dev < /dev/null >/dev/null 2>>"$OUT.err"
check $? "renders for compose"
RA_REPO="$RA_HOME" QLIC=/tmp docker compose -f "$OUT/compose.yaml" config --format json > "$OUT/config.json" 2>>"$OUT.err"
check $? "docker compose config accepts it"
[ $fails = 0 ] || { sed 's/^/        /' "$OUT.err"; exit 1; }

python3 - "$OUT/config.json" "$FIX" <<'EOF'
import json, os, sys
c = json.load(open(sys.argv[1]))["services"]; fix = os.path.realpath(sys.argv[2])
def ok(cond, msg):
    print(("  ok    " if cond else "  FAIL  ") + msg); return 0 if cond else 1
vols = lambda s: {v["target"]: v for v in c[s].get("volumes", [])}
ports = lambda s: sorted((p.get("host_ip", ""), p["published"]) for p in c[s].get("ports", []))
f = 0
gw = vols("gw")
f += ok(gw.get("/opt/kx/mod/kx/auth", {}).get("source", "").endswith("/modules/kx/auth") and gw["/opt/kx/mod/kx/auth"].get("read_only"),
        "a `mounts SRC=DEST entry is a read-only bind mount: /opt/kx/mod/kx/auth")
f += ok(fix in gw and gw[fix]["source"] == fix and gw[fix].get("read_only"), "the add-on directory is mounted at its own path on the GW")
q = fix + "/q-scripts"
f += ok(q in gw and not gw[q].get("read_only"), "a `mounts SRC:rw entry is writable, at the same path")
f += ok("healthcheck.q" in " ".join(c["gw"].get("healthcheck", {}).get("test", [])), "the GW's `ready (`cmd) is its healthcheck")
f += ok(ports("gw") == [("127.0.0.1", "5013")], "expose `loopback publishes the GW on 127.0.0.1 only: " + str(ports("gw")))
pub = sorted(s for s in c if c[s].get("ports"))
f += ok(pub == ["gw", "rest-gw-0"], "nothing else is published beyond the REST adapters: " + ",".join(pub))
f += ok(all(t in vols(x) for x in ("gw", "tp") for t in ("/opt/ra", "/run/secrets/kx")) and c["gw"].get("working_dir") == "/opt/ra"
        and "prepare" not in c, "q instances keep the repo and licence mounts and working_dir; there is no prepare service")
f += ok("/data/tplogs" in vols("tp") and "/data" not in vols("tp") and not any(v.startswith("/data") for v in vols("gw")),
        "each shared directory is its own volume: the TP mounts its log, the GW (which uses none) no /data")
f += ok("ra-volumes" in c and "ra-volumes" in (c["tp"].get("depends_on") or {}), "the TP starts after ra-volumes makes the volumes kx's")
f += ok(fix not in vols("tp") and "/opt/kx/mod/kx/auth" not in vols("rdb"), "instances the add-on doesn't touch get none of its mounts")
sys.exit(f)
EOF
check $? "rendered add-on"

# Helm: the add-on's files reach the GW's pod through ConfigMaps, at the paths its contract names
"$Q" "$RA_HOME/core/scripts/render.q" -in "$OUT" -target helm -out "$OUT/helm" -image kdbx-ra:app < /dev/null >/dev/null 2>>"$OUT.err"
check $? "renders for helm"
helm template x "$RA_HOME/core/scripts/render/helm" -f "$OUT/helm/values.json" > "$OUT/helm/manifests.yaml" 2>>"$OUT.err"
check $? "helm template accepts it"
python3 - "$OUT/helm/manifests.yaml" "$FIX" <<'EOF'
import base64, os, sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]; fix = os.path.realpath(sys.argv[2])
def ok(cond, msg):
    print(("  ok    " if cond else "  FAIL  ") + msg); return 0 if cond else 1
cms = {d["metadata"]["name"]: d for d in docs if d["kind"] == "ConfigMap"}
pod = lambda n: next(d for d in docs if d["kind"] == "Deployment" and d["metadata"]["name"] == n)["spec"]["template"]["spec"]
gw = pod("gw"); mounts = {m["mountPath"]: m for m in gw["containers"][0]["volumeMounts"]}
vols = {v["name"]: v for v in gw["volumes"]}
def file_at(path):   # the bytes the pod sees at path, through its ConfigMap mounts
    for mp, m in mounts.items():
        cm = vols[m["name"]].get("configMap")
        if not cm or not path.startswith(mp + "/"): continue
        for it in cm["items"]:
            if it["path"] == path[len(mp) + 1:]: return base64.b64decode(cms[cm["name"]]["binaryData"][it["key"]])
f = 0
f += ok(file_at(fix + "/auth-ext.q") == open(fix + "/auth-ext.q", "rb").read(), "the GW's loaded file arrives through a ConfigMap at its own path: auth-ext.q")
f += ok(file_at("/opt/kx/mod/kx/auth/init.q") == open(fix + "/modules/kx/auth/init.q", "rb").read(), "a `mounts SRC=DEST directory arrives at DEST: /opt/kx/mod/kx/auth/init.q")
f += ok(all(m.get("readOnly") for m in mounts.values() if vols[m["name"]].get("configMap")), "ConfigMap mounts are read-only")
f += ok(not any(v.get("configMap") for v in pod("tp")["volumes"]), "instances the add-on doesn't touch get no ConfigMap")
f += ok(not os.path.exists(os.path.dirname(sys.argv[1]) + "/images"), "no per-instance image is baked")
sys.exit(f)
EOF
check $? "helm add-on files"
echo "---- render-addon: $([ $fails = 0 ] && echo PASS || echo "$fails failed")"
[ $fails = 0 ]
