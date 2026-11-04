#!/bin/bash
# tests/resolver/golden.sh — capture the expected launch plan from Nick's own launcher.
#
# Usage: tests/resolver/golden.sh [stack ...]      (default: every stack in $STACKS)
# Writes tests/resolver/golden/<stack>.tsv: NAME <TAB> ENV <TAB> CMD, one line per launch, in
# launch order; lists inside a column joined with the ASCII unit separator (FORMAT.md section 5).
#
# Replays core/scripts/startup.sh up to and including the component `start` hooks, with
# launch_q replaced by a recorder and every blocking call neutralised. Nothing is started,
# nothing is written outside tests/resolver/.tmp and tests/resolver/golden. Idempotent.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_HOME="$(cd "$HERE/../.." && pwd)"
export RESOLVER_TMP="$HERE/.tmp"
# shellcheck disable=SC1091
. "$HERE/stacks.sh"
OUTDIR="$HERE/golden"
mkdir -p "$OUTDIR" "$RESOLVER_TMP"
[ $# -gt 0 ] && STACKS="$*"

capture() (   # one stack, in its own subshell
  stack=$1
  out="$OUTDIR/$stack.tsv"; tmp="$RESOLVER_TMP/$stack.golden.part"
  : > "$tmp"
  # Host-independent: no libcuvs probing result may leak into the recorded env
  unset CUVS_LIB_PATH LD_LIBRARY_PATH RA_COMPONENTS RA_EXT_ALL RDB_HDB_PORTS RDB_ROLE GW_RDB_PORT GW_HDB_PORT GW_NO_REST
  for v in $(compgen -e | grep '^RA_EXT_'); do unset "$v"; done
  export RA_HOME RESOLVER_TMP RA_SKIP_MODULE_CHECK=1   # only the host module probe; launches nothing
  # shellcheck disable=SC1091
  . "$RA_HOME/core/scripts/lib/launch.sh"
  ra_init
  S_FLAG=0
  stack_env "$stack"

  US=$'\x1f'; TAB=$'\t'
  # Recorder: Nick's launch_q body, with the final `env ... &` replaced by recording argv.
  launch_q() {
    local name=$1; shift
    local c extra="" penv=""
    for c in $RA_COMPONENTS; do
      extra="$extra $(ra_call "$c" core_args "$name" 2>/dev/null)"
      penv="$penv $(ra_call "$c" core_env "$name" 2>/dev/null)"
    done
    local -a argv envs
    # shellcheck disable=SC2086
    argv=(q "$@" -s "$S_FLAG" $TLS_FLAG $extra -procName "$name")
    envs=()
    local var val w
    var="RA_EXT_$name"; val="${!var:-}"
    [ -n "$val" ] && envs+=("$var=$val")
    [ -n "${RA_EXT_ALL:-}" ] && envs+=("RA_EXT_ALL=$RA_EXT_ALL")
    # shellcheck disable=SC2086
    for w in $penv; do envs+=("$w"); done
    local e="" a=""
    for w in ${envs[@]+"${envs[@]}"}; do e="${e:+$e$US}$w"; done
    for w in "${argv[@]}"; do a="${a:+$a$US}$w"; done
    printf '%s\t%s\t%s\n' "$name" "$e" "$a" >> "$tmp"
  }
  ra_wait_port() { return 0; }

  ra_resolve_components "$(stack_components "$stack")"
  ra_env_compose ""
  ra_source_hooks
  # hooks are sourced: re-assert the overrides in case any hook defined them
  ra_wait_port() { return 0; }
  sleep() { :; }

  # stdout carries only "Started"/summary noise; stderr (cuvs warnings etc.) is dropped too
  {
    for c in $RA_COMPONENTS; do ra_call "$c" env; done
    ra_ensure_dirs
    for c in $RA_COMPONENTS; do ra_call "$c" pre_core; done
    core_launch TP
    core_launch RDB
    core_launch HDB
    core_launch FH
    core_launch RTE
    core_launch GW
    for c in $RA_COMPONENTS; do ra_call "$c" start; done
  } >/dev/null 2>&1
  # Portable: this checkout's path becomes $RA_HOME, which compare.q normalises on any machine
  sed "s|$RA_HOME/|\$RA_HOME/|g" "$tmp" > "$out" && rm -f "$tmp"
)

rc=0
for s in $STACKS; do
  # shellcheck disable=SC2091
  if capture "$s"; then
    printf '%-14s %2d launches -> golden/%s.tsv\n' "$s" "$(wc -l < "$OUTDIR/$s.tsv" | tr -d ' ')" "$s"
  else
    echo "golden: $s FAILED" >&2; rc=1
  fi
done
exit $rc
