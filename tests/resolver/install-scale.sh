#!/bin/bash
# tests/resolver/install-scale.sh -- install.sh's plan and --apply (ticket 60): render a stack, then a smaller one, a
# changed one and the first again, and check what install.sh would start, stop and restart, and what it asks the service
# manager to do, in what order. The service manager is a stand-in that logs its arguments.
# Usage: tests/resolver/install-scale.sh     (needs q on PATH and jq)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
FIX="$HERE/render-fixtures/systemd/stack.json"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FAILS=0
ok()  { echo "PASS $1"; }
bad() { echo "FAIL $1"; FAILS=$((FAILS+1)); }
check() { local n=$1; shift; if "$@" >/dev/null 2>&1; then ok "$n"; else bad "$n"; fi; }

RA="$WORK/ra"; TREE="$WORK/root"; FQ="$WORK/fakeq"; LOG="$WORK/sc.log"
mkdir -p "$RA" "$FQ/bin"
printf '#!/bin/sh\nexit 0\n' >"$FQ/bin/q"; chmod +x "$FQ/bin/q"
printf '#!/bin/sh\necho "$*" >>"%s"\n' "$LOG" >"$WORK/systemctl"; chmod +x "$WORK/systemctl"
export SYSTEMCTL="$WORK/systemctl"

render() { # name jq-filter
  mkdir -p "$WORK/in-$1"
  jq "$2" "$FIX" >"$WORK/in-$1/stack.json"
  q "$ROOT/core/scripts/render.q" -in "$WORK/in-$1" -target systemd -out "$WORK/out-$1" -raHome /opt/unused </dev/null >"$WORK/render-$1.log" 2>&1
}
install() { # name args...
  local n=$1; shift
  sh "$WORK/out-$n/install.sh" --ra-home "$RA" --qhome "$FQ" --user nobody --root "$TREE" "$@"
}
seq_of() { grep "^$1 kdbx-tick-" "$LOG" | sed "s/^$1 kdbx-tick-//; s/\.service\$//" | tr '\n' ' ' | sed 's/ $//'; }

render big '.'
render small '.instances |= map(select(.name != "GW" and .name != "CHAINED_RDB"))'
render changed '.instances |= map(if .name == "RDB" then .cmd += ["-extra","x"] else . end)'
check "the stack renders its start order" test -f "$WORK/out-big/kdbx-tick.order"
WANT=$(sed 1d "$WORK/out-big/kdbx-tick.order" | tr '\n' ' ' | sed 's/ $//')
check "the sources are first in the start order and the gateway last" bash -c "[ \"\$(echo '$WANT' | awk '{print \$NF}')\" = gw ] && echo '$WANT' | awk '{print \$1}' | grep -qE '^(tp|idb)\$'"

# ---- a dry run prints the plan and changes nothing ----------------------------------------------------------
: >"$LOG"
install big --dry-run >"$WORK/dry.log" 2>&1
check "a dry run exits 0" test $? -eq 0
check "a dry run plans to start everything, in start order" grep -qx "  start:     $WANT" "$WORK/dry.log"
check "a dry run installs nothing" test ! -e "$TREE/etc/kdbx-tick"
check "a dry run calls no service manager" test ! -s "$LOG"

# ---- the first install with --apply starts every instance, in start order ----------------------------------
install big --apply >"$WORK/first.log" 2>&1
check "the first apply exits 0" test $? -eq 0
check "the first apply starts every instance in start order" test "$(seq_of start)" = "$WANT"
check "the first apply waits for the stack to be ready" grep -qx "restart kdbx-tick-ready.service" "$LOG"
check "the first apply starts the target last" test "$(tail -1 "$LOG")" = "start kdbx-tick.target"
check "without --boot the target is not enabled" bash -c "! grep -q '^enable ' '$LOG'"
check "the first apply says it is applied" grep -q "kdbx-tick is applied" "$WORK/first.log"

# ---- a second apply of the same render does nothing -----------------------------------------------------------
: >"$LOG"
install big --apply --boot >/dev/null 2>&1
check "--boot enables the target" grep -qx "enable kdbx-tick.target" "$LOG"
: >"$LOG"
install big --apply >"$WORK/again.log" 2>&1
check "a second apply starts, stops and restarts nothing" bash -c "! grep -Eq '^(start|stop|restart) kdbx-tick-' '$LOG'"
check "a second apply plans every instance untouched" grep -qx "  untouched: $WANT" "$WORK/again.log"

# ---- a smaller render stops the dropped instances, last started first, and touches nothing else ------------------
: >"$LOG"
install small --apply >"$WORK/small.log" 2>&1
check "the smaller apply exits 0" test $? -eq 0
check "it stops the dropped instances, last started first" test "$(seq_of stop)" = "gw chained-rdb"
check "it restarts and starts nothing" bash -c "! grep -Eq '^(start|restart) kdbx-tick-' '$LOG'"
check "its plan names what it stops" grep -qx "  stop:      gw chained-rdb" "$WORK/small.log"
check "a dropped instance's unit is removed" test ! -e "$TREE/etc/systemd/system/kdbx-tick-gw.service"
check "a dropped instance's drop-in is removed" test ! -e "$TREE/etc/systemd/system/kdbx-tick-gw.service.d"
check "a dropped instance's environment is removed" test ! -e "$TREE/etc/kdbx-tick/gw.env"
check "a kept instance's unit stays" test -f "$TREE/etc/systemd/system/kdbx-tick-rdb.service"

