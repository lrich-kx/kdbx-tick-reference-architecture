#!/bin/bash
# tests/resolver/run.sh — the resolved-stack regression: resolve each stack from the component.q tables and compare
# its stack.tsv to the stored reference in golden/ (golden/README.md).   Usage: tests/resolver/run.sh [stack ...]
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_HOME="$(cd "$HERE/../.." && pwd)"
export RESOLVER_TMP="$HERE/.tmp"
Q="${Q:-$HOME/.kx/bin/q}"
# shellcheck disable=SC1091
. "$HERE/stacks.sh"
[ $# -gt 0 ] && STACKS="$*"

one() (   # one stack in its own subshell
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
