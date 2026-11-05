#!/bin/bash
# tests/resolver/catalog.sh — CATALOG.md must be what the contracts generate, and every component's and fixture's
# qdoc must agree with its contract, and every component's README open with its fixed section
# (core/scripts/doclint.q), with a negative case per lint rule in doclint/.
# UPDATE=1 rewrites CATALOG.md.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RA_HOME="$(cd "$HERE/../.." && pwd)"
Q="${Q:-$HOME/.kx/bin/q}"
out="$HERE/out/catalog"; rm -rf "$out"; mkdir -p "$out"
env -u RA_HOME "$Q" "$RA_HOME/core/scripts/resolve.q" -components all -catalog "$out/CATALOG.md" -out "$out" < /dev/null >/dev/null || { echo "FAIL catalogue did not generate"; exit 1; }
if [ "${UPDATE:-0}" = 1 ]; then cp "$out/CATALOG.md" "$RA_HOME/CATALOG.md"; echo "updated CATALOG.md"; exit 0; fi
if diff -u "$RA_HOME/CATALOG.md" "$out/CATALOG.md" > "$out/diff"; then echo "PASS CATALOG.md is current"
else echo "FAIL CATALOG.md is stale; regenerate with UPDATE=1 bash tests/resolver/catalog.sh"; head -20 "$out/diff"; exit 1; fi

# the qdoc lint, on every component, then on every test fixture (as add-ons beside them)
if lint=$("$Q" "$RA_HOME/core/scripts/doclint.q" -contract "$out/contract" < /dev/null 2>&1); then echo "$lint"
else echo "FAIL doclint"; echo "$lint"; exit 1; fi
fx=$(ls -d "$HERE"/fixtures/*/ | sed 's|/$||' | paste -sd, -); o="$out/doclint-fixtures"; mkdir -p "$o"
env -u RA_HOME "$Q" "$RA_HOME/core/scripts/resolve.q" -components all -extra "$fx" -catalog "$o/CATALOG.md" -out "$o" < /dev/null >/dev/null \
  || { echo "FAIL doclint fixtures: the fixtures did not load"; exit 1; }
if lint=$("$Q" "$RA_HOME/core/scripts/doclint.q" -contract "$o/contract" < /dev/null 2>&1); then echo "$lint (with the fixtures)"
else echo "FAIL doclint fixtures"; echo "$lint"; exit 1; fi

# each case in doclint/ is a component whose script breaks one rule (good/ breaks none): its lint output must
# contain the case's expect line
fail=0
for d in "$HERE"/doclint/*/; do
  c=$(basename "$d"); o="$out/doclint-$c"; mkdir -p "$o"
  env -u RA_HOME "$Q" "$RA_HOME/core/scripts/resolve.q" -extra "$d" -catalog "$o/CATALOG.md" -out "$o" < /dev/null >/dev/null \
    || { echo "FAIL doclint/$c: the case did not resolve"; fail=1; continue; }
  got=$("$Q" "$RA_HOME/core/scripts/doclint.q" -contract "$o/contract" -components "lint-$c" < /dev/null 2>&1); rc=$?
  want=$(cat "$d/expect")
  if [ "$c" = good ]; then [ $rc = 0 ] && ok=1 || ok=0; else [ $rc = 1 ] && ok=1 || ok=0; fi
  if [ $ok = 1 ] && grep -qF -- "$want" <<< "$got"; then echo "PASS doclint/$c: $(head -1 <<< "$got")"
  else echo "FAIL doclint/$c (exit $rc), wanted: $want"; echo "$got"; fail=1; fi
done
[ $fail = 0 ]
