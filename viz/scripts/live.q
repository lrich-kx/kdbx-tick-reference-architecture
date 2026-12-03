// viz/scripts/live.q — the pure parts of the Stack Visualizer's live bridge (bridge.q loads it; live-test.q checks it).
//
// Nothing here opens a connection or runs a command: these are the rules that turn what the bridge reads into what
// it tells the page.
//   settings   .live.envOf (stack.env), .live.tlsOf (the stack's TLS settings)
//   probes     .live.targets (which instance is read where), .live.curlCfg (the GETs of one poll), .live.parseW
//              (curl's report of them), .live.classify (an instance's state from its three answers)
//   units      .live.units.bash|systemd|supervisord|compose|kubernetes: the orchestrator's own report, as
//              (unit; status; ok; detail) rows, and .live.byInstance, which names each row's instance (units.json)
//   kubernetes .live.k8s.pods (readiness and placement from `kubectl get pods -o json`), .live.k8s.prom (the
//              Prometheus query API's answer as one exposition text per instance)

// ---- small helpers ------------------------------------------------------------------------------------------
.live.rows:{$[98h=type x;{x y}[x] each til count x;99h=type x;enlist x;0=count x;();x]};   // .j.k's table -> dicts
.live.str:{$[10h=type x;x;-10h=type x;enlist x;-11h=type x;string x;(::)~x;"";0h=type x;"";x~(x+0n);"";string x]};
.live.g:{[d;k] $[99h<>type d;"";k in key d;d k;""]};                                        // a key of a dict, or ""
.live.gs:{[d;k] .live.str .live.g[d;k]};
.live.safe:{[s] (0<count s)&all s in .Q.an,"-_.:/="};   // a name, selector or unit that may be put on a command line
.live.sq:{[s] if["'" in s;'"a path with a single quote in it: ",s]; "'",s,"'"};             // a path, shell-quoted
.live.kv:{$[2>count x;0b;10h<>type x;0b;("=" in x)&(not "="=first x)&not "#"=first x]};          // a K=V line

// ---- settings -----------------------------------------------------------------------------------------------
// stack.env's K=V lines as a dictionary, $RA_HOME placed (as stack.sh's load_env does)
.live.envOf:{[lines;home]
  l:lines where .live.kv each lines;
  if[0=count l;:(`$())!()];
  i:l?\:"=";
  (`$i#'l)!{[h;v] ssr[ssr[v;"${RA_HOME}";h];"$RA_HOME";h]}[home] each (1+i)_'l};

// The stack's own TLS settings (core/utils/tls.q): TLS_MODE above 0 means every instance listens with TLS and a
// client dials tcps, TLS_HOST is the one name every peer is dialled by (and verified as), SSL_CA_CERT_FILE the CA,
// SSL_VERIFY_SERVER=NO skips the check. A setting stack.env leaves empty falls back to `fallback` (the bridge's
// own environment, which holds the caller's settings file).
.live.tlsOf:{[env;fallback]
  gv:{[e;f;k] v:$[k in key e;e k;""]; $[count v;v;f k]}[env;fallback];
  m:"J"$gv`TLS_MODE;
  `on`host`ca`insecure!(0<0^m;gv`TLS_HOST;gv`SSL_CA_CERT_FILE;"NO"~upper gv`SSL_VERIFY_SERVER)};

// ---- probes -------------------------------------------------------------------------------------------------
// Where each instance is read: (name; port; reach; why). `published` is the list of instance names whose port the
// host can reach, or (::) when every port is (the bash runner, systemd, supervisord: one host).
.live.targets:{[insts;published]
  nm:.live.gs[;`name] each insts;
  pt:{p:.live.g[x;`port]; $[(type p) in -9 -7 -6h;$[null p;0N;"j"$p];0N]} each insts;
  reach:(not null pt)&$[(::)~published;(count nm)#1b;nm in published];
  why:{[p;r] $[null p;"no port";r;"";"its port is not published to this host"]}'[pt;reach];
  ([] name:nm; port:pt; reach:reach; why:why)};

.live.endpoints:("health";"ready";"metrics");
// one GET's URL: under TLS the name the stack's own clients dial (TLS_HOST when pinned), else the host
.live.url:{[tls;host;port;ep]
  $[tls`on;"https://",$[count tls`host;tls`host;host];"http://",host],":",(string port),"/",ep};
// The GETs of one poll as a curl config file's lines, and the URL -> (name; endpoint) map to read curl's report by.
// Every transfer is a GET; nothing is sent to an instance but the request line and headers.
.live.curlCfg:{[t;tls;host;dir;timeout]
  t:select from t where reach;
  hdr:("silent";"parallel";"write-out = \"",.live.curlW,"\"";"parallel-max = 64";"max-time = ",string timeout;"connect-timeout = ",string 1|timeout-1);
  if[tls`on;
    if[count tls`ca;hdr,:enlist "cacert = \"",tls[`ca],"\""];
    if[tls`insecure;hdr,:enlist "insecure"];
    if[(count tls`host)&not host~tls`host;      // dial the host, present and verify the pinned name
      hdr,:{[tls;host;p] "connect-to = \"",tls[`host],":",(string p),":",host,":",(string p),"\""}[tls;host] each distinct t`port]];
  one:{[tls;host;dir;n;p;ep] u:.live.url[tls;host;p;ep];
    `url`name`ep`file`lines!(u;n;ep;dir,"/",n,".",ep;("url = \"",u,"\"";"output = \"",dir,"/",n,".",ep,"\""))};
  r:raze {[one;tls;host;dir;n;p] one[tls;host;dir;n;p] each .live.endpoints}[one;tls;host;dir]'[t`name;t`port];
  `lines`map!(hdr,raze r[;`lines];([] url:r[;`url]; name:r[;`name]; ep:r[;`ep]; file:r[;`file]))};
// curl's report format (write-out, in the config file): one line per transfer
.live.curlW:"%{url_effective}\\t%{http_code}\\t%{exitcode}\\t%{errormsg}\\n";
// curl's report: url TAB http_code TAB exitcode TAB errormsg, one line per transfer
.live.parseW:{[lines]
  f:"\t" vs/: lines where {$[10h=type x;(x like "http*")&"\t" in x;0b]} each lines;
  if[0=count f;:([] url:(); code:`long$(); rc:`long$(); err:())];
  f:f where 2<=count each f;
  ([] url:f[;0]; code:0^"J"$f[;1]; rc:{$[2<count x;0^"J"$x 2;0]} each f; err:{$[3<count x;"\t" sv 3_x;""]} each f)};

// curl exit codes that mean TLS failed (handshake, peer certificate, CA, cipher, client certificate)
.live.tlsRc:35 51 53 54 58 59 60 64 66 77 80 82 83 90 91;
// An instance's state from the answers to its three GETs. h, r, m: (code; rc; err) of /health, /ready and
// /metrics; mok: the /metrics body is an exposition; was: its state at the last poll.
//   ready        /ready answered 200
//   starting     alive (/health 200) and not ready, or it accepts the connection and has not answered yet after
//                being dead (a q loading its script listens before it serves)
//   busy         it was ready and now accepts the connection without answering in time
//   dead         nothing listens on its port
//   nometrics    it answers HTTP but serves no /health: METRICS_ENABLED is not 1 there, or it is not a q process
//   unreachable  it cannot be read from here: TLS failed, or another transport error; detail says which
.live.classify:{[was;tlsOn;h;r;m;mok]
  if[200=r 0; :(`ready;$[mok;"";"/metrics did not answer with an exposition"])];
  if[200=h 0; :(`starting;"alive, /ready answers ",string r 0)];
  if[0<max (h 0;r 0;m 0); :(`nometrics;"answers on its port but serves no /health (METRICS_ENABLED is not 1 there, or it is not a q process)")];
  rc:h 1; err:h 2;
  if[rc=7; :(`dead;"nothing listens on its port")];
  if[rc=28; :($[was in `ready`busy;`busy;`starting];"accepts the connection but has not answered in time")];
  if[rc in .live.tlsRc; :(`unreachable;"TLS: ",$[count err;err;"curl exit ",string rc])];
  if[tlsOn&rc in 52 56; :(`unreachable;"TLS: no TLS answer on this port (",$[count err;err;"curl exit ",string rc],")")];
  if[rc in 52 56; :(`unreachable;"no HTTP answer: the instance may listen with TLS only (",$[count err;err;"curl exit ",string rc],")")];
  (`unreachable;$[count err;err;"curl exit ",string rc])};

// ---- units: the orchestrator's own report -------------------------------------------------------------------
.live.unitT:{[u;s;o;d] ([] unit:u; status:s; ok:o; detail:d)};
.live.noUnits:.live.unitT[();();`boolean$();()];

// `stack.sh summary`: NAME PORT PID STATE UP AFTER, a row per instance, then a blank line and the count
.live.units.bash:{[lines]
  i:lines?""; l:1_i#lines;                                   // between the header and the blank line
  if[0=count l;:.live.noUnits];
  f:{x where 0<count each x} each " " vs/: l;
  f:f where 5<=count each f;
  if[0=count f;:.live.noUnits];
  up:f[;3]~\:"up";
  .live.unitT[f[;0];?[up;count[f]#enlist "up";count[f]#enlist "dead"];up;
    {[r;u] $[u;"pid ",r[2],", up ",r 4;"no process"]}'[f;up]]};

// `systemctl show -p Id,ActiveState,SubState,MainPID,ActiveEnterTimestamp,Result <unit>...`: K=V blocks, a blank
// line between units
.live.units.systemd:{[lines]
  b:"\n" vs/: "\n\n" vs "\n" sv lines;
  b:{x where .live.kv each x} each b; b:b where 0<count each b;
  if[0=count b;:.live.noUnits];
  d:{i:x?\:"="; (`$i#'x)!(1+i)_'x} each b;
  g:{[d;k] $[k in key d;d k;""]};
  a:g[;`ActiveState] each d; s:g[;`SubState] each d;
  .live.unitT[g[;`Id] each d;{x,$[count y;" (",y,")";""]}'[a;s];a~\:"active";
    {[g;d] p:g[d;`MainPID]; t:g[d;`ActiveEnterTimestamp]; r:g[d;`Result];
      ", " sv {x where 0<count each x} ($[(0<count p)&not p~enlist "0";"pid ",p;""];$[count t;"since ",t;""];$[(0<count r)&not r~"success";"result ",r;""])}[g] each d]};

// `supervisorctl status`: name, state, then the rest ("pid 4012, uptime 0:05:01", "Not started", "Exited too quickly ...")
.live.units.supervisord:{[lines]
  l:lines where 0<count each lines;
  f:{x where 0<count each x} each " " vs/: l;
  f:f where (2<=count each f)&{$[1<count x;all (x 1) in .Q.A,"_";0b]} each f;   // "unix:///...sock no such file" is not a row
  if[0=count f;:.live.noUnits];
  .live.unitT[f[;0];f[;1];f[;1]~\:"RUNNING";{" " sv 2_x} each f]};

// `docker compose ps --all --format json`: one object per line (Compose v2.21 and later) or one array (earlier)
.live.units.compose:{[lines]
  l:lines where 0<count each lines;
  if[0=count l;:.live.noUnits];
  o:$["["=first first l;.live.rows .j.k raze l;{.j.k x} each l where l like "{*"];
  o:o where 99h=type each o;
  if[0=count o;:.live.noUnits];
  st:.live.gs[;`State] each o; hl:.live.gs[;`Health] each o;
  .live.unitT[.live.gs[;`Service] each o;{x,$[count y;" (",y,")";""]}'[st;hl];
    (st~\:"running")&not hl~\:"unhealthy";.live.gs[;`Status] each o]};

// `kubectl get pods -o json`, as unit rows: the unit is the pod's app.kubernetes.io/name (the chart's Deployment)
.live.units.kubernetes:{[lines]
  p:.live.k8s.pods lines;
  if[0=count p;:.live.noUnits];
  .live.unitT[p`unit;p`status;p`ready;p`detail]};

// Unit rows named by instance, from units.json's units (instance, unit); a row whose unit units.json does not
// name is dropped, and an instance the report does not mention is reported as such.
.live.byInstance:{[rows;units]
  inst:.live.gs[;`instance] each units; unit:.live.gs[;`unit] each units;
  m:unit!inst;
  r:select from rows where unit in key m;
  r:update instance:m unit from r;
  miss:inst where not inst in r`instance;
  (`instance`status`ok`detail#r),([] instance:miss; status:count[miss]#enlist "not reported"; ok:count[miss]#0b; detail:count[miss]#enlist "the orchestrator's report does not list this unit")};
// the bash runner's rows are named by instance already
.live.bashInstances:{[rows] `instance`status`ok`detail#update instance:unit from rows};

// ---- Kubernetes ---------------------------------------------------------------------------------------------
// `kubectl get pods -o json` -> (unit; phase; ready; status; detail; node). A pod is ready when its Ready condition
// is True (the kubelet's own probe of /ready); a Deployment with several pods is read by its newest.
.live.k8s.pods:{[lines]
  e:([] unit:(); phase:(); ready:`boolean$(); status:(); detail:(); node:());
  j:@[.j.k;raze lines;{(::)}];
  if[99h<>type j;:e];
  it:.live.rows .live.g[j;`items];
  it:it where 99h=type each it;
  if[0=count it;:e];
  one:{[p]
    md:.live.g[p;`metadata]; st:.live.g[p;`status]; sp:.live.g[p;`spec];
    lb:.live.g[md;`labels];
    cond:.live.rows .live.g[st;`conditions];
    rdy:any {("Ready"~.live.gs[x;`type])&"True"~.live.gs[x;`status]} each cond;
    cs:.live.rows .live.g[st;`containerStatuses];
    rs:sum {r:.live.g[x;`restartCount]; $[(type r) in -9 -7h;"j"$r;0]} each cs;
    wait:{w:.live.g[.live.g[.live.g[x;`state];`waiting];`reason]; .live.str w} each cs;
    wait:wait where 0<count each wait;
    ph:.live.gs[st;`phase]; nd:.live.gs[sp;`nodeName];
    `unit`phase`ready`status`detail`node`created!(.live.gs[lb;`$"app.kubernetes.io/name"];ph;rdy;
      ph,$[rdy;" (ready)";count wait;" (",(first wait),")";" (not ready)"];
      ", " sv {x where 0<count each x} ("pod ",.live.gs[md;`name];$[count nd;"node ",nd;"unscheduled"];$[rs>0;(string rs)," restarts";""]);
      nd;.live.gs[md;`creationTimestamp])};
  r:one each it;
  t:([] unit:r[;`unit]; phase:r[;`phase]; ready:r[;`ready]; status:r[;`status]; detail:r[;`detail]; node:r[;`node]; created:r[;`created]);
  t:select from t where 0<count each unit;
  delete created from 0!select by unit from `created xasc t};      // the newest pod of each unit
// a pod's state for a card: ready, starting (scheduled or running, not ready) or dead (failed, or no pod)
.live.k8s.state:{[phase;ready] $[ready;`ready;phase in ("Running";"Pending");`starting;`dead]};

// The Prometheus query API's answer to {__name__=~"<prefix>.+"} -> proc!text: each instance's series as exposition
// lines, so the page reads them as it reads a /metrics body. The series' `proc` label is the instance (procName).
.live.k8s.prom:{[lines]
  e:(`$())!();
  j:@[.j.k;raze lines;{(::)}];
  if[99h<>type j;:e];
  if[not "success"~.live.gs[j;`status];:e];
  res:.live.rows .live.g[.live.g[j;`data];`result];
  res:res where 99h=type each res;
  if[0=count res;:e];
  one:{[s]
    m:.live.g[s;`metric]; v:.live.g[s;`value];
    nm:.live.gs[m;`$"__name__"]; pr:.live.gs[m;`proc];
    lb:(key m) except `$"__name__";
    val:$[(0h=type v)&2=count v;.live.str v 1;""];
    esc:{ssr/[x;("\\";"\"";"\n");("\\\\";"\\\"";"\\n")]};
    (pr;nm,$[count lb;"{",(","sv {[m;esc;k] (string k),"=\"",(esc .live.str m k),"\""}[m;esc] each lb),"}";""]," ",val)};
  r:one each res;
  r:r where (0<count each r[;0])&not r[;1] like "* ";
  pr:`$r[;0];
  {"\n" sv x,enlist ""} each r[;1] group pr};
// the query, URL-encoded
.live.k8s.query:{[prefix] "%7B__name__%3D~%22",prefix,".%2B%22%7D"};

// ---- what the bridge says -----------------------------------------------------------------------------------
.live.msg.hello:{[runner;ms;prefix;names;tlsOn;notes]
  .j.j `type`runner`intervalMs`prefix`instances`tls`notes!(`hello;runner;ms;prefix;names;tlsOn;notes)};
// states: name!(state; detail); metrics: name!text ("" when none)
.live.msg.sample:{[t;names;states;metrics]
  one:{[states;metrics;n] s:states n; `state`detail`metrics!(s 0;s 1;$[n in key metrics;metrics n;""])};
  .j.j `type`t`instances!(`sample;t;(`$names)!one[states;metrics] each `$names)};
.live.msg.units:{[runner;target;err;rows]
  u:$[count rows;(`$rows`instance)!{`status`ok`detail!x} each flip rows`status`ok`detail;(`$())!()];
  .j.j `type`runner`target`error`units!(`units;runner;target;err;u)};
