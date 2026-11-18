#!/bin/bash
# tests/resolver/bash-runner-live.sh -- the bash runner's stop and summary (ADDONS.md, Reference). down: an instance gets
# SIGTERM and is reported Stopped; one that is still running after RA_STOP_TIMEOUT is killed and reported Killed; --force
# kills at once. Runs the core stack (no add-ons) on private ports and directories, and needs q with a licence.
# summary: a table of every instance, up or DEAD, with the count and the number dead as its exit status.
# Usage: tests/resolver/bash-runner-live.sh
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_HOME="$(cd "$HERE/../.." && pwd)"
export RESOLVER_TMP="$HERE/.tmp"
. "$HERE/stacks.sh"
cd "$RA_HOME" || exit 2
D="$RESOLVER_TMP/bash-runner-live"; rm -rf "$D"; mkdir -p "$D"
ENVF="$D/stack.env.sh"
( stack_env core
  printf 'export %s\n' "HDB_DIR=$D/hdb" "TPLOG_DIR=$D/tplogs" "PROCESS_LOG_DIR=$D/proclogs" "IDB_DIR=$D/idb" \
    TICK_PORT=6310 RDB_PORT=6311 HDB_PORT=6312 GW_PORT=6313 FH_PORT=6314 IDB_PORT=6315 RTE_PORT=6316 ) > "$ENVF"
FAILS=0
ok()  { echo "PASS $1"; }
bad() { echo "FAIL $1"; FAILS=$((FAILS+1)); }
st() { bash core/scripts/stack.sh "$@" -e "$ENVF" < /dev/null; }
trap 'st down --force >/dev/null 2>&1; rm -rf "$D"' EXIT

up() { st up > "$D/up.log" 2>&1 || { echo "stack did not come up:"; tail -5 "$D/up.log"; exit 1; }; }
dead() { st status 2>/dev/null | grep -qc '\[OK\]' && return 1; return 0; }

# ---- summary: a table of the running stack, then of the stopped one ----------------------------------------------
up
st summary > "$D/sum1.log" 2>&1; rc=$?
[ "$rc" -eq 0 ] && ok "summary exits 0 when every instance is up" || bad "summary exits 0 when every instance is up (exit $rc)"
head -1 "$D/sum1.log" | grep -q "^NAME *PORT *PID *STATE *UP *AFTER" && ok "summary has a header" || bad "summary has a header"
grep -Eq "^TP +6310 +[0-9]+ +up +[0-9:-]+" "$D/sum1.log" && ok "summary shows the TP's port, pid, state and uptime" || { bad "summary shows the TP's row"; cat "$D/sum1.log"; }
grep -Eq "^RDB .* TP( |$)" "$D/sum1.log" && ok "summary shows what the RDB starts after" || bad "summary shows what the RDB starts after"
n=$(st print 2>/dev/null | awk 'NR>1 && /^[A-Z]/ {c++} END {print c+0}')
grep -qx "$n instances: $n up, 0 dead" "$D/sum1.log" && ok "summary counts the instances" || { bad "summary counts the instances"; tail -2 "$D/sum1.log"; }

# ---- a normal stop: every instance is stopped by SIGTERM -------------------------------------------------------
st down > "$D/down1.log" 2>&1
grep -q "Stopped" "$D/down1.log" && ! grep -q "Killed" "$D/down1.log" && ok "down stops instances with SIGTERM, none killed" || { bad "down stops instances with SIGTERM"; cat "$D/down1.log"; }
dead && ok "every instance is gone after down" || bad "every instance is gone after down"
st summary > "$D/sum2.log" 2>&1; rc=$?
[ "$rc" -eq "$n" ] && grep -qx "$n instances: 0 up, $n dead" "$D/sum2.log" && grep -q "DEAD" "$D/sum2.log" && ok "summary of a stopped stack shows DEAD and exits with the number dead" || { bad "summary of a stopped stack (exit $rc, want $n)"; cat "$D/sum2.log"; }

