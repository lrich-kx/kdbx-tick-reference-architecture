#!/bin/bash
# core/scripts/catalog.sh — the catalog step: regenerate what is generated from the components' sources.
#
#   core/scripts/catalog.sh [-check] [add-on-dir ...]
#
# With no directory, for every component in the repo: each needs.q (from the @needs in its scripts' and extension
# files' qdoc) and CARD.md, a card per root stack (stacks/<s>.md) and CATALOG.md, their index. With directories,
# for those add-ons only (as the resolver's -extra takes them): each one's needs.q and CARD.md beside its
# component.q. Run it after editing a component.q, a README's opening or a script's qdoc; the resolver refuses a
# needs.q whose sources have changed. -check writes nothing and exits 1 when anything is out of date.
# Beside each card, stacks/<s>/stack.json is the stack as the resolver wrote it, or stacks/<s>/refusal.json for a stack
# it refuses (the Stack Visualizer's pages in the docs read them; -check fails when one is stale). A refused root stack
# gets no card, and the step exits 1 after the snapshots, naming it.
# CARDS=0 skips the cards. Needs a qdoc parser, which the resolver does not: the pure-q parser (kx.ax.qdoc.parser,
# else kx.qdocparser) when it is on the module path (QPATH), else kx.ax; RA_QDOC=qdocparser|ax forces one
# (core/scripts/qdoc.q). It is chosen once,
# printed, and exported, so every step of the run uses the same one.
#
# The command lines on the cards come from resolving each root stack (tests/resolver/stacks.sh: STACKS, with
# their scale) and each component on its own, in a clean environment, so they are the same on every machine.
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RA_HOME="$(cd "$SELF_DIR/../.." && pwd)"
Q="${Q:-$HOME/.kx/bin/q}"
check=0; [ "${1:-}" = -check ] && { check=1; shift; }
RA_QDOC=$("$Q" "$SELF_DIR/qdoc.q" -which < /dev/null) || exit 1; export RA_QDOC
echo "catalog: qdoc parser $("$Q" "$SELF_DIR/qdoc.q" -module < /dev/null)"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
x=""; for d in "$@"; do x="$x${x:+,}$(cd "$d" && pwd)" || exit 1; done
clean() { env -i HOME="$HOME" PATH="$PATH" ${QHOME:+QHOME="$QHOME"} ${QLIC:+QLIC="$QLIC"} "$@"; }
resolve() { clean "$Q" "$RA_HOME/core/scripts/resolve.q" "$@" < /dev/null; }

# 1. the contract, then every needs.q
resolve -components all ${x:+-extra "$x"} -contract "$tmp" >/dev/null || exit 1
"$Q" "$RA_HOME/core/scripts/generate.q" -contract "$tmp/contract" -what needs ${x:+-extras 1} -check $check < /dev/null || exit 1
[ "${CARDS:-1}" = 0 ] && exit 0


# 2. the stacks the cards and snapshots read: each root stack (in the repo), and each component on its own
st="$tmp/stacks"; mkdir -p "$st/root" "$st/own"
roots=""; refused=""
if [ -z "$x" ]; then
  # shellcheck disable=SC1091
  . "$RA_HOME/tests/resolver/stacks.sh"
  for s in $STACKS; do
    knobs=$(stack_env "$s"; for k in RA_SCALE VECTOR_HDB_COUNT CUVS_HDB_COUNT; do v=$(eval echo "\${$k:-}"); [ -n "$v" ] && echo "$k=$v"; done)
    mkdir -p "$st/root/$s"; echo "$knobs" | sed '/^$/d' > "$st/root/$s/knobs"
    # shellcheck disable=SC2086
    # a stack the resolver refuses leaves its refusal.json in the directory; the snapshots below record it
    clean $knobs "$Q" "$RA_HOME/core/scripts/resolve.q" -out "$st/root/$s" -components "$(stack_components "$s")" < /dev/null >/dev/null 2>&1 \
      || { refused="$refused ${s}"; [ -f "$st/root/$s/refusal.json" ] || { echo "catalog: root stack $s does not resolve"; exit 1; }; }
    roots="$roots${roots:+,}$s"
  done
  # the snapshots: stacks/<s>/stack.json, or refusal.json for a refused stack (the Stack Visualizer's pages read them)
  [ "$check" = 1 ] || for s in ${roots//,/ }; do mkdir -p "$RA_HOME/stacks/$s"; done
  "$Q" "$RA_HOME/core/scripts/generate.q" -contract "$tmp/contract" -what snapshots -stacks "$st" -roots "$roots" -check $check < /dev/null || exit 1
  for s in $refused; do
    echo "catalog: root stack $s does not resolve: $(sed -n 's/.*"message":"\([^"]*\)".*/\1/p' "$st/root/$s/refusal.json" | head -c 300)"
  done
  [ -z "$refused" ] || { echo "catalog: no card for a refused root stack:$refused"; exit 1; }
  for f in "$RA_HOME"/components/*/component.q; do
    c=$(basename "$(dirname "$f")"); case $c in _*|deploy) continue ;; esac
    o="$st/own/$c"; mkdir -p "$o"; echo "\$RA_HOME/components/$c" > "$o/target"
    resolve -out "$o/r" -components "$c" >/dev/null 2>"$o/err" && mv "$o/r/stack.json" "$o/" || grep '^resolve: ' "$o/err" > "$o/error"
  done
else
  i=0; for d in ${x//,/ }; do
    i=$((i+1)); o="$st/own/x$i"; mkdir -p "$o"; echo "$d" > "$o/target"
    resolve -out "$o/r" -extra "$d" >/dev/null 2>"$o/err" && mv "$o/r/stack.json" "$o/" || grep '^resolve: ' "$o/err" > "$o/error"
  done
fi
mkdir -p "$RA_HOME/stacks"
"$Q" "$RA_HOME/core/scripts/generate.q" -contract "$tmp/contract" -what cards -stacks "$st" ${roots:+-roots "$roots"} ${x:+-extras 1} -check $check < /dev/null
