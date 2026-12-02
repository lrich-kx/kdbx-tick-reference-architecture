#!/bin/bash
# viz/scripts/resolve-stacks.sh [OUT] — resolve every root stack into OUT/<stack>/ (default viz/public/stacks), for
# the static pages and the tests. The root stacks and their scale knobs are tests/resolver/stacks.sh's. A stack the
# resolver refuses gets its refusal (stdout and stderr) in OUT/<stack>/refused.txt and no stack.json.
set -u
RA_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"; export RA_HOME
OUT="${1:-$RA_HOME/viz/public/stacks}"
Q="${Q:-$HOME/.kx/bin/q}"
. "$RA_HOME/tests/resolver/stacks.sh"
mkdir -p "$OUT"
# resolve_one STACK DIR — in a subshell, with the stack's scale knobs
resolve_one() (
  unset RA_SCALE VECTOR_HDB_COUNT CUVS_HDB_COUNT
  case $1 in
    qs2|iw-qs2)    export RA_SCALE=2 ;;
    iw-qs3-dm)     export RA_SCALE=3 VECTOR_HDB_COUNT=2 ;;
    iw-qs3-dm-gpu) export RA_SCALE=3 VECTOR_HDB_COUNT=2 CUVS_HDB_COUNT=1 ;;
  esac
  "$Q" "$RA_HOME/core/scripts/resolve.q" -out "$2" -components "$(stack_components "$1")" < /dev/null
)
list=""
for s in $STACKS; do
  d="$OUT/$s"; rm -rf "$d"; mkdir -p "$d"
  msg=$(resolve_one "$s" "$d" 2>&1)
  if [ -f "$d/stack.json" ]; then
    rm -f "$d/stack.tsv" "$d/stack.env" "$d/stack.modules"
    "$Q" "$RA_HOME/viz/scripts/sources.q" -in "$d" -out "$d/sources.json" -q < /dev/null || echo "resolve-stacks: $s: sources.json failed" >&2
    echo "resolve-stacks: $s"
  else
    printf '%s\n' "$msg" > "$d/refused.txt"; echo "resolve-stacks: $s refused"
  fi
  list="$list${list:+,}\"$s\""
done
echo "[$list]" > "$OUT/index.json"
# the deployment view: each stack rendered for every target
"$RA_HOME/viz/scripts/render-stacks.sh" "$OUT"
