# tests/resolver/live-lib.sh — shared by compose-live.sh and helm-live.sh: resolve a stack for containers,
# and the checks a running stack must pass whatever deployed it. Source after setting HERE, RA_HOME, Q.

fails=0
check() { if [ "$1" = 0 ]; then echo "  ok    $2"; else echo "  FAIL  $2"; fails=$((fails+1)); fi; }

# live_resolve STACK OUT EXTRAS — service host mode, container settings
live_resolve() {
  local stack="$1" out="$2" extras="$3"
  (
    stack_env "$stack"
    # Container settings: state in the data volume, logs to stdout for `logs`, a quick feed
    export HDB_DIR=/data/hdb TPLOG_DIR=/data/tplogs PROCESS_LOG_DIR=/data/proclogs IDB_DIR=/data/idb
    export LOG_STDOUT=1 FH_TIMER="${FH_TIMER:-5000}"
    # shellcheck disable=SC2086
    stack_resolve "$out" "$stack" service $extras >/dev/null
  )
}

# live_services OUT — the long-running, rendered services of the resolved stack, sorted
live_services() {
  python3 -c "import json;print(' '.join(sorted(r['svc'] for r in json.load(open('$1/stack.json'))['instances'] if r.get('lifecycle','service')=='service' and r.get('kind','q')!='external')))"
}

# live_port OUT WHICH — the GW's port (gw), or REST's: whatever provides `rest-adapter (query-scaling), else the GW
live_port() {
  python3 -c "import json;r=json.load(open('$1/stack.json'))['instances'];a=[x for x in r if 'rest-adapter' in (x.get('provides') or [])];g=next(x for x in r if x['name']=='GW');print(((a[0] if a else g) if '$2'=='rest' else g)['port'])"
}

# live_probe OUT GW_LOCAL_PORT REST_LOCAL_PORT — the GW answers qIPC, data flows end to end, REST answers
live_probe() {
  local out="$1" gwp="$2" restp="$3"
  cat > "$out/probe.q" <<PROBE
h:@[hopen;\`::$gwp;{-1 "no GW: ",x; exit 1}];
-1 "tiers ",-3!h".kxgw.tiers[]";
n:0; i:0; while[(n=0)&i<20; n:@[h;".kxgw.query[\`rdb;\"count energy\"]";0]; if[n=0;system"sleep 2"]; i+:1];
-1 "rows ",string n;
exit 0
PROBE
  local probe rows code
  probe=$("$Q" "$out/probe.q" -q < /dev/null 2>&1)
  echo "$probe" | grep -q '^tiers `'; check $? "the GW answers qIPC from the host: $(echo "$probe" | grep '^tiers')"
  rows=$(echo "$probe" | sed -n 's/^rows //p')
  [ "${rows:-0}" -gt 0 ] 2>/dev/null; check $? "feed -> TP -> RDB tier -> GW: ${rows:-0} energy rows"
  code=$(curl -s -o /dev/null -w '%{http_code}' "localhost:$restp/energy/meta"); [ "$code" = 200 ]; check $? "REST /energy/meta via :$restp -> $code"
}

# live_no_errors LOGFILE — no error lines in any process log
live_no_errors() { grep -qiE "error|fatal|'[a-z]+$" "$1"; [ $? -ne 0 ]; check $? "no error lines in any process log"; }
