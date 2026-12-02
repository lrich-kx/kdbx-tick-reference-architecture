#!/usr/bin/env bash
# render-check.sh [stack-dir ...] -- render Compose and Helm from <stack-dir>/stack.json and validate each
# with the target's own tooling (the bash runner reads stack.tsv and has no renderer); then run the systemd and
# supervisord checks (tests/resolver/{wait-ready,install-systemd,install-scale,systemd-check,supervisord-check}.sh),
# and units-check.sh (units.json of every target).
# Default: both fixtures under tests/resolver/render-fixtures/.
# Prints PASS/FAIL per (stack, target); exits non-zero if any FAIL.
#
#   compose     docker compose config -q                       (compose's own schema + interpolation check)
#   helm        helm lint; helm template -f values.json | kubeconform -strict   (see below)
#
# Design notes
#  * Helm: `kubectl apply --dry-run=client` still needs API discovery from a live cluster, so it is only run
#    as an extra when a cluster answers. The strict offline check is kubeconform (run from its container,
#    reading stdin), which validates every manifest against the Kubernetes JSON schema with
#    additionalProperties rejected (-strict): unknown fields, wrong types and missing required fields fail.
#  * Docker bind mounts only work from under $HOME on Colima, so rendering happens in a temp dir under the repo.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
RENDER="q $ROOT/core/scripts/render.q"
CHART="$ROOT/core/scripts/render/helm"
RAHOME=/opt/ra
IMAGE=${IMAGE:-portal.dl.kx.com/kdbx-q:5.0.20260723-rocky9-r1}
K8S_VER=${K8S_VER:-1.30.0}

if [ $# -eq 0 ]; then set -- "$HERE"/render-fixtures/local "$HERE"/render-fixtures/service; fi
WORK=$(mktemp -d "$ROOT/.render-check.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
FAILS=0

report() { # name rc log
  if [ "$2" -eq 0 ]; then echo "PASS  $1"; else echo "FAIL  $1"; sed 's/^/        /' "$3" | tail -25; FAILS=$((FAILS+1)); fi
}
render() { # dir target out
  $RENDER -in "$1" -target "$2" -out "$3" -raHome $RAHOME -image "$IMAGE" </dev/null
}

check_compose() { # dir out log
  render "$1" compose "$2" >"$3" 2>&1 || return 1
  docker compose -f "$2/compose.yaml" config -q >>"$3" 2>&1
}
check_helm() {
  render "$1" helm "$2" >"$3" 2>&1 || return 1
  helm lint "$CHART" -f "$2/values.json" >>"$3" 2>&1 || return 1
  helm template x "$CHART" -f "$2/values.json" >"$2/manifests.yaml" 2>>"$3" || return 1
  docker run --rm -i ghcr.io/yannh/kubeconform:latest-alpine -strict -summary \
    -kubernetes-version "$K8S_VER" - <"$2/manifests.yaml" >>"$3" 2>&1 || return 1
  if kubectl --request-timeout=3s get --raw /readyz >/dev/null 2>&1; then   # optional extra when a cluster is up
    kubectl apply --dry-run=client --validate=false -f "$2/manifests.yaml" >>"$3" 2>&1 || return 1
  fi
}
for dir in "$@"; do
  label=$(basename "$dir")
  # a stack resolved for one host (-hostMode local) has no service names and keeps its state in the repo: refused
  if grep -Eq '"hostMode": *"local"' "$dir/stack.json"; then
    for t in compose helm; do
      out="$WORK/$label-$t"; log="$WORK/$label-$t.log"; mkdir -p "$out"
      render "$dir" "$t" "$out" >"$log" 2>&1; rc=$?
      [ "$rc" -eq 1 ] && grep -q "resolved for one host" "$log"; report "$label/$t refused" $? "$log"
    done
    continue
  fi
  for t in compose helm; do
    out="$WORK/$label-$t"; log="$WORK/$label-$t.log"; mkdir -p "$out"
    "check_$t" "$dir" "$out" "$log"; report "$label/$t" $? "$log"
  done
done
# The stored service fixture's GW has an (`http;"/health") readiness check and resources: Compose renders them (a
# curl healthcheck; deploy.resources in Compose's units) rather than dropping them
fx="$HERE/render-fixtures/service"
if [ -d "$fx" ] && printf '%s\n' "$@" | grep -qx "$fx"; then
  out="$WORK/columns"; log="$WORK/columns.log"; mkdir -p "$out"
  render "$fx" compose "$out" >"$log" 2>&1 && python3 - "$out/compose.yaml" >>"$log" 2>&1 <<'PY'
import re, sys
t = open(sys.argv[1]).read()
gw = re.search(r"^  gw:\n(.*?)(?=^  [a-z0-9-]+:\n|\Z)", t, re.M | re.S).group(1)
assert '"curl", "-sf"' in gw and "http://127.0.0.1:5013/health" in gw, "no curl healthcheck for the http readiness check"
assert 'memory: "2g"' in gw, "the 2Gi memory limit is not memory: 2g"
assert 'cpus: "0.25"' in gw, "the 250m cpu request is not cpus: 0.25"
PY
  report "service/compose renders http readiness and resources" $? "$log"
fi
# The systemd and supervisord targets: each has its own script (the wait script, install.sh under a temporary root, its
# plan and apply, and the service managers' own parsers), run here so one command checks every target
for s in wait-ready install-systemd install-scale systemd-check supervisord-check; do
  log="$WORK/$s.log"; bash "$HERE/$s.sh" >"$log" 2>&1; report "targets/$s" $? "$log"
done
# units.json, which every target writes: the iw stack rendered for each target (units-check.sh)
log="$WORK/units.log"; bash "$HERE/units-check.sh" >"$log" 2>&1; report "targets/units-check" $? "$log"
[ $FAILS -eq 0 ] && echo "ALL PASS" || { echo "$FAILS FAILED"; exit 1; }
