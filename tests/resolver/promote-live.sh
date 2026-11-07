#!/bin/bash
# tests/resolver/promote-live.sh — a follower the TP promotes mid-day writes the day the same way the writedown RDB
# would (ADDONS.md, Writers; IMPLEMENTATION.md Phase 12 step 2).
#
# On the bash runner, iw-qs2 (intraday-writedown + query-scaling, two workers) with one-minute flushes:
#   1. after the first flush, both follower RDBs hold exactly what the chained RDB holds (they shed to the watermark,
#      so a worker's rdb tier never overlaps the idb tier);
#   2. the writedown RDB stops; the TP promotes a follower, which flushes from the watermark on disk, numbering its
#      int-partitions on from the writedown RDB's, while the other follower keeps pace with it;
#   3. an end of day leaves the HDB with every row once (the IDB's plus the owner's tail) and the staging
#      directory and watermark gone.
# About four minutes. Usage: bash tests/resolver/promote-live.sh     KEEP=1 leaves the stack running

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_HOME="$(cd "$HERE/../.." && pwd)"
export RESOLVER_TMP="$HERE/.tmp"
Q="${Q:-$HOME/.kx/bin/q}"
. "$HERE/stacks.sh"
. "$HERE/live-lib.sh"
STACK=iw-qs2; OUT="$HERE/out/promote-live"; D="$RESOLVER_TMP/promote-live"
mkdir -p "$OUT"; rm -rf "$D"
cd "$RA_HOME" || exit 2

# private directories and ports, so nothing collides with app/ or another stack on this host
ENVF="$OUT/stack.env.sh"
( stack_env "$STACK"
  printf 'export %s\n' "HDB_DIR=$D/hdb" "TPLOG_DIR=$D/tplogs" "PROCESS_LOG_DIR=$D/proclogs" "IDB_DIR=$D/idb" \
    TICK_PORT=6310 RDB_PORT=6311 HDB_PORT=6312 GW_PORT=6313 FH_PORT=6314 IDB_PORT=6315 RTE_PORT=6316 \
    CHAINED_RDB_PORT=6317 QR_PORT=6318 REST_PORT=6319 PARALLEL_PORT_RANGE_START=6340 FH_TIMER=1000 FLUSH_INTV_MIN=1 ) > "$ENVF"
. "$ENVF"
R0=$PARALLEL_PORT_RANGE_START; R1=$((PARALLEL_PORT_RANGE_START+3))
st() { bash core/scripts/stack.sh "$@" -e "$ENVF" < /dev/null; }
stop() { [ "${KEEP:-0}" = 1 ] || st down > /dev/null 2>&1; }
trap stop EXIT

# qv EXPR: evaluate a q expression with `at[port;expr]` (one call to an instance, or "err: ...") and the helpers below
qv() {
  "$Q" -q 2>&1 <<EOF
at:{[p;e] @[{h:hopen x; r:h y; hclose h; r}[\`\$"::",string p];e;{"err: ",x}]};
wm:{@[get;hsym \`\$"$IDB_DIR/.watermark";\`none]};
parts:{c:key hsym \`\$"$IDB_DIR/today"; \$[11h=type c;count c;0]};
-1 .Q.s1 $1;
exit 0
EOF
}
until_() {   # SECS EXPR: wait up to SECS for the q expression to be 1b
  local i=0; while [ "$i" -lt "$1" ]; do [ "$(qv "$2")" = 1b ] && return 0; sleep 2; i=$((i+2)); done; return 1
}
cnt() { echo "at[$1;\"count energy\"]"; }

echo "── stack.sh up $STACK -m 2, one-minute flushes ──"
st up -c "$(stack_components "$STACK")" -m 2 > "$OUT/up.log" 2>&1; r=$?; check $r "every instance ready (stack.sh up)"
[ "$r" = 0 ] || { tail -5 "$OUT/up.log"; echo "---- the stack did not start: see $OUT/up.log"; exit 1; }

echo "── 1. followers keep pace with the watermark ──"
until_ 150 "0<parts[]"; check $? "the writedown RDB flushed an int-partition"
until_ 30 "1=count distinct ($(cnt $R0);$(cnt $R1);$(cnt $CHAINED_RDB_PORT))"
check $? "RDB_0, RDB_1 and CHAINED_RDB hold the same rows: $(qv "($(cnt $R0);$(cnt $R1);$(cnt $CHAINED_RDB_PORT))")"
[ "$(qv "(at[$R0;\"MAIN_FLAG\"];at[$R1;\"MAIN_FLAG\"])")" = 00b ]; check $? "neither follower owns the end-of-day save"

echo "── 2. the writedown RDB stops; the TP promotes a follower ──"
p0=$(qv "parts[]"); w0=$(qv "wm[]")
qv "@[{h:hopen x; neg[h]\"exit 0\"; neg[h][]; 1b};\`::$RDB_PORT;{x}]" > /dev/null
until_ 20 "1=sum (at[$R0;\"MAIN_FLAG\"];at[$R1;\"MAIN_FLAG\"])"; check $? "the TP promoted one follower"
own=$R0; oth=$R1; [ "$(qv "at[$R1;\"MAIN_FLAG\"]")" = 1b ] && { own=$R1; oth=$R0; }
until_ 90 "not $w0~wm[]"; check $? "the promoted follower flushed: watermark $w0 -> $(qv "wm[]")"
[ "$(qv "parts[]>$p0")" = 1b ]; check $? "its int-partitions number on from the writedown RDB's ($p0 -> $(qv "parts[]"))"
until_ 30 "1=count distinct ($(cnt $oth);$(cnt $own))"; check $? "the other follower keeps pace with it"

echo "── 3. end of day ──"
n0=$(qv "at[$IDB_PORT;\"count select from energy\"]+$(cnt $own)")
qv "@[{h:hopen x; h(\".u.end\";.z.d); 1b};\`::$TICK_PORT;{x}]" > /dev/null
until_ 30 "(0=parts[])&\`none~wm[]"; check $? "the staging directory and the watermark are gone"
n=$(qv "at[$HDB_PORT;\"count select from energy where date=.z.d\"]")
u=$(qv "at[$HDB_PORT;\"count distinct select from energy where date=.z.d\"]")
[ "$n" -ge "$n0" ] 2>/dev/null && [ "$n" = "$u" ]
check $? "the HDB holds every row once: $n rows, $u distinct, at least the $n0 held before end of day"
grep -q "Promoted \[RDB_" "$D"/proclogs/TP_*.log; check $? "the TP logged the promotion"

echo "---- $([ "$fails" -eq 0 ] && echo "ALL PASS" || echo "$fails FAILED")"
[ "$fails" -eq 0 ]
