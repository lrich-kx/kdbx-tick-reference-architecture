#!/bin/bash
# tests/resolver/scale-live.sh — scale a running stack and prove it keeps serving (ADDONS.md, Scaling a running stack).
#
#   bash runner: stack.sh up, then stack.sh scale RA_SCALE=n
#   compose:     re-resolve with RA_SCALE=n, re-render, docker compose up -d --remove-orphans
#   helm:        re-resolve with RA_SCALE=n, re-render, helm upgrade (on a throwaway k3d cluster)
#
# The stack starts at RA_SCALE=2, scales to 3 and back to 1. A client queries the GW (rdb and hdb tiers) every
# 200 ms throughout and must see no failure. After each step: the running instances are the resolved stack, the
# QR has one alive worker per QP, and the leader RDB has every HDB registered (core's and each worker's). At 3, an
# end of day reaches HDB_2, the HDB that joined the running stack.
#
# Usage: bash tests/resolver/scale-live.sh bash|compose|helm [stack]     stack defaults to iw-qs2
#   KEEP=1 leaves the stack (and, for helm, the cluster) running.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_HOME="$(cd "$HERE/../.." && pwd)"
export RESOLVER_TMP="$HERE/.tmp"
Q="${Q:-$HOME/.kx/bin/q}"
. "$HERE/stacks.sh"
. "$HERE/live-lib.sh"
TARGET="${1:?usage: scale-live.sh bash|compose|helm [stack]}"; STACK="${2:-iw-qs2}"
OUT="$HERE/out/scale-live/$TARGET-$STACK"; mkdir -p "$OUT"
W="$OUT.work"; mkdir -p "$W"   # the client and the kubeconfig: a re-resolve replaces OUT
cd "$RA_HOME" || exit 2

