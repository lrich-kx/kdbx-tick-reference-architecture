#!/usr/bin/env bash
# render-check.sh [stack-dir ...] -- render every target from <stack-dir>/stack.json and validate each
# with the target's own tooling. Default: both fixtures under tests/resolver/render-fixtures/.
# Prints PASS/FAIL per (stack, target); exits non-zero if any FAIL.
#
#   compose     docker compose config -q                       (compose's own schema + interpolation check)
#   helm        helm lint; helm template -f values.json | kubeconform -strict   (see below)
#   systemd     systemd-analyze verify inside rockylinux:9 with a stub q at -qBin
#   supervisord supervisor's ServerOptions().realize() inside python:3.12-slim (loads, never starts programs)
#
# Design notes
#  * Helm: `kubectl apply --dry-run=client` still needs API discovery from a live cluster, so it is only run
#    as an extra when a cluster answers. The strict offline check is kubeconform (run from its container,
#    reading stdin), which validates every manifest against the Kubernetes JSON schema with
#    additionalProperties rejected (-strict): unknown fields, wrong types and missing required fields fail.
#  * systemd: `systemd-analyze verify` checks that each ExecStart= binary exists and is executable. We do not
#    need a real kdb+ for that, so a stub executable is created at the -qBin path inside the throwaway
#    container (the official kdbx-q image is licence-gated on portal.dl.kx.com and ships no systemd).
#  * Docker bind mounts only work from under $HOME on Colima, so rendering happens in a temp dir under the repo.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
RENDER="q $ROOT/core/scripts/render.q"
CHART="$ROOT/core/scripts/render/helm"
QBIN=/opt/kx/bin/q
RAHOME=/opt/ra
IMAGE=${IMAGE:-portal.dl.kx.com/kdbx-q:5.0.20260723-rocky9-r1}
K8S_VER=${K8S_VER:-1.30.0}

if [ $# -eq 0 ]; then set -- "$HERE"/render-fixtures/local "$HERE"/render-fixtures/service; fi
WORK=$(mktemp -d "$ROOT/.render-check.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
FAILS=0

# The systemd and supervisord validators as images, built once and cached by Docker (installing the
# packages in a fresh container per check took most of the run)
printf 'FROM rockylinux:9\nRUN dnf -q -y install systemd && dnf clean all\n' | docker build -q -t ra-check-systemd - >/dev/null \
  || { echo "cannot build the systemd validator image"; exit 1; }
printf 'FROM python:3.12-slim\nRUN pip install -q --root-user-action=ignore supervisor\n' | docker build -q -t ra-check-supervisord - >/dev/null \
  || { echo "cannot build the supervisord validator image"; exit 1; }

report() { # name rc log
  if [ "$2" -eq 0 ]; then echo "PASS  $1"; else echo "FAIL  $1"; sed 's/^/        /' "$3" | tail -25; FAILS=$((FAILS+1)); fi
}
render() { # dir target out
  $RENDER -in "$1" -target "$2" -out "$3" -qBin $QBIN -raHome $RAHOME -image "$IMAGE" </dev/null
}

check_compose() { # dir out log
  render "$1" compose "$2" >"$3" 2>&1 || return 1
  docker compose -f "$2/compose.yaml" config -q >>"$3" 2>&1 || return 1
  docker compose -f "$2/compose.yaml" --profile jobs config -q >>"$3" 2>&1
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
check_systemd() {
  render "$1" systemd "$2" >"$3" 2>&1 || return 1
  docker run --rm -v "$2":/units:ro ra-check-systemd sh -c "
    mkdir -p $(dirname $QBIN) $RAHOME; printf '#!/bin/sh\n' >$QBIN; chmod +x $QBIN
    systemd-analyze verify --man=no /units/*.service /units/*.target" >>"$3" 2>&1
}
check_supervisord() {
  render "$1" supervisord "$2" >"$3" 2>&1 || return 1
  docker run --rm -v "$2":/w:ro ra-check-supervisord sh -c '
    python -c "
from supervisor.options import ServerOptions
import glob
o=ServerOptions(); o.realize([\"-c\",glob.glob(\"/w/*.conf\")[0]])
print([(g.name,[p.name for p in g.process_configs]) for g in o.process_group_configs])
assert sum(len(g.process_configs) for g in o.process_group_configs)>0"' >>"$3" 2>&1
}

for dir in "$@"; do
  label=$(basename "$dir")
  for t in compose helm systemd supervisord; do
    out="$WORK/$label-$t"; log="$WORK/$label-$t.log"; mkdir -p "$out"
    "check_$t" "$dir" "$out" "$log"; report "$label/$t" $? "$log"
  done
done
[ $FAILS -eq 0 ] && echo "ALL PASS" || { echo "$FAILS FAILED"; exit 1; }
