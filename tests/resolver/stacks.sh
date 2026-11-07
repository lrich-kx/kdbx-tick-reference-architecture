#!/bin/bash
# tests/resolver/stacks.sh — the stacks under test, shared by run.sh and the render and live suites (sourced, never run).
#
# Every stack gets private directories under RESOLVER_TMP (nothing touches app/), which the stored references
# record, and its own scale knobs. Call stack_env in a subshell.

RESOLVER_TMP="${RESOLVER_TMP:-$RA_HOME/tests/resolver/.tmp}"

# The stacks with a stored reference in golden/. Stack numbers are the plan's.
STACKS="core iw qs2 iw-qs2 iw-qs3-dm iw-qs3-dm-gpu dm"

stack_components() {
  case $1 in
    core)          echo "" ;;                                              # 1
    iw)            echo "intraday-writedown" ;;                            # 2
    qs2)           echo "query-scaling" ;;                                 # 3
    iw-qs2)        echo "intraday-writedown,query-scaling" ;;              # 4
    iw-qs3-dm)     echo "intraday-writedown,query-scaling,dual-mode" ;;    # 5
    iw-qs3-dm-gpu) echo "intraday-writedown,query-scaling,dual-mode,gpu" ;; # 6
    dm)            echo "dual-mode" ;;                                     # 8
    di)            echo "doc-ingest" ;;                                    # render-real only (no reference)
    mcp)           echo "mcp" ;;                                           # helm-live's MCP case (no reference)
    *) echo "unknown stack $1" >&2; return 1 ;;
  esac
}

# stack_resolve OUT STACK HOSTMODE [extra-dir...] — resolve one stack. The resolver composes the settings
# itself; the caller's exports (stack_env, container settings) are the only overrides.
stack_resolve() {
  local out=$1 s=$2 mode=$3 x; shift 3
  x=$(echo "$*" | tr ' ' ',')
  rm -rf "$out"; mkdir -p "$out"
  "${Q:-$HOME/.kx/bin/q}" "$RA_HOME/core/scripts/resolve.q" -out "$out" -components "$(stack_components "$s")" \
    -hostMode "$mode" ${x:+-extra "$x"} < /dev/null
}

# stack_env STACK [MODE] — the stack's scale knobs, and for the bash runner (MODE local, the default) private host
# directories under RESOLVER_TMP. With MODE service there are none: a container's come from the resolver (/data).
stack_env() {
  local d="$RESOLVER_TMP/$1"
  if [ "${2:-local}" = service ]; then unset HDB_DIR TPLOG_DIR PROCESS_LOG_DIR IDB_DIR
  else mkdir -p "$d"; export HDB_DIR="$d/hdb" TPLOG_DIR="$d/tplogs" PROCESS_LOG_DIR="$d/proclogs" IDB_DIR="$d/idb"; fi
  unset RA_SCALE VECTOR_HDB_COUNT CUVS_HDB_COUNT
  case $1 in
    qs2|iw-qs2)    export RA_SCALE=2 ;;
    iw-qs3-dm)     export RA_SCALE=3 VECTOR_HDB_COUNT=2 ;;
    iw-qs3-dm-gpu) export RA_SCALE=3 VECTOR_HDB_COUNT=2 CUVS_HDB_COUNT=1 ;;
  esac
}
