#!/bin/bash
# tests/resolver/run.sh — resolve each stack from the component.q tables (no hooks, no component env hooks) and compare
# to the golden output of Nick's launcher.   Usage: tests/resolver/run.sh [stack ...]   (default: all of $STACKS)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_HOME="$(cd "$HERE/../.." && pwd)"
export RESOLVER_TMP="$HERE/.tmp"
Q="${Q:-$HOME/.kx/bin/q}"
# shellcheck disable=SC1091
. "$HERE/stacks.sh"
[ $# -gt 0 ] && STACKS="$*"

one() (   # one stack in its own subshell: component.q tables only, no hooks
  s=$1
  cd "$RA_HOME" || exit 2
  stack_env "$s"
  stack_resolve "$HERE/out/$s" "$s" local || exit 2
  "$Q" "$HERE/compare.q" -stack "$s" < /dev/null
)

pass=0; fail=0; skip=0; failed=""
for s in $STACKS; do
  if [ ! -f "$HERE/golden/$s.tsv" ]; then echo "SKIP $s (no golden/$s.tsv)"; skip=$((skip+1)); continue; fi
  comps=$(stack_components "$s") || { echo "SKIP $s (unknown stack)"; skip=$((skip+1)); continue; }
  missing=""
  for c in ${comps//,/ }; do [ -f "$RA_HOME/components/$c/component.q" ] || missing="$missing $c"; done
  if [ -n "$missing" ]; then echo "SKIP $s (no component.q for:$missing)"; skip=$((skip+1)); continue; fi
  if one "$s"; then echo "PASS $s"; pass=$((pass+1)); else echo "FAIL $s"; fail=$((fail+1)); failed="$failed $s"; fi
done
echo "---- $pass passed, $fail failed, $skip skipped${failed:+ (failed:$failed)}"
[ "$fail" -eq 0 ]
