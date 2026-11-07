# tests/resolver/live-lib.sh — shared by compose-live.sh and helm-live.sh: resolve a stack for containers,
# and the checks a running stack must pass whatever deployed it. Source after setting HERE, RA_HOME, Q.

fails=0
check() { if [ "$1" = 0 ]; then echo "  ok    $2"; else echo "  FAIL  $2"; fails=$((fails+1)); fi; }

# live_resolve STACK OUT EXTRAS — service host mode, which gives the container settings itself (state in the data
# volume, logs to stdout: core's .comp.serviceDefaults); LIVE_SCALE, when set, is the RA_SCALE
live_resolve() {
  local stack="$1" out="$2" extras="$3"
  (
    stack_env "$stack" service
    [ -n "${LIVE_SCALE:-}" ] && export RA_SCALE="$LIVE_SCALE"
    export FH_TIMER="${FH_TIMER:-5000}"   # a quick feed, so the checks see rows soon
    # shellcheck disable=SC2086
    stack_resolve "$out" "$stack" service $extras >/dev/null
  )
}

# live_services OUT — the long-running, rendered services of the resolved stack, sorted
live_services() {
  python3 -c "import json;print(' '.join(sorted(r['svc'] for r in json.load(open('$1/stack.json'))['instances'])))"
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

# live_setup OUT EXEC — the processes set themselves up (nothing prepares the data volume): every directory an
# instance declares in `writes exists, and each dual-mode reader HDB_k (k>0, -buildIndex, not its own writer)
# has linked <AIU_DIR>/HDB_k/default -> ../HDB_0/default; with INDEX_PER_HDB=1 there is no link.
# EXEC SVC CMD runs a shell command in that instance's container.
live_setup() {
  local out="$1" exec="$2" svc cmd what
  while IFS='|' read -r svc cmd what; do
    $exec "$svc" "$cmd" </dev/null >/dev/null 2>&1; check $? "$what"
  done < <(python3 - "$out/stack.json" <<'PY'
import json, os, sys
j = json.load(open(sys.argv[1])); env = j["env"]
for r in j["instances"]:
    for w in r.get("writes") or []:
        d = env.get(w, "")
        if d: print(f"{r['svc']}|test -d '{d}'|{w} ({d}), which {r['name']} writes, exists")
    n = r["name"]
    if n.startswith("HDB_") and n[4:].isdigit() and int(n[4:]) > 0 and "-buildIndex" in r["cmd"]:
        df = env["AIU_DIR"].rstrip("/") + "/" + n + "/default"
        if env.get("INDEX_PER_HDB") == "1":
            print(f"{r['svc']}|test ! -L '{df}'|{n} keeps its own index: {df} is not a link (INDEX_PER_HDB=1)")
        else:
            print(f"{r['svc']}|test \"$(readlink '{df}')\" = ../HDB_0/default|{n} linked {df} -> ../HDB_0/default")
PY
)
}

# live_volumes OUT EXEC — each shared directory is its own volume: an instance that only reads one (its `reads) cannot
# write it, and one that writes it (its `writes) can. EXEC SVC CMD runs a shell command in that instance's container.
live_volumes() {
  local out="$1" exec="$2" svc cmd want what rc
  while IFS='|' read -r svc cmd want what; do
    $exec "$svc" "$cmd" </dev/null >/dev/null 2>&1; rc=$?
    if [ "$want" = fail ]; then [ "$rc" -ne 0 ]; else [ "$rc" -eq 0 ]; fi; check $? "$what"
  done < <(python3 - "$out/stack.json" <<'PY'
import json, sys
j = json.load(open(sys.argv[1])); env = j["env"]
seen = set()
for r in j["instances"]:
    for kind, want in (("reads", "fail"), ("writes", "ok")):
        for s in r.get(kind) or []:
            d = env.get(s, "")
            if not d or (kind, d) in seen: continue   # one reader and one writer of each directory is enough
            seen.add((kind, d))
            p = d.rstrip("/") + "/.ra-volume-probe"
            word = "read-only" if want == "fail" else "writable"
            print(f"{r['svc']}|touch '{p}' && rm -f '{p}'|{want}|{s} ({d}) is {word} in {r['name']}, which {kind[:-1]}s it")
PY
)
}

# live_addon OUT GW_LOCAL_PORT LOGFILE — when the stack carries the probe add-on (fixtures/probe, ADDONS.md's worked
# example): its GW extension ran (.probe.ping answers `pong over qIPC from the host), and its PROBE instance is up
# and calling it (its log shows pong).
live_addon() {
  local out="$1" gwp="$2" logs="$3" r
  python3 -c "import json,sys;sys.exit(0 if any(x['name']=='PROBE' for x in json.load(open('$out/stack.json'))['instances']) else 1)" || return 0
  printf 'h:@[hopen;`::%s;{-1 "no GW: ",x; exit 1}];\n-1 .Q.s1 @[h;(`.probe.ping;::);{"error: ",x}];\nexit 0\n' "$gwp" > "$out/addon.q"
  r=$("$Q" "$out/addon.q" -q < /dev/null 2>&1)
  [ "$r" = '`pong' ]; check $? "the probe's GW extension ran: .probe.ping[] -> $r"
  grep -iqE 'probe.*[]| ] *pong$' "$logs"
  check $? "the PROBE instance is up, calling .probe.ping every PROBE_INTERVAL ms"
}