# ---- an instance that does not exit on SIGTERM is killed after RA_STOP_TIMEOUT ------------------------------------------
up
pid=$(ps -axo pid=,comm=,args= | awk '$2 ~ /(^|\/)q$/ && /-procName RDB /{print $1; exit}')
# a shutdown handler that hangs: SIGTERM runs .z.exit, which does not return in time
q -q <<'Q' >/dev/null 2>&1
h:hopen 6311; h".z.exit:{system\"sleep 30\"}"; exit 0
Q
t0=$(date +%s); RA_STOP_TIMEOUT=2 st down > "$D/down2.log" 2>&1; t1=$(date +%s)
grep -q "Killed *RDB" "$D/down2.log" && ok "an instance that does not exit on SIGTERM is killed" || { bad "an instance that does not exit on SIGTERM is killed"; cat "$D/down2.log"; }
grep -q "Stopped *TP" "$D/down2.log" && ok "the others are still stopped gracefully" || bad "the others are still stopped gracefully"
[ $((t1-t0)) -ge 2 ] && [ $((t1-t0)) -le 15 ] && ok "the kill came after the timeout, not at once" || bad "the kill came after the timeout (took $((t1-t0))s)"
kill -0 "$pid" 2>/dev/null && bad "the hung instance is gone" || ok "the hung instance is gone"

# ---- --force kills at once -------------------------------------------------------------------------------------
up
st down --force > "$D/down3.log" 2>&1
! grep -q "Stopped" "$D/down3.log" && grep -q "Killed" "$D/down3.log" && ok "--force kills every instance" || { bad "--force kills every instance"; cat "$D/down3.log"; }
dead && ok "every instance is gone after down --force" || bad "every instance is gone after down --force"

# ---- refusals: nothing installed, a bad -m, a different stack over a live one, a foreign port holder -----------------
E2="$D/none.env.sh"; { cat "$ENVF"; echo "export PROCESS_LOG_DIR=$D/none"; } > "$E2"
bash core/scripts/stack.sh down -e "$E2" < /dev/null > "$D/none.log" 2>&1; rc=$?
[ "$rc" -eq 0 ] && [ ! -e "$D/none" ] && grep -q "No stack installed" "$D/none.log" && ok "down with nothing installed says so and creates nothing" || { bad "down with nothing installed creates nothing (exit $rc)"; cat "$D/none.log"; }
bash core/scripts/stack.sh status -e "$E2" < /dev/null > "$D/none.log" 2>&1; rc=$?
[ "$rc" -eq 1 ] && [ ! -e "$D/none" ] && ok "status with nothing installed exits 1 and creates nothing" || bad "status with nothing installed (exit $rc)"
for m in 0 01 abc; do
  st up -m "$m" > "$D/m.log" 2>&1; rc=$?
  [ "$rc" -eq 2 ] && grep -q "positive whole number" "$D/m.log" && dead && ok "up -m $m is refused, nothing started" || { bad "up -m $m is refused (exit $rc)"; cat "$D/m.log"; }
done
bash core/scripts/startup.sh -n -e "$ENVF" < /dev/null > "$D/n.log" 2>&1; rc=$?
[ "$rc" -eq 0 ] && grep -q "^TP" "$D/n.log" && dead && ok "startup.sh -n prints the stack and starts nothing" || { bad "startup.sh -n (exit $rc)"; cat "$D/n.log"; }
bash core/scripts/startup.sh -e "$ENVF" extra < /dev/null > "$D/x.log" 2>&1; rc=$?
[ "$rc" -eq 1 ] && grep -q "Unexpected argument" "$D/x.log" && dead && ok "startup.sh refuses an extra argument" || bad "startup.sh refuses an extra argument (exit $rc)"
up
st up > "$D/same.log" 2>&1; rc=$?
[ "$rc" -eq 0 ] && grep -q "Already running TP" "$D/same.log" && ok "up over the same running stack starts only what is down" || { bad "up over the same running stack (exit $rc)"; tail -3 "$D/same.log"; }
st up -c intraday-writedown > "$D/diff.log" 2>&1; rc=$?
[ "$rc" -eq 1 ] && grep -q "\[UP\] *TP" "$D/diff.log" && grep -q "resolve to a different stack" "$D/diff.log" && ok "up of a different stack over a running one is refused ([UP])" || { bad "up of a different stack over a running one (exit $rc)"; cat "$D/diff.log"; }
grep -q "^RDB.*rdb-writedown" "$D/proclogs/.stack/stack.tsv" && bad "the refused up left the installed record alone" || ok "the refused up left the installed record alone"
st down --force > /dev/null 2>&1
q -p 6313 < /dev/null > /dev/null 2>&1 & fq=$!; sleep 1
st up > "$D/busy.log" 2>&1; rc=$?
[ "$rc" -eq 1 ] && grep -q "\[BUSY\] GW (port 6313" "$D/busy.log" && dead && ok "up with a port held by another process is refused ([BUSY]), nothing started" || { bad "up with a foreign port holder (exit $rc)"; cat "$D/busy.log"; }
kill "$fq" 2>/dev/null; wait "$fq" 2>/dev/null

echo "bash-runner-live: $FAILS failure(s)"
[ "$FAILS" -eq 0 ]
