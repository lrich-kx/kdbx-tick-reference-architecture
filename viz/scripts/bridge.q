// viz/scripts/bridge.q — the Stack Visualizer's live bridge, started by `viz/viz.sh --live` beside a running stack
// (do not run it by hand). It is not a role of the stack and it runs no part of it.
//
// What it does, and all it does:
//   - GETs /health, /ready and /metrics (core/utils/metrics.q) on each instance's own port, at the ports in
//     stack.json, with the stack's own TLS settings (stack.env: TLS_MODE, TLS_HOST, SSL_CA_CERT_FILE,
//     SSL_VERIFY_SERVER). One curl per poll, every transfer a GET.
//   - asks the orchestrator for its own report, read-only: `stack.sh summary`, `systemctl show`,
//     `supervisorctl status`, `docker compose ps --format json`, `kubectl get pods -o json`.
//   - on Kubernetes, where pods are not reachable from here, reads the counters from Prometheus's query API (a GET:
//     by URL, or through the API server with `kubectl get --raw`) and readiness from the pods' Ready condition.
//   - pushes what it read to the page over a websocket.
// It sends no q IPC message to any instance, and no command that starts, stops, signals or writes.
//
// The socket: 127.0.0.1 only (viz.sh gives -p 127.0.0.1:<port>). An upgrade is refused unless its Host is this
// machine's loopback and its Origin, when it sends one, is the page viz.sh serves; then nothing is sent to a socket
// until its first message carries the token the page read from /api/info.json (same-origin there). Any other
// message is ignored. HTTP GET and POST answer 404/405, q IPC is refused.
//
//   VIZ_OUT            viz.sh's output directory: stacks/local/stack.json, stacks/local/deploy/<target>/units.json,
//                      live/stack.env (the stack's settings), live/poll/ (this process's scratch)
//   VIZ_LIVE_RUNNER    bash (default), compose, systemd, supervisord or kubernetes
//   VIZ_LIVE_TOKEN     the token a socket must present (read once, then cleared from this process's environment, so
//                      nothing it runs inherits it); VIZ_PORT the page's port; VIZ_PID the page server's pid
//   VIZ_LIVE_MS        the poll period (1000; 5000 on Kubernetes), VIZ_LIVE_UNITS_MS the unit report's (5000),
//                      VIZ_LIVE_TIMEOUT a GET's time limit in seconds (2)
//   VIZ_LIVE_HOST      where the instances listen (127.0.0.1)
//   VIZ_LIVE_PROJECT   the Compose project, Helm release, systemd target or supervisord prefix (kdbx-tick)
//   VIZ_LIVE_NAMESPACE the Kubernetes namespace (default), VIZ_LIVE_PROMETHEUS the Prometheus to read: an http(s)
//                      URL, or svc:<namespace>/<service>:<port> to go through the API server
//   VIZ_ENVFILE        the settings file the stack was started with (stack.sh summary -e)
//   VIZ_LIVE_SYSTEMCTL, VIZ_LIVE_SUPERVISORCTL, VIZ_LIVE_DOCKER, VIZ_LIVE_KUBECTL  the program each adapter runs
//                      (systemctl, supervisorctl, docker, kubectl): a program's name or path, with no space, so it
//                      carries no argument; the verb and its arguments are fixed here