# ---- per target: start at a scale, scale to n, run q in an instance, stop ------------------------------------
case $TARGET in
  bash)
    # private directories and ports, so nothing collides with app/ or another stack on this host
    ENVF="$OUT/stack.env.sh"
    ( stack_env "$STACK"; d="$RESOLVER_TMP/scale-live"
      printf 'export %s\n' "HDB_DIR=$d/hdb" "TPLOG_DIR=$d/tplogs" "PROCESS_LOG_DIR=$d/proclogs" "IDB_DIR=$d/idb" \
        TICK_PORT=6210 RDB_PORT=6211 HDB_PORT=6212 GW_PORT=6213 FH_PORT=6214 IDB_PORT=6215 RTE_PORT=6216 \
        CHAINED_RDB_PORT=6217 QR_PORT=6218 REST_PORT=6219 PARALLEL_PORT_RANGE_START=6240 FH_TIMER=1000 ) > "$ENVF"
    rm -rf "$RESOLVER_TMP/scale-live"
    . "$ENVF"; GWP=$GW_PORT
    st() { bash core/scripts/stack.sh "$@" -e "$ENVF" < /dev/null; }
    start() { st up -c "$(stack_components "$STACK")" -m "$1" > "$W/up.log" 2>&1; }
    scale() { st scale "RA_SCALE=$1" > "$W/scale-$1.log" 2>&1; }
    running() { st status 2>/dev/null | sed -n 's/^ *\[OK\] *//p' | sort | tr '\n' ' ' | sed 's/ $//'; }
    want() { cut -f1 "$RESOLVER_TMP/scale-live/proclogs/.stack/stack.tsv" | sort | tr '\n' ' ' | sed 's/ $//'; }
    qin() { "$Q" -q 2>&1; }   # SVC PORT: every instance is on this host
    portof() { case $1 in rdb) echo "$RDB_PORT" ;; qr) echo "$QR_PORT" ;; tp) echo "$TICK_PORT" ;; hdb) echo "$HDB_PORT" ;; hdb-2) echo $((PARALLEL_PORT_RANGE_START+7)) ;; esac; }
    stop() { st down > /dev/null 2>&1; } ;;
  compose|helm)
    PROJECT="ra-scale"
    resolve() {   # N: the stack at RA_SCALE=N, rendered for the target
      LIVE_SCALE=$1 live_resolve "$STACK" "$OUT" "" || return 1
      "$Q" core/scripts/render.q -in "$OUT" -target "$TARGET" -out "$OUT" -image "$IMAGE" -unitPrefix "$PROJECT" < /dev/null > /dev/null
    }
    want() { live_services "$OUT"; }
    portof() { case $1 in rdb) echo 5011 ;; qr) echo 5018 ;; tp) echo 5010 ;; hdb) echo 5012 ;; hdb-2) echo 5047 ;; esac; }
    GWP=5013
    if [ "$TARGET" = compose ]; then
      IMAGE="${IMAGE:-kdbx-ra:dev}"
      docker build -q --target runtime -t "$IMAGE" -f core/scripts/render/docker/Dockerfile . > /dev/null || { echo "build failed"; exit 1; }
      dc() { RA_REPO="$RA_HOME" docker compose -p "$PROJECT" -f "$OUT/compose.yaml" "$@"; }
      apply() { dc up -d --remove-orphans --wait --wait-timeout 180 > /dev/null 2>> "$W/apply.err"; }
      start() { dc down -v --remove-orphans > /dev/null 2>&1; resolve "$1" && apply; }
      scale() { resolve "$1" && apply; }
      running() { dc ps --status running --format '{{.Service}}' | sort | tr '\n' ' ' | sed 's/ $//'; }
      qin() { dc exec -T "$1" q -q 2>&1; }
      stop() { dc down -v --remove-orphans > /dev/null 2>&1; }
    else
      IMAGE="${IMAGE:-kdbx-ra:app}"; CLUSTER="${CLUSTER:-ra-scale}"; REL="$PROJECT"
      export KUBECONFIG="$W/kubeconfig"
      docker build -q --target app -t "$IMAGE" -f core/scripts/render/docker/Dockerfile . > /dev/null || { echo "build failed"; exit 1; }
      k3d cluster list "$CLUSTER" > /dev/null 2>&1 || k3d cluster create "$CLUSTER" --no-lb --k3s-arg "--disable=traefik@server:0" \
        --kubeconfig-update-default=false --kubeconfig-switch-context=false --wait > /dev/null 2>&1 || { echo "cluster create failed"; exit 1; }
      k3d kubeconfig write "$CLUSTER" --output "$KUBECONFIG" > /dev/null
      k3d image import "$IMAGE" -c "$CLUSTER" > /dev/null 2>&1
      kubectl create secret generic kx-license --from-file=kc.lic="${KX_LICENSE_FILE:-$HOME/.kx/kc.lic}" --dry-run=client -o yaml | kubectl apply -f - > /dev/null
      apply() { helm upgrade --install "$REL" core/scripts/render/helm -f "$OUT/values.json" --wait --timeout 5m > /dev/null 2>> "$W/apply.err"; }
      start() { resolve "$1" && apply && { kubectl port-forward svc/gw "$GWP:$GWP" > /dev/null 2>&1 & PF=$!; sleep 3; }; }
      scale() { resolve "$1" && apply; }
      # a Deployment scaled away is deleted; one still terminating is not counted
      running() { kubectl get deploy -l "app.kubernetes.io/instance=$REL" -o jsonpath='{range .items[?(@.status.readyReplicas==1)]}{.metadata.name}{"\n"}{end}' | sort | tr '\n' ' ' | sed 's/ $//'; }
      qin() { kubectl exec -i "deploy/$1" -c main -- q -q 2>&1; }
      stop() { kill $PF 2>/dev/null; helm uninstall "$REL" --wait > /dev/null 2>&1; [ "${KEEP:-0}" = 1 ] || { k3d cluster delete "$CLUSTER" > /dev/null 2>&1; rm -f "$KUBECONFIG"; }; }
    fi ;;
  *) echo "usage: scale-live.sh bash|compose|helm [stack]" >&2; exit 2 ;;
esac

# ---- the checks after each step ------------------------------------------------------------------------------
# what the leader RDB and the QR know, asked from inside their own instance
# (one line, never an error: an error would leave q reading stdin)
ask() { printf '@[{h:hopen (`::%s;2000); r:h"%s"; -1 $[0>type r; string r; " " sv string asc r]}; ::; {-1 "error: ",x}]; exit 0\n' \
  "$(portof "$1")" "$2" | qin "$1" | tail -1; }
