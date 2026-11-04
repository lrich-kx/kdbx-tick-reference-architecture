#!/bin/bash
# tests/resolver/render-addon.sh — an out-of-repo add-on rendered for Compose needs no hand-written Compose.
#
# iw-qs2 + the kx-auth-envoy fixture, resolved in service mode and rendered. Then `docker compose config`
# (Compose's own parser) reads it back as JSON, and the checks below read what Compose will actually run:
#   - the add-on's `files` become bind mounts (read-only unless :rw), and its directory is mounted at its
#     own path on the instances that reference it, so the absolute paths the resolver wrote hold there
#   - `ready (`cmd) becomes a healthcheck, and a dependent waits for service_healthy
#   - `user, `extraPorts and `expose loopback are rendered
#   - a `command role carries none of the q containers' mounts, working_dir or prepare dependency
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

( stack_env iw-qs2; stack_resolve "$OUT" iw-qs2 service "$FIX" >/dev/null 2>"$OUT.err" ); check $? "resolves (service)"
"$Q" "$RA_HOME/core/scripts/render.q" -in "$OUT" -target compose -out "$OUT" -image kdbx-ra:dev < /dev/null >/dev/null 2>>"$OUT.err"
check $? "renders for compose"
RA_REPO="$RA_HOME" KX_LICENSE_FILE=/dev/null docker compose -f "$OUT/compose.yaml" config --format json > "$OUT/config.json" 2>>"$OUT.err"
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
gw, env, kc = vols("gw"), vols("envoy"), vols("keycloak")
f += ok(gw.get("/opt/kx/mod/kx/auth", {}).get("source", "").endswith("/modules/kx/auth") and gw["/opt/kx/mod/kx/auth"].get("read_only"),
        "a `files SRC=DEST entry is a read-only bind mount: /opt/kx/mod/kx/auth")
f += ok(fix in gw and gw[fix]["source"] == fix and gw[fix].get("read_only"), "the add-on directory is mounted at its own path on the GW")
q = fix + "/q-scripts"
f += ok(q in gw and not gw[q].get("read_only"), "a `files SRC:rw entry is writable, at the same path")
f += ok("healthcheck.q" in " ".join(c["gw"].get("healthcheck", {}).get("test", [])), "the GW's `ready (`cmd) is its healthcheck")
f += ok(c["envoy"]["depends_on"].get("gw", {}).get("condition") == "service_healthy", "ENVOY waits for the GW to be healthy")
f += ok(c["gw"].get("user") == "10001:10001", "the GW runs as the add-on's `user: " + str(c["gw"].get("user")))
f += ok(ports("gw") == [("127.0.0.1", "5013")], "expose `loopback publishes the GW on 127.0.0.1 only: " + str(ports("gw")))
f += ok(ports("envoy") == [("", "10000"), ("", "10001"), ("", "10002"), ("", "9901")], "ENVOY publishes its port and its `extraPorts: " + str(ports("envoy")))
f += ok("/etc/envoy/envoy.yaml" in env and "/opt/ra" not in env and "/run/secrets/kx/kc.lic" not in env and "/data" not in env,
        "ENVOY mounts its config, and none of the q containers' repo, licence or data")
f += ok("working_dir" not in c["envoy"] and "prepare" not in c["envoy"].get("depends_on", {}), "ENVOY has no working_dir and does not wait on prepare")
f += ok(c["keycloak"]["image"].startswith("quay.io/keycloak/") and ports("keycloak") == [("", "8081")] and "/opt/keycloak/data/import/realm-kx.json" in kc,
        "KEYCLOAK is rendered from its `command role: image, port 8081, the realm import")
pub = sorted(s for s in c if c[s].get("ports"))
f += ok(pub == ["envoy", "gw", "keycloak"], "nothing else is published: " + ",".join(pub))
f += ok(all(t in vols(x) for x in ("gw", "tp") for t in ("/opt/ra", "/run/secrets/kx/kc.lic", "/data")) and c["gw"].get("working_dir") == "/opt/ra"
        and "prepare" in c["gw"]["depends_on"], "q instances keep the repo, licence and data mounts, working_dir and the prepare dependency")
f += ok(fix not in vols("tp") and "/opt/kx/mod/kx/auth" not in vols("rdb"), "instances the add-on doesn't touch get none of its mounts")
sys.exit(f)
EOF
check $? "rendered add-on"
echo "---- render-addon: $([ $fails = 0 ] && echo PASS || echo "$fails failed")"
[ $fails = 0 ]
