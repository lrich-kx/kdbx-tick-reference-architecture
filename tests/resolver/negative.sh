#!/bin/bash
# tests/resolver/negative.sh — each negative/<case>/roles.q, added to the core stack through
# -extra, must make resolve.q exit 1 with "resolve: ..." naming the rule (negative/<case>/expect).
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_HOME="$(cd "$HERE/../.." && pwd)"
export RESOLVER_TMP="$HERE/.tmp"
Q="${Q:-$HOME/.kx/bin/q}"
# shellcheck disable=SC1091
. "$HERE/stacks.sh"
pass=0; fail=0
run() (
  stack_env core
  stack_resolve "$HERE/out/negative" core local "$1" 2>&1 >/dev/null
)
for d in "$HERE"/negative/*/; do
  c=$(basename "$d"); want=$(cat "$d/expect")
  msg=$(run "$d"); rc=$?
  if [ "$rc" -eq 1 ] && echo "$msg" | grep -q "^resolve: " && echo "$msg" | grep -qi -- "$want"; then
    echo "PASS $c: $(echo "$msg" | grep '^resolve: ' | head -1 | cut -c1-150)"; pass=$((pass+1))
  else
    echo "FAIL $c (rc=$rc, wanted '$want'): $msg" | head -3; fail=$((fail+1))
  fi
done
echo "---- negative: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
