// viz/scripts/live-test.q — checks viz/scripts/live.q, the live bridge's rules, on recorded output.
//
//   q viz/scripts/live-test.q      (RA_HOME or the cwd is the repo)
//
// No stack, no orchestrator and no network: the settings and TLS rules, the GETs a poll makes, how an instance's
// state is told from its answers, and each read-only adapter on the fixtures in viz/test/fixtures/live/ (their
// README says which were recorded and which were written in the tool's format). Exits 1 on a failure.

.t.home:$[count h:getenv`RA_HOME;h;first system"pwd"];
system "l ",.t.home,"/viz/scripts/live.q";
.t.fx:{read0 hsym `$.t.home,"/viz/test/fixtures/live/",x};
.t.n:0; .t.f:0;
.t.check:{[nm;ok] .t.n+:1; if[not 1b~ok;.t.f+:1]; -1 $[1b~ok;"ok   ";"FAIL "],nm;};
.t.eq:{[nm;got;want] ok:got~want; .t.check[nm;ok]; if[not ok;-1 "       got  ",.Q.s1 got; -1 "       want ",.Q.s1 want];};
.t.row:{[t;u] first select from t where unit~\:u};

// ---- settings ----
e:.live.envOf[("TLS_MODE=2";"TLS_HOST=tick.internal";"SSL_CA_CERT_FILE=$RA_HOME/certs/ca.pem";"HDB_DIR=${RA_HOME}/app/hdb";"EMPTY=";"";"# note";"A=b=c");"/opt/ra"];
.t.eq["stack.env: K=V lines, $RA_HOME and ${RA_HOME} placed";e`SSL_CA_CERT_FILE`HDB_DIR;("/opt/ra/certs/ca.pem";"/opt/ra/app/hdb")];
.t.eq["stack.env: an empty value, and a value holding =";e`EMPTY`A;("";"b=c")];
.t.eq["stack.env: no lines -> no settings";count .live.envOf[();"/x"];0];
none:{[k] ""};
.t.eq["TLS: TLS_MODE 2 with a pinned host and a CA";.live.tlsOf[e;none];`on`host`ca`insecure!(1b;"tick.internal";"/opt/ra/certs/ca.pem";0b)];
.t.eq["TLS: off by default";(.live.tlsOf[(`$())!();none])`on;0b];
.t.eq["TLS: TLS_MODE=0 is off";(.live.tlsOf[(enlist `TLS_MODE)!enlist enlist "0";none])`on;0b];
.t.eq["TLS: mixed mode (1) dials TLS, as the stack's own clients do";(.live.tlsOf[(enlist `TLS_MODE)!enlist enlist "1";none])`on;1b];
.t.eq["TLS: a setting stack.env leaves empty comes from the caller's environment";
  .live.tlsOf[`TLS_MODE`SSL_CA_CERT_FILE!(enlist "2";"");{[k] $[k=`SSL_CA_CERT_FILE;"/etc/ca.pem";k=`SSL_VERIFY_SERVER;"no";""]}]`ca`insecure;("/etc/ca.pem";1b)];

// ---- probes ----
insts:(`name`port!("TP";5010f);`name`port!("RDB";5011f);`name`port!("JOB";0n);`name`port!("GW";5013f));
t:.live.targets[insts;::];
.t.eq["targets: every port is read on one host; an instance without a port says so";(t`reach;t[2]`why);(1101b;"no port")];
t2:.live.targets[insts;enlist "GW"];
.t.eq["targets: under Compose only a published port is read";(t2`reach;t2[0]`why);(0001b;"its port is not published to this host")];
plain:`on`host`ca`insecure!(0b;"";"";0b);
c:.live.curlCfg[t;plain;"127.0.0.1";"/tmp/p";2];
.t.eq["poll: three GETs per readable instance";count c`map;9];
.t.eq["poll: plain http at the host";first (c`map)`url;"http://127.0.0.1:5010/health"];
.t.eq["poll: the endpoints are /health, /ready and /metrics, and nothing else";asc distinct (c`map)`ep;asc ("health";"ready";"metrics")];
.t.check["poll: no option that sends a body, another method, or follows a redirect";
  not any {any x like/: ("data*";"request*";"upload*";"form*";"location*";"-X*";"-d*";"-T*";"-F*";"-L*")} each c`lines];
.t.check["poll: each transfer has a time limit";any (c`lines) like "max-time = 2"];
tl:`on`host`ca`insecure!(1b;"tick.internal";"/opt/ra/certs/ca.pem";0b);
ct:.live.curlCfg[t;tl;"127.0.0.1";"/tmp/p";2];
.t.eq["poll under TLS: https, by the name the stack's clients dial";first (ct`map)`url;"https://tick.internal:5010/health"];
.t.check["poll under TLS: the stack's CA verifies the server";any (ct`lines) like "cacert = \"/opt/ra/certs/ca.pem\""];
.t.check["poll under TLS: the pinned name is dialled at the host";any (ct`lines) like "connect-to = \"tick.internal:5010:127.0.0.1:5010\""];
.t.check["poll under TLS: verification stays on";not any (ct`lines) like "insecure"];
.t.check["poll under TLS: SSL_VERIFY_SERVER=NO turns it off, as it does for the stack";any (.live.curlCfg[t;@[tl;`insecure;:;1b];"127.0.0.1";"/tmp/p";2]`lines) like "insecure"];
.t.eq["poll under TLS with no pinned host: https at the host";first (.live.curlCfg[t;@[tl;`host;:;""];"127.0.0.1";"/tmp/p";2]`map)`url;"https://127.0.0.1:5010/health"];
w:.live.parseW ("http://127.0.0.1:5010/health\t200\t0\t";"http://127.0.0.1:5011/health\t000\t7\tFailed to connect to 127.0.0.1 port 5011 after 0 ms: Couldn't connect to server";"junk";"http://127.0.0.1:5013/ready\t503\t0\t");
.t.eq["curl's report: url, http code, exit code, message";(w`code;w`rc;w[1]`err);(200 0 503;0 7 0;"Failed to connect to 127.0.0.1 port 5011 after 0 ms: Couldn't connect to server")];
.t.eq["curl's report: nothing -> no rows";count .live.parseW ();0];

ok:(200;0;""); no:(0;7;"refused"); slow:(0;28;"timed out");
.t.eq["state: /ready 200 -> ready";first .live.classify[`unknown;0b;ok;ok;ok;1b];`ready];
.t.eq["state: alive and /ready 503 -> starting";first .live.classify[`ready;0b;ok;(503;0;"");ok;1b];`starting];
.t.eq["state: nothing listens -> dead";first .live.classify[`ready;0b;no;no;no;0b];`dead];
.t.eq["state: accepts and does not answer, after being dead -> starting";first .live.classify[`dead;0b;slow;slow;slow;0b];`starting];
.t.eq["state: accepts and does not answer, after being ready -> busy";first .live.classify[`ready;0b;slow;slow;slow;0b];`busy];
.t.eq["state: ... and stays busy";first .live.classify[`busy;0b;slow;slow;slow;0b];`busy];
.t.eq["state: answers HTTP without /health -> serves no metrics";first .live.classify[`unknown;0b;(404;0;"");(404;0;"");(404;0;"");0b];`nometrics];
r:.live.classify[`unknown;1b;(0;60;"SSL certificate problem: unable to get local issuer certificate");no;no;0b];
.t.eq["state: a certificate the CA does not verify -> unreachable, with curl's words";r;(`unreachable;"TLS: SSL certificate problem: unable to get local issuer certificate")];
.t.eq["state: a TLS handshake against a plain port -> unreachable (TLS)";first .live.classify[`unknown;1b;(0;35;"");no;no;0b];`unreachable];
.t.check["state: plain http against a TLS-only port says so";(last .live.classify[`unknown;0b;(0;52;"Empty reply from server");no;no;0b]) like "*TLS only*"];
.t.check["state: every state carries a detail unless ready with metrics";(0=count last .live.classify[`unknown;0b;ok;ok;ok;1b])&0<count last .live.classify[`unknown;0b;ok;ok;ok;0b]];

// ---- units ----
u:.live.units.bash .t.fx "stack-summary.txt";
.t.eq["stack.sh summary: a row per instance";count u;8];
.t.eq["stack.sh summary: up, with pid and uptime";(.t.row[u;"TP"])`status`ok;("up";1b)];
.t.check["stack.sh summary: the detail is the pid and the uptime";{(x like "pid *")&0<count ss[x;", up "]} .t.row[u;"TP"]`detail];
ud:.live.units.bash .t.fx "stack-summary-dead.txt";
.t.eq["stack.sh summary: a dead instance";(.t.row[ud;"RDB"])`status`ok`detail;("dead";0b;"no process")];
.t.eq["stack.sh summary: the others are still up";"j"$sum ud`ok;7];
.t.eq["stack.sh summary: nothing installed -> no rows";count .live.units.bash enlist "No stack installed under /x: start it with stack.sh up first.";0];
.t.eq["the bash runner's rows are named by instance";(.live.bashInstances u)`instance;u`unit];

s:.live.units.systemd .t.fx "systemctl-show.txt";
.t.eq["systemctl show: a row per unit";s`unit;("kdbx-tick-tp.service";"kdbx-tick-rdb.service";"kdbx-tick-hdb.service";"kdbx-tick-gw.service")];
.t.eq["systemctl show: ActiveState (SubState)";s`status;("active (running)";"failed (failed)";"activating (start)";"inactive (dead)")];
.t.eq["systemctl show: only active is up";s`ok;1000b];
.t.eq["systemctl show: pid and start time, or the failed result";s[0 1]`detail;("pid 4012, since Thu 2026-12-03 09:14:02 UTC";"result exit-code")];
.t.eq["systemctl show: no output -> no rows";count .live.units.systemd ();0];

p:.live.units.supervisord .t.fx "supervisorctl-status.txt";
.t.eq["supervisorctl status: name and state";(p`unit;p`status);(("kdbx-tick-tp";"kdbx-tick-rdb";"kdbx-tick-hdb";"kdbx-tick-gw");("RUNNING";"FATAL";"STARTING";"STOPPED"))];
.t.eq["supervisorctl status: only RUNNING is up";p`ok;1000b];
.t.eq["supervisorctl status: the rest of the line is the detail";p[0 1 2]`detail;("pid 4012, uptime 0:05:01";"Exited too quickly (process log may have details)";"")];
.t.eq["supervisorctl status: supervisord not running -> no rows";count .live.units.supervisord .t.fx "supervisorctl-down.txt";0];

c1:.live.units.compose .t.fx "compose-ps.ndjson";
c2:.live.units.compose .t.fx "compose-ps-array.json";
.t.eq["docker compose ps: one object per line and one array read the same";c1;c2];
.t.eq["docker compose ps: State (Health)";c1`status;("running (healthy)";"exited";"running (starting)";"running (unhealthy)")];
.t.eq["docker compose ps: running and not unhealthy is up";c1`ok;1010b];
.t.eq["docker compose ps: the unit is the service, the detail Docker's status line";(c1[1]`unit;c1[1]`detail);("rdb";"Exited (137) 10 seconds ago")];
.t.eq["docker compose ps: no containers -> no rows";count .live.units.compose ();0];
.t.eq["docker compose ps: not JSON -> no rows";count @[.live.units.compose;enlist "no configuration file provided: not found";{.live.noUnits}];0];
c3:.live.units.compose .t.fx "compose-ps-real.ndjson";
.t.eq["docker compose ps, recorded from Compose: a row per service, the one-shot volume service included";asc c3`unit;asc ("chained-rdb";"fh";"gw";"hdb";"idb";"ra-volumes";"rdb";"rte";"tp")];
.t.eq["docker compose ps, recorded: running with no healthcheck reads running, and is up";(exec first status from c3 where unit like "gw";exec first ok from c3 where unit like "gw");("running";1b)];

units:(`instance`unit!("TP";"tp");`instance`unit!("RDB";"rdb");`instance`unit!("HDB";"hdb");`instance`unit!("GW";"gw");`instance`unit!("FH";"fh"));
b:.live.byInstance[c1;units];
.t.eq["units.json names each row's instance";b`instance;("TP";"RDB";"HDB";"GW";"FH")];
.t.eq["an instance the report does not list is reported as such";(last b)`status`ok;("not reported";0b)];
m:.j.k .live.msg.units[`compose;"compose";"";b];
.t.eq["the units message: by instance, status, ok and detail";(m[`units;`RDB]`status;m[`units;`TP]`ok;m`target);("exited";1b;"compose")];
.t.eq["the units message with no rows carries the error";(.j.k .live.msg.units[`compose;"compose";"docker: not found";.live.bashInstances .live.noUnits])`error;"docker: not found"];

// ---- Kubernetes ----
k:.live.k8s.pods .t.fx "kubectl-pods.json";
.t.eq["kubectl get pods: one row per unit (app.kubernetes.io/name); a pod without the label is dropped";asc k`unit;asc ("tp";"rdb";"hdb-0";"gw")];
.t.eq["kubectl get pods: Ready is the pod's Ready condition";(.t.row[k;"tp"]`ready;.t.row[k;"hdb-0"]`ready);(1b;0b)];
.t.eq["kubectl get pods: a unit with two pods is read by its newest";.t.row[k;"rdb"]`status`ready;("Running (CrashLoopBackOff)";0b)];
.t.check["kubectl get pods: the detail names the pod, its node and its restarts";(.t.row[k;"rdb"]`detail)~"pod rdb-7c9d8-fghij, node ip-10-0-1-17.ec2.internal, 3 restarts"];
.t.eq["kubectl get pods: a pending pod is unscheduled";(.t.row[k;"hdb-0"]`status;.t.row[k;"hdb-0"]`node);("Pending (ContainerCreating)";"")];
.t.eq["pod state: ready, starting (running or pending, not ready), dead (failed)";
  {[k;u] r:.t.row[k;u]; .live.k8s.state[r`phase;r`ready]}[k] each ("tp";"rdb";"hdb-0";"gw");`ready`starting`starting`dead];
.t.eq["kubectl get pods: no pods -> no rows";count .live.k8s.pods .t.fx "kubectl-pods-empty.json";0];
.t.eq["kubectl get pods: an error message -> no rows";count .live.k8s.pods enlist "error: You must be logged in to the server (Unauthorized)";0];
ku:.live.units.kubernetes .t.fx "kubectl-pods.json";
.t.eq["kubectl get pods as unit rows: ok is the Ready condition";(.t.row[ku;"tp"]`ok;.t.row[ku;"gw"]`ok);(1b;0b)];

pr:.live.k8s.prom .t.fx "prometheus-query.json";
.t.eq["Prometheus: series grouped by their proc label; a series without one is dropped";asc key pr;asc `TP`RDB`HDB_0];
tp:"\n" vs pr`TP;
.t.check["Prometheus: each series is an exposition line, name{labels} value";any {(x like "kdbx_tick_tp_msgs_total{*")&(x like "* 1234")&0<count ss[x;"proc=\"TP\""]} each tp];
.t.check["Prometheus: the text ends with a newline, as a /metrics body does";"\n"=last pr`TP];
.t.check["Prometheus: a label value is escaped";any {(x like "kdbx_tick_rdb_rows{*")&(x like "* 60")&0<count ss[x;"table=\"we\\\"ather\""]} each "\n" vs pr`RDB];
.t.eq["Prometheus: an error answer -> nothing";count .live.k8s.prom .t.fx "prometheus-error.json";0];
.t.eq["Prometheus: not JSON -> nothing";count .live.k8s.prom enlist "Error from server (NotFound): services \"prometheus\" not found";0];
.t.eq["Prometheus: the query asks for every series with the stack's prefix";.live.k8s.query "kdbx_tick_";"%7B__name__%3D~%22kdbx_tick_.%2B%22%7D"];

// ---- messages ----
h:.j.k .live.msg.hello[`bash;1000;"kdbx_tick_";("TP";"RDB");0b;()];
.t.eq["hello: runner, interval, prefix, instances";(h`runner;h`intervalMs;h`prefix;h`instances);("bash";1000f;"kdbx_tick_";("TP";"RDB"))];
sm:.j.k .live.msg.sample[1796288400000;("TP";"RDB");`TP`RDB!((`ready;"");(`dead;"nothing listens on its port"));(enlist `TP)!enlist "kdbx_tick_up{proc=\"TP\"} 1\n"];
.t.eq["sample: each instance's state, detail and metrics text";(sm[`instances;`TP]`state;sm[`instances;`TP]`metrics;sm[`instances;`RDB]`state;sm[`instances;`RDB]`metrics);
  ("ready";"kdbx_tick_up{proc=\"TP\"} 1\n";"dead";"")];

// ---- names that reach a command line ----
.t.eq["a name, selector or unit is checked before it is put on a command line";.live.safe each ("kdbx-tick";"kdbx-tick-tp.service";"a;rm -rf /";"$(x)";"");11000b];
.t.check["a path with a quote in it is refused";@[{.live.sq x;0b};"/tmp/it's";{1b}]];

-1 "live-test: ",(string .t.n-.t.f)," passed, ",(string .t.f)," failed";
exit $[.t.f;1;0];
