#!/bin/bash
# tests/resolver/render-real.sh — render REAL resolver output for Compose and Helm and validate it.
#
# Resolves these stacks in service host mode (the containers' mode; local mode is the bash runner's stack.tsv,
# which run.sh checks), then hands each stack.json to render-check.sh:
#   iw            intraday-writedown (the tick-x equivalent)
#   iw-qs2        + query-scaling with 2 worker groups
#   iw-qs3-dm-gpu + dual-mode and gpu on 3 workers (GPU resources, per-process env)
#   auth          iw-qs2 + the kx-auth add-on (an extension of the GW: mounts, healthcheck, loopback)
#   gpurte        iw-qs2 + the GPU runtime and a GPU RTE
#   di            doc-ingest, with fixtures/ingest-owns-hdb stepping around its HDB_DIR writer conflict
# then checks each instance's image on both targets: the designated HDB on GPU_IMAGE, INGEST on PYKX_IMAGE, the
# rest on -image.
#
# Usage: bash tests/resolver/render-real.sh

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_HOME="$(cd "$HERE/../.." && pwd)"
export RESOLVER_TMP="$HERE/.tmp"
Q="${Q:-$HOME/.kx/bin/q}"
FIX="$HERE/fixtures"
. "$HERE/stacks.sh"
MODES=service

resolve() (   # resolve OUT BASE MODE [extra-dir...]
  out=$1 base=$2 mode=$3; shift 3
  stack_env "$base" "$mode"
  # Containers keep their state in a volume per shared directory under /data, not in the checkout
  [ "$mode" = service ] && export HDB_DIR=/data/hdb TPLOG_DIR=/data/tplogs PROCESS_LOG_DIR=/data/proclogs IDB_DIR=/data/idb
  stack_resolve "$HERE/out/render/$out" "$base" "$mode" "$@" >/dev/null
)

dirs=""
for m in $MODES; do
  resolve "iw-$m" iw "$m"                                                   || exit 1
  resolve "iw-qs2-$m" iw-qs2 "$m"                                           || exit 1
  resolve "iw-qs3-dm-gpu-$m" iw-qs3-dm-gpu "$m"                             || exit 1
  resolve "auth-$m" iw-qs2 "$m" "$FIX/kx-auth-envoy"                        || exit 1
  resolve "gpurte-$m" iw-qs2 "$m" "$FIX/gpu-runtime" "$FIX/gpu-rte"         || exit 1
  resolve "di-$m" di "$m" "$FIX/ingest-owns-hdb"                            || exit 1
  dirs="$dirs $HERE/out/render/iw-$m $HERE/out/render/iw-qs2-$m $HERE/out/render/iw-qs3-dm-gpu-$m $HERE/out/render/auth-$m $HERE/out/render/gpurte-$m $HERE/out/render/di-$m"
done
echo "resolved:$(for d in $dirs; do printf ' %s' "$(basename "$d")"; done)"
# shellcheck disable=SC2086
bash "$HERE/render-check.sh" $dirs || exit 1

# image per instance: Compose's service image and Helm's Deployment image, against what the contract says
fails=0
for c in "iw-qs3-dm-gpu-service HDB_0=kdbx-ra:app-cuvs" "di-service INGEST=kdbx-ra:app-pykx"; do
  set -- $c; d="$HERE/out/render/$1"; o="$d/img"; rm -rf "$o"; mkdir -p "$o/helm"
  "$Q" "$RA_HOME/core/scripts/render.q" -in "$d" -target compose -out "$o" -image kdbx-ra:dev < /dev/null >/dev/null &&
  "$Q" "$RA_HOME/core/scripts/render.q" -in "$d" -target helm -out "$o/helm" -image kdbx-ra:app < /dev/null >/dev/null &&
  helm template x "$RA_HOME/core/scripts/render/helm" -f "$o/helm/values.json" > "$o/helm/manifests.yaml" &&
  python3 - "$o" "$2" <<'EOF'
import sys, yaml
o, (name, want) = sys.argv[1], sys.argv[2].split("=")
svc = name.lower().replace("_", "-")
comp = {k: v["image"] for k, v in yaml.safe_load(open(o + "/compose.yaml"))["services"].items()}
helm = {m["metadata"]["name"]: m["spec"]["template"]["spec"]["containers"][0]["image"]
        for m in yaml.safe_load_all(open(o + "/helm/manifests.yaml")) if m and m["kind"] == "Deployment"}