.br.dir:{f:string .z.f; $[any f="/";(last where f="/")#f;"."]}[];
system "l ",.br.dir,"/live.q";

.br.env:{$[count r:getenv x;r;""]};
.br.envd:{[k;d] $[count r:getenv k;r;d]};
.br.die:{-2 "bridge: ",x; exit 1};
.br.out:.br.env`VIZ_OUT;
.br.home:.br.envd[`RA_HOME;"."];
.br.runner:`$.br.envd[`VIZ_LIVE_RUNNER;"bash"];
if[not .br.runner in `bash`compose`systemd`supervisord`kubernetes; .br.die "unknown runner ",string .br.runner];
.br.token:.br.env`VIZ_LIVE_TOKEN; `VIZ_LIVE_TOKEN setenv "";   // stack.sh summary resolves, which loads add-ons' component.q: none sees the token
if[16>count .br.token; .br.die "VIZ_LIVE_TOKEN is not set (viz.sh --live sets it)"];
.br.pagePort:.br.env`VIZ_PORT;
.br.pid:.br.env`VIZ_PID;
.br.num:{[k;d] v:"J"$.br.env k; $[null v;d;v]};
.br.ms:250|.br.num[`VIZ_LIVE_MS;$[.br.runner=`kubernetes;5000;1000]];
.br.unitsMs:1000|.br.num[`VIZ_LIVE_UNITS_MS;5000];
.br.timeout:1|.br.num[`VIZ_LIVE_TIMEOUT;2];
.br.host:.br.envd[`VIZ_LIVE_HOST;"127.0.0.1"];
.br.project:.br.envd[`VIZ_LIVE_PROJECT;"kdbx-tick"];
.br.ns:.br.envd[`VIZ_LIVE_NAMESPACE;"default"];
.br.prom:.br.env`VIZ_LIVE_PROMETHEUS;
.br.envfile:.br.env`VIZ_ENVFILE;
{if[not .live.safe x; .br.die "not a usable name: ",x]} each (.br.host;.br.project;.br.ns);
.br.prog:{[k;d] p:.br.envd[k;d]; if[not all p in .Q.an,"-_./";.br.die "not a usable program (a name or a path, no spaces or arguments): ",p]; p};
.br.systemctl:.br.prog[`VIZ_LIVE_SYSTEMCTL;"systemctl"];
.br.supervisorctl:.br.prog[`VIZ_LIVE_SUPERVISORCTL;"supervisorctl"];
.br.docker:.br.prog[`VIZ_LIVE_DOCKER;"docker"];
.br.kubectl:.br.prog[`VIZ_LIVE_KUBECTL;"kubectl"];

// ---- the stack, as viz.sh resolved it -----------------------------------------------------------------------
.br.read:{[f] $[()~key hsym `$f;();read0 hsym `$f]};
.br.json:{[f] l:.br.read f; $[count l;@[.j.k;raze l;{(::)}];(::)]};
.br.target:$[.br.runner=`kubernetes;"helm";.br.runner=`bash;"";string .br.runner];
.br.stackFile:.br.out,"/stacks/local/",$[count .br.target;"deploy/",.br.target,"/";""],"stack.json";
.br.stack:.br.json .br.stackFile;
if[99h<>type .br.stack; .br.die "no stack.json at ",.br.stackFile];
.br.insts:.live.rows .br.stack`instances;
.br.unitsJson:$[count .br.target;.br.json .br.out,"/stacks/local/deploy/",.br.target,"/units.json";(::)];
.br.unitRows:$[99h=type .br.unitsJson;.live.rows .br.unitsJson`units;()];
.br.senv:.live.envOf[.br.read .br.out,"/live/stack.env";.br.home];
.br.tls:.live.tlsOf[.br.senv;{[k] getenv k}];
.br.prefix:{p:$[`METRICS_PREFIX in key x;x`METRICS_PREFIX;""]; $[count p;p;"kdbx_tick_"]} .br.senv;
// which ports this host reaches: all of them on one host; the published ones under Compose; none on Kubernetes
.br.published:$[.br.runner=`compose;{.live.gs[x;`instance]} each .br.unitRows where {0<count .live.g[x;`ports]} each .br.unitRows;
                .br.runner=`kubernetes;();
                (::)];
.br.t:.live.targets[.br.insts;.br.published];
if[.br.runner=`kubernetes; .br.t:update why:count[i]#enlist "read from Prometheus, not from here" from .br.t where not null port];
.br.names:.br.t`name;
.br.poll.dir:.br.out,"/live/poll";
system "mkdir -p ",.live.sq .br.poll.dir;
.br.cfg:.live.curlCfg[.br.t;.br.tls;.br.host;.br.poll.dir;.br.timeout];
.br.cfgFile:.br.poll.dir,"/poll.cfg";
(hsym `$.br.cfgFile) 0: .br.cfg`lines;

// ---- reading -----------------------------------------------------------------------------------------------
// q's system captures the output of one simple command, and signals on a non-zero exit: a compound command goes
// through sh -c, quoted here for the shell's double quotes
.br.sh:{[cmd] "sh -c \"",(raze {$[x in "\\\"$`";"\\",x;enlist x]} each cmd),"\""};
// a command's output lines and exit status; nothing here takes input from the page
.br.run:{[cmd]
  l:@[system;.br.sh "(",cmd,") 2>&1 < /dev/null; echo \"__rc=$?\"";{[e] enlist "__rc=127"}];
  rc:$[(0<count l)&(last l) like "__rc=*";"J"$5_last l;127];
  (rc;-1_l)};

.br.states:(`$.br.names)!count[.br.names]#enlist (`unknown;"");  // name -> (state; detail)
.br.metrics:(`$())!();                                           // name -> exposition text

.br.pollHttp:{[]
  if[0=count .br.cfg`map; :()];
  l:@[system;.br.sh "curl -K ",(.live.sq .br.cfgFile)," 2>/dev/null < /dev/null; true";{[e] ()}];
  w:.live.parseW l;
  m:(.br.cfg`map) lj `url xkey w;
  m:update code:0^code, rc:{$[null x;127;x]} each rc, err:{$[10h=type x;x;"curl gave no report (is curl on PATH?)"]} each err from m;
  one:{[m;n]
    g:{[m;n;e] r:first select from m where name~\:n, ep~\:e; (r`code;r`rc;r`err;r`file)}[m;n];
    h:g "health"; r:g "ready"; x:g "metrics";
    body:$[200=x 0;@[{"c"$read1 hsym `$x};x 3;""];""];
    mok:0<count ss[body;.br.prefix,"up"];
    s:.live.classify[first .br.states `$n;.br.tls`on;3#h;3#r;3#x;mok];
    (s;$[mok;body;""])};
  r:one[m] each rn:exec name from .br.t where reach;
  .br.states[`$rn]:r[;0];
  .br.metrics[`$rn]:r[;1];
  };
// instances that cannot be read from here say why
.br.markUnreached:{[] u:select from .br.t where not reach; if[count u; .br.states[`$u`name]:{(`unreachable;x)} each u`why];};

.br.unitsMsg:"";      // the last unit report sent
.br.unitsCmd:{[]
  $[.br.runner=`bash;(.live.sq .br.home,"/core/scripts/stack.sh")," summary",$[count .br.envfile;" -e ",.live.sq .br.envfile;""];
    .br.runner=`systemd;.br.systemctl," show -p Id,ActiveState,SubState,MainPID,ActiveEnterTimestamp,Result ",
      " " sv {x where .live.safe each x} .live.gs[;`unit] each .br.unitRows;
    .br.runner=`supervisord;.br.supervisorctl," status";
    .br.runner=`compose;.br.docker," compose -p ",.br.project," ps --all --format json";
    .br.kubectl," get pods -n ",.br.ns," -l app.kubernetes.io/instance=",.br.project," -o json"]};
.br.readUnits:{[]
  r:.br.run .br.unitsCmd[];
  rows:@[.live.units .br.runner;r 1;{[e] .live.noUnits}];
  // an empty report is an error to show, with the command's own words
  err:$[count rows;"";"no unit report (exit ",(string r 0),"): ",(240&count s)#s:" | " sv (3&count r 1)#r 1];
  if[.br.runner=`kubernetes; .br.k8sStates r 1];
  byI:$[.br.runner=`bash;.live.bashInstances rows;.live.byInstance[rows;.br.unitRows]];
  .live.msg.units[.br.runner;.br.target;err;byI]};

// Kubernetes: readiness from the pods, counters from Prometheus
.br.k8sStates:{[lines]
  p:.live.k8s.pods lines;
  svc:(.live.gs[;`instance] each .br.unitRows)!.live.gs[;`unit] each .br.unitRows;
  one:{[p;svc;n] r:select from p where unit~\:svc n;
    $[count r;(.live.k8s.state[first r`phase;first r`ready];first r`detail);(`dead;"no pod")]};
  .br.states[`$.br.names]:one[p;svc] each .br.names;
  };
.br.promCmd:{[]
  q:"/api/v1/query?query=",.live.k8s.query .br.prefix;
  $[.br.prom like "svc:*";
      [s:4_.br.prom; ns:(s?"/")#s; rest:(1+s?"/")_s;
       if[not all .live.safe each (ns;rest); :""];
       .br.kubectl," get --raw ",.live.sq "/api/v1/namespaces/",ns,"/services/",rest,"/proxy",q];
    .br.prom like "http*";"curl -s -m 5 ",.live.sq (.br.prom),q;
    ""]};
.br.promNote:"";
.br.pollProm:{[]
  c:.br.promCmd[];
  if[0=count c; .br.promNote:"no Prometheus named (viz.sh --live -prometheus): counters are not read"; :()];
  r:.br.run c;
  d:.live.k8s.prom r 1;
  .br.promNote:$[count d;"";"Prometheus gave no series (exit ",(string r 0),")"];
  .br.metrics:d;
  // an instance with a pod and no series serves no metrics, as far as Prometheus knows
  no:.br.names where (not (`$.br.names) in key d)&(first each .br.states `$.br.names) in `ready`starting;
  if[count no; .br.states[`$no]:{(`nometrics;"Prometheus has no series for it (METRICS_ENABLED is not 1 there, or it is not scraped)")} each no];
  };

// ---- the socket --------------------------------------------------------------------------------------------
.br.h:`int$();                              // sockets that presented the token
.br.lower:{(`$lower string key x)!value x};
.br.among:{[s;l] any s~/:l};                // a string is one of a list (`in` would compare an empty or one-character one by character)
.br.loopback:{[h] h:$[h like "[[]*";(1+h?"]")#h;(h?":")#h]; .br.among[h;("127.0.0.1";"localhost";"[::1]")]};
.br.originOk:{[o] $[0=count o;1b; .br.among[o;{x,":",.br.pagePort} each ("http://127.0.0.1";"http://localhost";"http://[::1]")]]};
.z.ac:{[x] hd:.br.lower x 1;
  s:{$[10h=type x;x;-10h=type x;enlist x;""]};   // a header's value as a string, whatever its length
  host:s $[`host in key hd;hd`host;""]; origin:s $[`origin in key hd;hd`origin;""];
  $[.br.loopback[host]&.br.originOk origin;(1;"viz");(2;"HTTP/1.1 403 Forbidden\r\nContent-Type: text/plain\r\nContent-Length: 19\r\nConnection: close\r\n\r\nloopback Host only\n")]};
.z.ph:{[x] "HTTP/1.1 404 Not Found\r\nContent-Type: text/plain\r\nContent-Length: 15\r\nConnection: close\r\n\r\nwebsocket only\n"};
.z.pp:{[x] "HTTP/1.1 405 Method Not Allowed\r\nContent-Type: text/plain\r\nContent-Length: 15\r\nConnection: close\r\n\r\nwebsocket only\n"};
.z.pg:.z.ps:.z.pi:{'"no q IPC"};
.z.wo:{[h]};
.z.wc:{[h] .br.h:.br.h except h;};
.br.send:{[h;m] @[neg h;m;{[e]}];};
.br.hello:{[]
  notes:{x where 0<count each x} (.br.promNote;
    $[.br.tls`on;"reading over TLS",$[count .br.tls`host;" as ",.br.tls`host;""],$[.br.tls`insecure;", server certificates not verified (SSL_VERIFY_SERVER=NO)";""];""]);
  .live.msg.hello[.br.runner;.br.ms;.br.prefix;.br.names;.br.tls`on;notes]};
.br.sample:{[] .live.msg.sample["j"$(.z.p-1970.01.01D0)%1000000;.br.names;.br.states;.br.metrics]};
.z.ws:{[x]
  if[.z.w in .br.h; :()];                    // the page has nothing to say after its token
  ok:@[{[x] j:.j.k x; (99h=type j)&.br.token~j`token};x;0b];
  if[not ok; @[hclose;.z.w;{[e]}]; :()];
  .br.h,:.z.w;
  .br.send[.z.w;.br.hello[]];
  if[count .br.unitsMsg; .br.send[.z.w;.br.unitsMsg]];
  .br.tick[];
  };

// ---- the loop ----------------------------------------------------------------------------------------------
.br.lastUnits:0Np;
.br.alive:{[] $[0=count .br.pid;1b;0<count @[system;"ps -p ",.br.pid," -o pid=";{[e] ()}]]};
.br.tick:{[]
  if[0=count .br.h; :()];                    // nobody is looking: nothing is read
  if[(null .br.lastUnits)|.br.unitsMs<=("j"$.z.p-.br.lastUnits)%1000000;
    .br.lastUnits:.z.p;
    m:.br.readUnits[];
    if[.br.runner=`kubernetes; .br.pollProm[]];
    if[not m~.br.unitsMsg; .br.unitsMsg:m; .br.send[;m] each .br.h]];
  if[not .br.runner=`kubernetes; .br.pollHttp[]; .br.markUnreached[]];
  s:.br.sample[];
  .br.send[;s] each .br.h;
  };
.z.ts:{[]
  if[not .br.alive[]; exit 0];               // the page's server has gone: so does the bridge
  @[.br.tick;::;{[e] -2 "bridge: ",e;}];
  };
if[not all .br.pid in .Q.n; .br.die "VIZ_PID is not a pid"];
system "t ",string .br.ms;
-1 "bridge: ",(string .br.runner)," runner, ",(string count .br.names)," instances, every ",(string .br.ms)," ms",$[.br.tls`on;", TLS";""];
