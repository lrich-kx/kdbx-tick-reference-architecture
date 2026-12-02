#!/bin/bash
# viz/scripts/render-stacks.sh [OUT] — render every root stack that resolves for each target, for the deployment
# view: OUT/<stack>/deploy/<target>/stack.json (resolved for that target's host mode: service for Compose and
# Helm, local for systemd and supervisord) and units.json (render.q's), and OUT/<stack>/deploy/index.json, the
# targets that rendered. Default OUT is viz/public/stacks, beside resolve-stacks.sh's output.
set -u
RA_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"; export RA_HOME
OUT="${1:-$RA_HOME/viz/public/stacks}"
Q="${Q:-$HOME/.kx/bin/q}"
. "$RA_HOME/tests/resolver/stacks.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

# render_one STACK TARGET MODE DEST — in a subshell, with the stack's scale knobs
render_one() (
  unset RA_SCALE VECTOR_HDB_COUNT CUVS_HDB_COUNT
  case $1 in
    qs2|iw-qs2)    export RA_SCALE=2 ;;
    iw-qs3-dm)     export RA_SCALE=3 VECTOR_HDB_COUNT=2 ;;
    iw-qs3-dm-gpu) export RA_SCALE=3 VECTOR_HDB_COUNT=2 CUVS_HDB_COUNT=1 ;;
  esac
  r="$tmp/$1-$2"; rm -rf "$r"; mkdir -p "$r/resolved" "$r/rendered"
  "$Q" "$RA_HOME/core/scripts/resolve.q" -out "$r/resolved" -components "$(stack_components "$1")" -hostMode "$3" < /dev/null > /dev/null 2>&1 || exit 1
  "$Q" "$RA_HOME/core/scripts/render.q" -in "$r/resolved" -target "$2" -out "$r/rendered" < /dev/null > /dev/null 2>&1 || exit 1
  [ -f "$r/rendered/units.json" ] || exit 1
  mkdir -p "$4"; cp "$r/resolved/stack.json" "$r/rendered/units.json" "$4/"
)

for s in $STACKS; do
  done_targets=""
  for tm in compose:service helm:service systemd:local supervisord:local; do
    t=${tm%%:*}; m=${tm##*:}
    if render_one "$s" "$t" "$m" "$OUT/$s/deploy/$t"; then done_targets="$done_targets${done_targets:+,}\"$t\""; fi
  done
  if [ -n "$done_targets" ]; then mkdir -p "$OUT/$s/deploy"; echo "[$done_targets]" > "$OUT/$s/deploy/index.json"; echo "render-stacks: $s ($done_targets)"
  else echo "render-stacks: $s not rendered"; fi
done
