#!/bin/bash
# core/scripts/catalog.sh — the catalog step: regenerate what is generated from the components' sources.
#
#   core/scripts/catalog.sh [-check] [add-on-dir ...]
#
# With no directory, for every component in the repo: each needs.q (core/scripts/generate.q, from the @needs in
# its scripts' and extension files' qdoc) and CATALOG.md. With directories, for those add-ons only (as the
# resolver's -extra takes them), writing each one's needs.q beside its component.q. Run it after editing an
# @param or @needs; the resolver refuses a needs.q whose sources have changed. -check writes nothing and exits 1
# when anything is out of date. Needs kx.ax (the qdoc parser); the resolver does not.
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RA_HOME="$(cd "$SELF_DIR/../.." && pwd)"
Q="${Q:-$HOME/.kx/bin/q}"
check=0; [ "${1:-}" = -check ] && { check=1; shift; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
x=""; for d in "$@"; do x="$x${x:+,}$(cd "$d" && pwd)" || exit 1; done
env -u RA_HOME "$Q" "$RA_HOME/core/scripts/resolve.q" -components all ${x:+-extra "$x"} -contract "$tmp" < /dev/null >/dev/null || exit 1
"$Q" "$RA_HOME/core/scripts/generate.q" -contract "$tmp/contract" ${x:+-extras 1} -check $check < /dev/null || exit 1
[ -n "$x" ] && exit 0
env -u RA_HOME "$Q" "$RA_HOME/core/scripts/resolve.q" -components all -catalog "$tmp/CATALOG.md" < /dev/null >/dev/null || exit 1
if [ $check = 1 ]; then
  diff -q "$RA_HOME/CATALOG.md" "$tmp/CATALOG.md" >/dev/null || { echo "catalog: CATALOG.md is stale; run core/scripts/catalog.sh"; exit 1; }
  echo "catalog: CATALOG.md current"
else
  cmp -s "$RA_HOME/CATALOG.md" "$tmp/CATALOG.md" || { cp "$tmp/CATALOG.md" "$RA_HOME/CATALOG.md"; echo "catalog: wrote CATALOG.md"; }
fi