expect_n() {   # N: QP_0..QP_{N-1} alive at the QR, HDB plus HDB_0..HDB_{N-1} registered with the leader
  local n=$1 i qps="" hdbs="HDB" got w
  for ((i=0; i<n; i++)); do qps="${qps:+$qps }QP_$i"; hdbs="$hdbs HDB_$i"; done
  # the running set first: Helm deletes a scaled-away pod asynchronously, so wait for it to settle
  i=0; until [ "$(running)" = "$(want)" ] || [ $i -ge 60 ]; do sleep 2; i=$((i+1)); done
  got=$(running); [ "$got" = "$(want)" ]; check $? "RA_SCALE=$n: running = the resolved stack ($got)"
  i=0; until [ "$(ask qr 'exec procName from WORKERS where alive')" = "$qps" ] || [ $i -ge 30 ]; do sleep 1; i=$((i+1)); done
  w=$(ask qr 'exec procName from WORKERS where alive'); [ "$w" = "$qps" ]; check $? "RA_SCALE=$n: the QR's alive workers are $w"
  i=0; until [ "$(ask rdb 'exec procName from .rdb.hdbs')" = "$hdbs" ] || [ $i -ge 30 ]; do sleep 1; i=$((i+1)); done
  w=$(ask rdb 'exec procName from .rdb.hdbs'); [ "$w" = "$hdbs" ]; check $? "RA_SCALE=$n: the leader RDB's registered HDBs are $w"
}

# EOD after scaling up: HDB_2, which joined the running stack, reloads the day as the core HDB does
eod_reaches_new_hdb() {
  local c2 c0
  printf '@[{(hopen `::%s)".u.endofday[]"}; ::; ::]; exit 0\n' "$(portof tp)" | qin tp > /dev/null; sleep 5
  c0=$(ask hdb 'count energy'); c2=$(ask hdb-2 'count energy')
  [ "${c0:-0}" -gt 0 ] 2>/dev/null && [ "$c0" = "$c2" ]; check $? "after EOD, HDB_2 (added at runtime) holds the day as HDB does: $c2 = $c0 rows"
}

# a client on the host querying the GW every 200 ms until $W/stop exists; one line per failure, then a summary
cat > "$W/client.q" <<'CLIENT'
o:.Q.opt .z.x; p:first o`gwPort; stopf:hsym `$first o`stop;
h:0Ni; ok:0; bad:0; t:`rdb;
q1:{[t] if[null h; h::@[hopen; (`$"::",p; 1000); 0Ni]]; if[null h; '"no GW"];
  r:h (`.kxgw.query; t; "count energy"); if[not -7h=type r; '-3!r]; r};
while[()~key stopf;
  r:@[{(1b;q1 x)}; t; {(0b;x)}];
  $[first r; ok+:1; [bad+:1; -1 (string .z.T)," FAIL ",(string t),": ",last r; @[hclose;h;::]; h:0Ni]];
  t:$[t=`rdb;`hdb;`rdb]; system"sleep 0.2"];
-1 "queries ok=",(string ok)," failed=",string bad; exit 0
CLIENT

echo "── $TARGET: $STACK at RA_SCALE=2 ──"
start 2; check $? "the stack is up at RA_SCALE=2"
expect_n 2
rm -f "$W/stop"; "$Q" "$W/client.q" -gwPort "$GWP" -stop "$W/stop" -q < /dev/null > "$W/client.log" 2>&1 &
CLIENT_PID=$!
sleep 3
if [ "$TARGET" = bash ]; then
  st scale RA_SCALE=3 --dry-run > "$W/dry.log" 2>&1
  grep -q 'start  *RDB_2 HDB_2 QP_2$' "$W/dry.log" && grep -q 'stop  *-$' "$W/dry.log" && [ "$(running)" = "$(want)" ]
  check $? "scale RA_SCALE=3 --dry-run lists RDB_2 HDB_2 QP_2 to start, and starts nothing"
fi
echo "── scale to 3 ──"
scale 3; check $? "scaled to 3"
expect_n 3
eod_reaches_new_hdb
echo "── scale to 1 ──"
scale 1; check $? "scaled to 1"
expect_n 1
sleep 3
touch "$W/stop"; wait $CLIENT_PID
r=$(tail -1 "$W/client.log")
echo "$r" | grep -qE '^queries ok=[1-9][0-9]* failed=0$'; check $? "the GW answered every query throughout: $r"
grep ' FAIL ' "$W/client.log" | head -3 | sed 's/^/        /'

[ "${KEEP:-0}" = 1 ] && echo "kept ($TARGET)" || stop
echo "---- scale-live $TARGET $STACK: $([ $fails = 0 ] && echo PASS || echo "$fails failed")"
[ $fails = 0 ]
