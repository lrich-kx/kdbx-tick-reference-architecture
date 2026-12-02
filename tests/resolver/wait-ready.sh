#!/bin/bash
# tests/resolver/wait-ready.sh -- the wait script's contract (core/scripts/render/wait-ready.sh, ADDONS.md Readiness):
# a cmd check that passes at once exits 0; one that becomes ready after a delay exits 0 once it does; one that
# never does exits 1 at the timeout; bad usage exits 2; the none and q kinds need a live q instance, checked too.
# Usage: tests/resolver/wait-ready.sh
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
WAIT="$ROOT/core/scripts/render/wait-ready.sh"
Q="${Q:-$HOME/.kx/bin/q}"
WORK="$(mktemp -d)"
trap 'kill $QPID 2>/dev/null; rm -rf "$WORK"' EXIT
FAILS=0
expect() { # name expected-rc actual-rc
  if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (exit $3, want $2)"; FAILS=$((FAILS+1)); fi
}

export RA_HOME="$ROOT"

sh "$WAIT" cmd true 1 5 2>/dev/null;              expect "cmd check that passes at once" 0 $?
sh "$WAIT" cmd false 1 2 2>/dev/null;             expect "cmd check that never passes times out" 1 $?
( sleep 2; touch "$WORK/go" ) &
sh "$WAIT" cmd "test -f $WORK/go" 1 10 2>/dev/null; expect "cmd check that passes after a delay" 0 $?
sh "$WAIT" bogus x 1 2 2>/dev/null;               expect "unknown kind is bad usage" 2 $?
sh "$WAIT" cmd x 1 soon 2>/dev/null;              expect "non-numeric timeout is bad usage" 2 $?
sh "$WAIT" cmd 2>/dev/null;                       expect "missing arguments are bad usage" 2 $?

# none and q need a live instance: a q process listening on a free port answers 1b to 1b
PORT=$((20000 + RANDOM % 20000))
"$Q" -p "$PORT" </dev/null >/dev/null 2>&1 &
QPID=$!
sleep 2
QBIN="$Q" sh "$WAIT" none "" "$PORT" 10 2>/dev/null; expect "none: a listening q instance is ready" 0 $?
QBIN="$Q" sh "$WAIT" q "1b" "$PORT" 10 2>/dev/null;   expect "q: an expression that answers 1b is ready" 0 $?
QBIN="$Q" sh "$WAIT" q "0b" "$PORT" 3 2>/dev/null;    expect "q: an expression that answers 0b times out" 1 $?
kill $QPID 2>/dev/null; wait $QPID 2>/dev/null
QBIN="$Q" sh "$WAIT" none "" "$PORT" 2 2>/dev/null;   expect "none: a port with nothing listening times out" 1 $?

echo "wait-ready: $FAILS failure(s)"
[ "$FAILS" -eq 0 ]
