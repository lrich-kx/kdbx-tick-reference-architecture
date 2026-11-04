#!/bin/bash
# tests/resolver/render-real.sh — render REAL resolver output for every deployment target and validate it.
#
# Resolves these stacks in both host modes (local: bash runner, systemd, supervisord; service: Compose,
# Kubernetes), then hands each stack.json to render-check.sh:
#   iw            intraday-writedown (the tick-x equivalent)
#   iw-qs2        + query-scaling with 2 worker groups
#   iw-qs3-dm-gpu + dual-mode and gpu on 3 workers (GPU resources, per-process env)
#   auth          iw-qs2 + the kx-auth Envoy add-on (a command role, an external role, an extension)
#   gpurte        iw-qs2 + the GPU-runtime capability and a GPU RTE
#
# Usage: bash tests/resolver/render-real.sh [local|service]     (default: both)

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_HOME="$(cd "$HERE/../.." && pwd)"
export RESOLVER_TMP="$HERE/.tmp"
Q="${Q:-$HOME/.kx/bin/q}"
FIX="$HERE/fixtures"
. "$HERE/stacks.sh"
MODES="${1:-local service}"

resolve() (   # resolve OUT BASE MODE [extra-dir...]
  out=$1 base=$2 mode=$3; shift 3
  stack_env "$base"
  # Containers keep their state in the data volume the renderers mount at /data, not in the checkout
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
  dirs="$dirs $HERE/out/render/iw-$m $HERE/out/render/iw-qs2-$m $HERE/out/render/iw-qs3-dm-gpu-$m $HERE/out/render/auth-$m $HERE/out/render/gpurte-$m"
done
echo "resolved:$(for d in $dirs; do printf ' %s' "$(basename "$d")"; done)"
# shellcheck disable=SC2086
bash "$HERE/render-check.sh" $dirs
