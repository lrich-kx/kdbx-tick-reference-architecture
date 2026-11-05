#!/bin/bash
# tests/resolver/catalog.sh — everything the catalog step generates is current (core/scripts/catalog.sh -check:
# every needs.q and card, in the repo and in the test fixtures, the root stacks' cards and CATALOG.md), every
# component's and fixture's qdoc
# agrees with its contract, and every component's README opens with its fixed section (core/scripts/doclint.q),
# with a negative case per lint rule in doclint/.
# UPDATE=1 regenerates instead of checking (core/scripts/catalog.sh, then the same for the fixtures).
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RA_HOME="$(cd "$HERE/../.." && pwd)"
Q="${Q:-$HOME/.kx/bin/q}"
out="$HERE/out/catalog"; rm -rf "$out"; mkdir -p "$out"
# the add-on directories with generated files: the fixtures (needs.q and CARD.md), and the negative cases whose
# scripts declare @needs (needs.q only; stale-needs is stale on purpose, and needs-without-file has none)
fx=$(ls -d "$HERE"/fixtures/*/); ng=$(ls -d "$HERE"/negative/{unmet-need,cycle}/)
cat="$RA_HOME/core/scripts/catalog.sh"
if [ "${UPDATE:-0}" = 1 ]; then
  bash "$cat" && bash "$cat" $fx && CARDS=0 bash "$cat" $ng; exit $?
fi
if r=$(bash "$cat" -check 2>&1) && r=$r$'\n'$(bash "$cat" -check $fx 2>&1) && r=$r$'\n'$(CARDS=0 bash "$cat" -check $ng 2>&1); then
  echo "PASS generated files are current (every needs.q, CARD.md, stacks/*.md and CATALOG.md)"
else echo "FAIL generated files are stale; regenerate with UPDATE=1 bash tests/resolver/catalog.sh"; echo "$r"; exit 1; fi

# the qdoc lint, on every component, then on every test fixture (as add-ons beside them)
env -u RA_HOME "$Q" "$RA_HOME/core/scripts/resolve.q" -components all -contract "$out" < /dev/null >/dev/null || { echo "FAIL the contract did not save"; exit 1; }
if lint=$("$Q" "$RA_HOME/core/scripts/doclint.q" -contract "$out/contract" < /dev/null 2>&1); then echo "$lint"
else echo "FAIL doclint"; echo "$lint"; exit 1; fi
fx=$(ls -d "$HERE"/fixtures/*/ | sed 's|/$||' | paste -sd, -); o="$out/doclint-fixtures"; mkdir -p "$o"
env -u RA_HOME "$Q" "$RA_HOME/core/scripts/resolve.q" -components all -extra "$fx" -contract "$o" < /dev/null >/dev/null \
  || { echo "FAIL doclint fixtures: the fixtures did not load"; exit 1; }
if lint=$("$Q" "$RA_HOME/core/scripts/doclint.q" -contract "$o/contract" < /dev/null 2>&1); then echo "$lint (with the fixtures)"
else echo "FAIL doclint fixtures"; echo "$lint"; exit 1; fi

# each case in doclint/ is a component whose script breaks one rule (good/ breaks none): its lint output must
# contain the case's expect line
fail=0
for d in "$HERE"/doclint/*/; do
  c=$(basename "$d"); o="$out/doclint-$c"; mkdir -p "$o"
  env -u RA_HOME "$Q" "$RA_HOME/core/scripts/resolve.q" -extra "$d" -contract "$o" < /dev/null >/dev/null \
    || { echo "FAIL doclint/$c: the case did not resolve"; fail=1; continue; }
  got=$("$Q" "$RA_HOME/core/scripts/doclint.q" -contract "$o/contract" -components "lint-$c" < /dev/null 2>&1); rc=$?
  want=$(cat "$d/expect")
  if [ "$c" = good ]; then [ $rc = 0 ] && ok=1 || ok=0; else [ $rc = 1 ] && ok=1 || ok=0; fi
  if [ $ok = 1 ] && grep -qF -- "$want" <<< "$got"; then echo "PASS doclint/$c: $(head -1 <<< "$got")"
  else echo "FAIL doclint/$c (exit $rc), wanted: $want"; echo "$got"; fail=1; fi
done
[ $fail = 0 ]
