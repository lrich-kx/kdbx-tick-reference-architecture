#!/bin/bash
# tests/resolver/eod-live.sh — does a query sent during end of day see every row of the day once? (ticket 63)
#
# On the bash runner, for one stack (core, iw, qs2 or iw-qs2; default core):
#   1. start the stack on private ports, let the feed run, then stop the feed so the day's rows are fixed;
#   2. publish BULK weather rows through the TP, so the end-of-day save takes long enough to land queries in it;
#   3. a client asks the GW, every 20 ms, for the day's weather rows on every tier at once (`all, a tier!query
#      dictionary): the rdb's `count weather`, the hdb's rows dated today, the idb's rows when the stack has one;
#   4. end of day is forced on the TP (.u.end), and the client runs on until the HDB holds the day.
# Every answer should be the day's total, before, during and after end of day. The test reports how many answers
# were right, short (rows missing), over (rows twice) or errors, and when the wrong ones came.
# About two minutes. Usage: bash tests/resolver/eod-live.sh [stack]     BULK=n rows (3000000)   KEEP=1 keeps it running

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_HOME="$(cd "$HERE/../.." && pwd)"
export RESOLVER_TMP="$HERE/.tmp"
Q="${Q:-$HOME/.kx-modules/bin/q}"
. "$HERE/stacks.sh"
. "$HERE/live-lib.sh"
STACK="${1:-core}"; BULK="${BULK:-3000000}"
OUT="$HERE/out/eod-live/$STACK"; D="$RESOLVER_TMP/eod-live-$STACK"
mkdir -p "$OUT"; rm -rf "$D"
cd "$RA_HOME" || exit 2

ENVF="$OUT/stack.env.sh"
( stack_env "$STACK"
  printf 'export %s\n' "HDB_DIR=$D/hdb" "TPLOG_DIR=$D/tplogs" "PROCESS_LOG_DIR=$D/proclogs" "IDB_DIR=$D/idb" \
    TICK_PORT=6410 RDB_PORT=6411 HDB_PORT=6412 GW_PORT=6413 FH_PORT=6414 IDB_PORT=6415 RTE_PORT=6416 \
    CHAINED_RDB_PORT=6417 QR_PORT=6418 REST_PORT=6419 PARALLEL_PORT_RANGE_START=6440 FH_TIMER=1000 FLUSH_INTV_MIN=1 ) > "$ENVF"
. "$ENVF"
st() { bash core/scripts/stack.sh "$@" -e "$ENVF" < /dev/null; }
stop() { [ "${KEEP:-0}" = 1 ] || st down --force > /dev/null 2>&1; }
trap stop EXIT
qv() {
  "$Q" -q 2>&1 <<EOF
at:{[p;e] @[{h:hopen x; r:h y; hclose h; r}[\`\$"::",string p];e;{"err: ",x}]};
-1 .Q.s1 $1;
exit 0
EOF
}
until_() { local i=0; while [ "$i" -lt "$1" ]; do [ "$(qv "$2")" = 1b ] && return 0; sleep 2; i=$((i+2)); done; return 1; }

case $STACK in qs2|iw-qs2) m="-m 2" ;; *) m="" ;; esac
echo "── stack.sh up $STACK $m ──"
# shellcheck disable=SC2086
st up -c "$(stack_components "$STACK")" $m > "$OUT/up.log" 2>&1; r=$?; check $r "every instance ready (stack.sh up)"
[ "$r" = 0 ] || { tail -5 "$OUT/up.log"; exit 1; }

# the tiers the GW serves, and each one's query for today's weather rows
tiers=$(qv "at[$GW_PORT;\".kxgw.tiers[]\"]"); echo "GW tiers: $tiers"
QD='tq:('"$tiers"')#`rdb`hdb`idb!("count weather";"@[{count select from weather where date=.z.d};::;0]";"count weather");'

echo "── the feed runs, then stops; $BULK rows are published through the TP ──"
sleep 5
qv "@[{h:hopen x; neg[h]\"exit 0\"; neg[h][]; 1b};\`::$FH_PORT;{x}]" > /dev/null
sleep 2
qv "@[{h:hopen x; c:500000; do[$BULK div c; h(\".u.upd\";\`weather;(c#.z.n;c?\`a\`b\`c;c#.z.z;c?30f;c?50f;c?5f;c?20f))]; 1b};\`::$TICK_PORT;{x}]" > /dev/null
sleep 5
E=$(qv "{$QD r:at[$GW_PORT;(\`.kxgw.query;\`all;tq)]; \$[99h=type r; sum \"j\"\$value r; r]}[]")
echo "the day's weather rows through the GW before end of day: $E"
case $E in ''|*[!0-9]*) echo "---- no total before end of day: $E"; exit 1 ;; esac

echo "── a client queries the GW every 20 ms; end of day is forced ──"
cat > "$OUT/client.q" <<EOF
$QD
h:hopen \`::$GW_PORT;
q:(\`.kxgw.query;\`all;tq);
R:([] t:\`timestamp\$(); total:\`long\$(); ans:());
stopAt:0Np;
.z.ts:{r:@[h;q;{\`err!enlist x}]; n:\$[99h=type r; @[{sum "j"\$value x};r;0N]; 0N];
  \`R insert (.z.p; n; enlist r);
  if[(not null stopAt) and .z.p>stopAt; (hsym \`\$"$OUT/answers") set R; exit 0]};
.end.at:{stopAt::.z.p+x};
\t 20
EOF
"$Q" "$OUT/client.q" -p 6499 -q > "$OUT/client.log" 2>&1 &
CPID=$!
sleep 3
t0=$(qv ".z.p")
qv "@[{h:hopen x; neg[h](\".u.end\";.z.d); neg[h][]; 1b};\`::$TICK_PORT;{x}]" > /dev/null
until_ 120 "@[{0<at[$HDB_PORT;\"count select from weather where date=.z.d\"]};::;0b]"; check $? "the HDB holds the day after end of day"
sleep 5
qv "@[{h:hopen x; h\".end.at 0D00:00:01\"; 1b};\`::6499;{x}]" > /dev/null
wait $CPID
t1=$(qv ".z.p")

echo "── answers ──"
"$Q" -q > "$OUT/summary.txt" 2>&1 <<EOF
R:get hsym \`\$"$OUT/answers"; E:$E; t0:$t0;
R:update ms:\`long\$(t-t0)%1000000 from R;
s:select n:count i by verdict:?[null total;\`error;?[total<E;\`short;?[total>E;\`over;\`right]]] from R;
-1 "expected $E rows in every answer; answers by verdict:"; show s;
w:select from R where not total=E;
if[count w; -1 "wrong answers, ms after .u.end was sent: first ",string[min w\`ms],", last ",string[max w\`ms],"; a sample:"; show 5#select ms,total,ans from w];
g:1_deltas R\`ms; -1 "longest wait between answers: ",string[max g]," ms, ending ",string[R[\`ms] 1+g?max g]," ms after .u.end (the GW waiting on a busy tier)";
-1 "answers before .u.end: ",string count select from R where ms<0;
-1 "answers after .u.end: ",string count select from R where ms>=0;
exit 0
EOF
cat "$OUT/summary.txt"
bad=$(grep -cE "^(short|over|error) " "$OUT/summary.txt")
[ "$bad" -eq 0 ]; check $? "every answer had every row of the day once"
echo "---- $([ "$fails" -eq 0 ] && echo "ALL PASS" || echo "$fails FAILED")"
[ "$fails" -eq 0 ]
