#!/bin/bash
# viz/scripts/catalog-test.sh — the catalog step keeps the files the documentation site's Stack Visualizer reads:
# stacks/<stack>/schemas.json and stacks/start.json are current in this checkout, and `catalog.sh -check` names one
# that is stale, missing or left over, as it does a stale snapshot. The stale cases run on a private copy of the
# tree, so the checkout is not written.
#
#   viz/scripts/catalog-test.sh
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RA_HOME="$(cd "$SELF_DIR/../.." && pwd)"
Q="${Q:-$HOME/.kx-modules/bin/q}"; [ -x "$Q" ] || Q=$(command -v q); export Q
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if [ "$2" = 1 ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1"; fi; }
has() { grep -q "$1" "$T/out" && echo 1 || echo 0; }

"$RA_HOME/core/scripts/catalog.sh" -check > "$T/out" 2>&1
ok "this checkout: no generated file is stale" $([ "$(grep -c 'stale' "$T/out")" = 0 ] && echo 1 || echo 0)
# shellcheck disable=SC1091
. "$RA_HOME/tests/resolver/stacks.sh"
for s in $STACKS; do
  if [ -f "$RA_HOME/stacks/$s/stack.json" ]; then ok "$s resolves: its schemas.json is committed" $([ -s "$RA_HOME/stacks/$s/schemas.json" ] && echo 1 || echo 0)
  else ok "$s is refused: it has no schemas.json" $([ ! -e "$RA_HOME/stacks/$s/schemas.json" ] && echo 1 || echo 0); fi
done
ok "start.json: read-only, every root stack, the repository's components, no repository and no path" $(python3 -c '
import json,sys
d=json.load(open(sys.argv[1])); t=open(sys.argv[1]).read()
print(1 if d["readOnly"] and [r["name"] for r in d["roots"]]==sys.argv[2].split() and len(d["components"])>3 and d["repos"]==[] and d["stackFiles"]==[] and sys.argv[3] not in t else 0)' "$RA_HOME/stacks/start.json" "$STACKS" "$RA_HOME")

# a private copy: what the catalog step reads, without the build products
C="$T/tree"; mkdir -p "$C"
( cd "$RA_HOME" && tar -cf - --exclude node_modules --exclude dist --exclude .git --exclude app --exclude docs . ) | ( cd "$C" && tar -xf - )
check() { "$C/core/scripts/catalog.sh" -check > "$T/out" 2>&1; echo $?; }
rc=$(check); ok "the copy checks as the checkout does (no stale file)" $([ "$(grep -c 'stale' "$T/out")" = 0 ] && echo 1 || echo 0)
echo '{"tables":[]}' > "$C/stacks/core/schemas.json"
rc=$(check); ok "a changed schemas.json is named stale, and the check fails ($rc)" $([ "$rc" = 1 ] && [ "$(has '^catalog: stacks/core/schemas.json: stale; run core/scripts/catalog.sh$')" = 1 ] && [ "$(grep -c 'stale' "$T/out")" = 1 ] && echo 1 || echo 0)
ok "... and -check wrote nothing" $([ "$(cat "$C/stacks/core/schemas.json")" = '{"tables":[]}' ] && echo 1 || echo 0)
cp "$RA_HOME/stacks/core/schemas.json" "$C/stacks/core/schemas.json"; rm "$C/stacks/iw/schemas.json"
rc=$(check); ok "a missing schemas.json is named ($rc)" $([ "$rc" = 1 ] && [ "$(has '^catalog: stacks/iw/schemas.json: stale')" = 1 ] && echo 1 || echo 0)
cp "$RA_HOME/stacks/iw/schemas.json" "$C/stacks/iw/schemas.json"; cp "$RA_HOME/stacks/core/schemas.json" "$C/stacks/iw-qs2/schemas.json"
rc=$(check); ok "a schemas.json left beside a refused stack is named ($rc)" $([ "$rc" = 1 ] && [ "$(has '^catalog: stacks/iw-qs2/schemas.json: stale')" = 1 ] && echo 1 || echo 0)
rm "$C/stacks/iw-qs2/schemas.json"; sed -i.bak 's/"instances":6/"instances":7/' "$C/stacks/start.json"
rc=$(check); ok "a changed start.json is named stale ($rc)" $([ "$rc" = 1 ] && [ "$(has '^catalog: stacks/start.json: stale; run core/scripts/catalog.sh$')" = 1 ] && echo 1 || echo 0)
"$C/core/scripts/catalog.sh" > "$T/out" 2>&1
ok "the catalog step writes it again" $([ "$(has '^catalog: wrote stacks/start.json$')" = 1 ] && cmp -s "$C/stacks/start.json" "$RA_HOME/stacks/start.json" && echo 1 || echo 0)

echo "catalog-test: $pass passed, $fail failed"
[ "$fail" = 0 ]