ok = True
for target, imgs, default in (("compose", comp, "kdbx-ra:dev"), ("helm", helm, "kdbx-ra:app")):
    other = sorted({v for k, v in imgs.items() if k != svc})
    good = imgs.get(svc) == want and other == [default]
    ok &= good
    print(("  ok    " if good else "  FAIL  ") + "%s: %s on %s, the other %d on %s" % (target, svc, imgs.get(svc), len(imgs) - 1, ", ".join(other)))
sys.exit(0 if ok else 1)
EOF
  [ $? -eq 0 ] || fails=$((fails+1))
done
[ $fails -eq 0 ] && echo "PASS  image per instance" || { echo "FAIL  image per instance"; exit 1; }

# the GPU, per target: gpu's designated HDB_0 asks for one (`resources limits nvidia.com/gpu) on a GPU node
# (`placement nodeSelector). Compose reserves the device for it alone (one host, so placement doesn't apply); Helm
# gives it the GPU limit and every pod the node, since the release shares one node (render.q merges placements).
o="$HERE/out/render/iw-qs3-dm-gpu-service/img"
python3 - "$o" <<'EOF'
import sys, yaml
o = sys.argv[1]
comp = yaml.safe_load(open(o + "/compose.yaml"))["services"]
dev = {k: v.get("deploy", {}).get("resources", {}).get("reservations", {}).get("devices") for k, v in comp.items()}
gpus = sorted(k for k, d in dev.items() if d)
ok = gpus == ["hdb-0"] and dev["hdb-0"][0]["driver"] == "nvidia" and dev["hdb-0"][0]["count"] == 1
print(("  ok    " if ok else "  FAIL  ") + "compose: a GPU device reserved for %s" % gpus)
deps = [m for m in yaml.safe_load_all(open(o + "/helm/manifests.yaml")) if m and m["kind"] == "Deployment"]
lim = sorted(m["metadata"]["name"] for m in deps if "nvidia.com/gpu" in (m["spec"]["template"]["spec"]["containers"][0].get("resources", {}).get("limits") or {}))
sel = {m["metadata"]["name"]: m["spec"]["template"]["spec"].get("nodeSelector") for m in deps}
ok2 = lim == ["hdb-0"] and all(s == {"accelerator": "nvidia"} for s in sel.values())
print(("  ok    " if ok2 else "  FAIL  ") + "helm: the GPU limit on %s; all %d pods on accelerator=nvidia" % (lim, len(sel)))
sys.exit(0 if ok and ok2 else 1)
EOF
[ $? -eq 0 ] && echo "PASS  GPU per target" || { echo "FAIL  GPU per target"; exit 1; }

# readiness: each QP's `ready (`q; ".qp.registered") is its Compose healthcheck and its Helm readiness probe, both
# running core/scripts/ready.q on its own port; the QR has none (it stays shallow: core/utils/metrics.q)
d="$HERE/out/render/iw-qs2-service"; o="$d/ready"; rm -rf "$o"; mkdir -p "$o/helm"
"$Q" "$RA_HOME/core/scripts/render.q" -in "$d" -target compose -out "$o" -image kdbx-ra:dev < /dev/null >/dev/null &&
"$Q" "$RA_HOME/core/scripts/render.q" -in "$d" -target helm -out "$o/helm" -image kdbx-ra:app < /dev/null >/dev/null &&
helm template x "$RA_HOME/core/scripts/render/helm" -f "$o/helm/values.json" > "$o/helm/manifests.yaml" &&
python3 - "$o" <<'EOF'
import sys, yaml
o = sys.argv[1]
comp = yaml.safe_load(open(o + "/compose.yaml"))["services"]
helm = {m["metadata"]["name"]: m["spec"]["template"]["spec"]["containers"][0].get("readinessProbe", {})
        for m in yaml.safe_load_all(open(o + "/helm/manifests.yaml")) if m and m["kind"] == "Deployment"}
want = lambda port: ["q", "/opt/ra/core/scripts/ready.q", "-port", str(port), "-expr", ".qp.registered", "-q"]
ok = True
for svc, port in (("qp-0", 5042), ("qp-1", 5045)):
    c = comp[svc].get("healthcheck", {}).get("test") == ["CMD"] + want(port)
    h = helm[svc].get("exec", {}).get("command") == want(port)
    ok &= c and h
    print(("  ok    " if c and h else "  FAIL  ") + f"{svc}: compose healthcheck {c}, helm readiness probe {h}")
q = "healthcheck" not in comp["qr"] and "tcpSocket" in helm["qr"]
ok &= q
print(("  ok    " if q else "  FAIL  ") + "qr: no healthcheck on compose, a tcpSocket probe on helm")
sys.exit(0 if ok else 1)
EOF
[ $? -eq 0 ] && echo "PASS  readiness rendered" || { echo "FAIL  readiness rendered"; exit 1; }
