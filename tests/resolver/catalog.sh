#!/bin/bash
# tests/resolver/catalog.sh — CATALOG.md must be what the contracts generate. UPDATE=1 rewrites it.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RA_HOME="$(cd "$HERE/../.." && pwd)"
Q="${Q:-$HOME/.kx/bin/q}"
out="$HERE/out/catalog"; rm -rf "$out"; mkdir -p "$out"
env -u RA_HOME "$Q" "$RA_HOME/core/scripts/resolve.q" -components all -catalog "$out/CATALOG.md" -out "$out" < /dev/null >/dev/null || { echo "FAIL catalogue did not generate"; exit 1; }
if [ "${UPDATE:-0}" = 1 ]; then cp "$out/CATALOG.md" "$RA_HOME/CATALOG.md"; echo "updated CATALOG.md"; exit 0; fi
if diff -u "$RA_HOME/CATALOG.md" "$out/CATALOG.md" > "$out/diff"; then echo "PASS CATALOG.md is current"
else echo "FAIL CATALOG.md is stale; regenerate with UPDATE=1 bash tests/resolver/catalog.sh"; head -20 "$out/diff"; exit 1; fi
