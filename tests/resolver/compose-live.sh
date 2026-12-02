#!/bin/bash
# tests/resolver/compose-live.sh — deploy a resolved stack with Docker Compose and prove it runs.
#
# The same pipeline as the bash runner, with a container target:
#   resolve (service host mode, container settings)  ->  render compose  ->  docker compose up
# then the checks in live-lib.sh, then `down -v`. Nothing here is specific to a role: the stack is whatever
# the contracts resolve to.
#
# Usage: bash tests/resolver/compose-live.sh [stack] [extra-component-dir...]
#   stack  one of tests/resolver/stacks.sh (default iw); extras as for addons.sh, e.g. the sample add-on:
#          bash tests/resolver/compose-live.sh iw tests/resolver/fixtures/probe
#   KEEP=1 leaves the stack running

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_HOME="$(cd "$HERE/../.." && pwd)"
export RESOLVER_TMP="$HERE/.tmp"
Q="${Q:-$HOME/.kx/bin/q}"
. "$HERE/stacks.sh"
. "$HERE/live-lib.sh"
STACK="${1:-iw}"; shift 2>/dev/null
EXTRAS="$*"
IMAGE="${IMAGE:-kdbx-ra:dev}"
PROJECT="ra-live"
OUT="$HERE/out/live/$STACK"

echo "── build $IMAGE (official KDB-X image + vendored kx.log and printf, /data owned by kx) ──"
docker build -q --target runtime -t "$IMAGE" -f "$RA_HOME/core/scripts/render/docker/Dockerfile" "$RA_HOME" >/dev/null || { echo "build failed"; exit 1; }

echo "── resolve $STACK${EXTRAS:+ + $EXTRAS} for containers (service host mode) ──"
live_resolve "$STACK" "$OUT" "$EXTRAS" || { echo "resolve failed"; exit 1; }
"$Q" "$RA_HOME/core/scripts/render.q" -in "$OUT" -target compose -out "$OUT" -image "$IMAGE" -project "$PROJECT" < /dev/null >/dev/null || { echo "render failed"; exit 1; }
echo "  rendered $OUT/compose.yaml ($(grep -c '^  [a-z0-9-]*:$' "$OUT/compose.yaml") services)"

dc() { RA_REPO="$RA_HOME" docker compose -p "$PROJECT" -f "$OUT/compose.yaml" "$@"; }
dc down -v --remove-orphans >/dev/null 2>&1

echo "── docker compose up ──"
dc up -d --wait --wait-timeout 120 >/dev/null 2>"$OUT/up.err"; check $? "every service started (compose up --wait)"
[ -s "$OUT/up.err" ] && sed 's/^/        /' "$OUT/up.err" | tail -5

want=$(live_services "$OUT")
running=$(dc ps --status running --format '{{.Service}}' | sort | tr '\n' ' ' | sed 's/ $//')
[ "$running" = "$want" ]; check $? "running containers = the resolved stack: $running"
dexec() { dc exec -T "$1" sh -c "$2"; }
live_setup "$OUT" dexec
live_volumes "$OUT" dexec

# Public ports are published on the same number, so the host reaches them directly
live_probe "$OUT" "$(live_port "$OUT" gw)" "$(live_port "$OUT" rest)"
dc logs --no-color > "$OUT/logs.txt" 2>/dev/null; live_no_errors "$OUT/logs.txt"
live_addon "$OUT" "$(live_port "$OUT" gw)" "$OUT/logs.txt"

if [ "${KEEP:-0}" = 1 ]; then echo "kept: RA_REPO=$RA_HOME docker compose -p $PROJECT -f $OUT/compose.yaml down -v"
else dc down -v --remove-orphans >/dev/null 2>&1; fi
echo "---- compose-live $STACK: $([ $fails = 0 ] && echo PASS || echo "$fails failed")"
[ $fails = 0 ]
