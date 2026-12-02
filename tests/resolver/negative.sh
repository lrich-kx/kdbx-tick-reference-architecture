#!/bin/bash
# tests/resolver/negative.sh — each negative/<case>/component.q, added to the core stack through
# -extra, must make resolve.q exit 1 with "resolve: ..." containing negative/<case>/expect. A case's stand-in role
# runs core/src/tick.q, which declares no @needs, so it needs no needs.q; the cases about needs have their own
# scripts, and tests/resolver/catalog.sh keeps their needs.q current (stale-needs' is stale on purpose).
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
# -env is gone: the caller sources the file (stack.sh -e), so the resolver refuses the flag and says so
msg=$("$Q" "$RA_HOME/core/scripts/resolve.q" -out "$HERE/out/negative" -env /dev/null < /dev/null 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && echo "$msg" | grep -q "^resolve: -env is gone: source the file"; then echo "PASS -env: $msg"; pass=$((pass+1))
else echo "FAIL -env (rc=$rc): $msg"; fail=$((fail+1)); fi
# no arguments: the usage, and exit 1
msg=$("$Q" "$RA_HOME/core/scripts/resolve.q" < /dev/null 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && echo "$msg" | grep -q "^resolve: usage: "; then echo "PASS no arguments: $msg" | cut -c1-150; pass=$((pass+1))
else echo "FAIL no arguments (rc=$rc): $msg"; fail=$((fail+1)); fi
# components that are not attachable, named explicitly: deploy and a template (_*)
for c in deploy _template; do
  msg=$("$Q" "$RA_HOME/core/scripts/resolve.q" -show -components "$c" < /dev/null 2>&1 >/dev/null); rc=$?
  if [ "$rc" -eq 1 ] && echo "$msg" | grep -q "^resolve: component $c is not attachable"; then echo "PASS -components $c: $msg" | cut -c1-150; pass=$((pass+1))
  else echo "FAIL -components $c (rc=$rc): $msg"; fail=$((fail+1)); fi
done
# components that require each other: a scratch repo of links to this one, plus two that form a cycle
cy=$(mktemp -d); mkdir -p "$cy/components"
for e in "$RA_HOME"/*; do [ "$(basename "$e")" = components ] || ln -s "$e" "$cy/"; done
for e in "$RA_HOME"/components/*; do ln -s "$e" "$cy/components/"; done
for p in "ring-a ring-b" "ring-b ring-a"; do set -- $p; mkdir "$cy/components/$1"
  printf '.comp.name:`$"%s";\n.comp.requires:enlist `$"%s";\n.comp.version:"0.1.0";\n.comp.core:"%s";\n.comp.modules:`symbol$();\n' \
    "$1" "$2" "$(cat "$RA_HOME/core/VERSION")" > "$cy/components/$1/component.q"; done
msg=$(RA_HOME=$cy "$Q" "$cy/core/scripts/resolve.q" -show -components ring-a < /dev/null 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && echo "$msg" | grep -q "^resolve: components require each other: ring-a -> ring-b -> ring-a"; then echo "PASS requires cycle: $msg" | cut -c1-150; pass=$((pass+1))
else echo "FAIL requires cycle (rc=$rc): $msg"; fail=$((fail+1)); fi
rm -rf "$cy"
echo "---- negative: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