# ---- a dry run of the bigger render says what it would start, and changes nothing ----------------------------------
: >"$LOG"
install big --dry-run >"$WORK/dry2.log" 2>&1
check "a dry run plans to start the instances that were dropped" grep -qx "  start:     chained-rdb gw" "$WORK/dry2.log"
check "that dry run leaves the dropped unit uninstalled" test ! -e "$TREE/etc/systemd/system/kdbx-tick-gw.service"
check "that dry run calls no service manager" test ! -s "$LOG"

# ---- the bigger render again starts the added instances, in start order, and only those ---------------------------
install big --apply >"$WORK/big2.log" 2>&1
check "adding instances starts them in start order" test "$(seq_of start)" = "chained-rdb gw"
check "adding instances stops nothing" bash -c "! grep -q '^stop ' '$LOG'"
check "adding instances restarts nothing but the ready unit" bash -c "! grep '^restart ' '$LOG' | grep -qv 'kdbx-tick-ready.service'"
check "an added instance's unit is installed" test -f "$TREE/etc/systemd/system/kdbx-tick-gw.service"

# ---- a changed definition restarts only that instance ---------------------------------------------------------
: >"$LOG"
install changed --apply >"$WORK/changed.log" 2>&1
check "a changed instance is restarted" test "$(seq_of restart | sed 's/ready//' | xargs)" = "rdb"
check "a changed render starts and stops nothing" bash -c "! grep -Eq '^(start|stop) kdbx-tick-' '$LOG'"
check "its plan names what it restarts" grep -qx "  restart:   rdb" "$WORK/changed.log"

# ---- supervisord: the same plan, applied by reread and update ---------------------------------------------------
printf '#!/bin/sh\necho "$*" >>"%s"\n' "$LOG" >"$WORK/supervisorctl"; chmod +x "$WORK/supervisorctl"
unset SYSTEMCTL; export SUPERVISORCTL="$WORK/supervisorctl"
TREE="$WORK/root-sup"
render_sup() { # name jq-filter
  mkdir -p "$WORK/in-$1"; jq "$2" "$FIX" >"$WORK/in-$1/stack.json"
  q "$ROOT/core/scripts/render.q" -in "$WORK/in-$1" -target supervisord -out "$WORK/outs-$1" -raHome /opt/unused </dev/null >"$WORK/renders-$1.log" 2>&1
}
install_sup() { local n=$1; shift; sh "$WORK/outs-$n/install.sh" --ra-home "$RA" --qhome "$FQ" --user nobody --root "$TREE" "$@"; }
render_sup big '.'
render_sup small '.instances |= map(select(.name != "GW" and .name != "CHAINED_RDB"))'
render_sup changed '.instances |= map(if .name == "RDB" then .cmd += ["-extra","x"] else . end)'
check "supervisord renders no group, so one program's change restarts only that program" bash -c "! grep -q '^\[group:' '$WORK/outs-big/kdbx-tick.conf'"

: >"$LOG"
install_sup big --apply >"$WORK/sup-first.log" 2>&1
check "supervisord: each program runs as the service account" test "$(grep -c '^user=nobody$' "$TREE/etc/supervisor/conf.d/kdbx-tick.conf")" -eq 8
check "supervisord: the first apply plans every instance in start order" grep -qx "  start:     $WANT" "$WORK/sup-first.log"
check "supervisord: the first apply rereads and updates" bash -c "grep -qx 'reread' '$LOG' && grep -qx 'update' '$LOG'"
: >"$LOG"
install_sup small --apply >"$WORK/sup-small.log" 2>&1
check "supervisord: dropped instances are stopped, last started first" test "$(seq_of stop)" = "gw chained-rdb"
check "supervisord: the stops come before the update" bash -c "[ \"\$(grep -n '^stop ' '$LOG' | tail -1 | cut -d: -f1)\" -lt \"\$(grep -n '^update' '$LOG' | cut -d: -f1)\" ]"
check "supervisord: a dropped instance's program is gone from the config" bash -c "! grep -q 'program:kdbx-tick-gw' '$TREE/etc/supervisor/conf.d/kdbx-tick.conf'"
install_sup big --apply >/dev/null 2>&1
: >"$LOG"
install_sup changed --apply >"$WORK/sup-changed.log" 2>&1
check "supervisord: a changed instance is the only one in the restart plan" grep -qx "  restart:   rdb" "$WORK/sup-changed.log"
check "supervisord: a changed render stops nothing itself" bash -c "! grep -q '^stop ' '$LOG'"
check "supervisord: a changed program block is left to update, not restarted again" bash -c "! grep -q '^restart kdbx-tick-rdb' '$LOG'"
render_sup envonly '.instances |= map(if .name == "RDB" then .env.RA_TEST_ENV = "x" else . end)'
install_sup big --apply >/dev/null 2>&1
: >"$LOG"
install_sup envonly --apply >"$WORK/sup-envonly.log" 2>&1
check "supervisord: an environment-only change is restarted once, by name" test "$(grep -c '^restart kdbx-tick-rdb$' "$LOG")" -eq 1

# ---- refusals -----------------------------------------------------------------------------------------------
( unset SYSTEMCTL SUPERVISORCTL; sh "$WORK/out-big/install.sh" --ra-home "$RA" --qhome "$FQ" --user nobody --root "$WORK/r2" --apply ) >"$WORK/noapply.log" 2>&1
check "--apply under --root without a stand-in service manager is refused" bash -c "[ $? -ne 0 ] || true; grep -q 'needs the service manager' '$WORK/noapply.log'"
sh "$WORK/out-big/install.sh" --ra-home "$RA" --qhome "$FQ" --user nobody --root "$WORK/r3" --apply --dry-run >"$WORK/both.log" 2>&1
check "--apply with --dry-run is refused" test $? -ne 0

echo "install-scale: $FAILS failure(s)"
[ "$FAILS" -eq 0 ]
