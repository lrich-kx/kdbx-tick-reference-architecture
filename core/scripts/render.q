// render.q -- renders a resolved stack (stack.json) for one deployment target.
//
//   q core/scripts/render.q -in <dir with stack.json> -target compose|systemd|supervisord|helm -out <dir>
//        [-image I] [-raHome /opt/ra] [-unitPrefix kdbx-tick] [-qBin /opt/kx/bin/q] [-dataDir /data]
//
// This file has NO composition logic and no knowledge of any role: one artifact per instance, built only
// from that instance's row (name svc kind lifecycle port after env cmd expose image ready schedule) plus
// the stack-level `env`. All wiring (ports, hosts, ordering) was decided by the resolver.

a:.Q.opt .z.x;
arg:{[k;d] $[k in key a;first a k;d]};
die:{-2 "render: ",x;exit 1};
inDir:arg[`in;""];outDir:arg[`out;""];target:arg[`target;""];
image:arg[`image;"portal.dl.kx.com/kdbx-q:5.0.20260723-rocky9-r1"];
raHome:arg[`raHome;"/opt/ra"];prefix:arg[`unitPrefix;"kdbx-tick"];
qBin:arg[`qBin;"/opt/kx/bin/q"];dataDir:arg[`dataDir;"/data"];
if[(""~inDir)|(""~outDir)|(""~target);die"usage: -in <dir> -target compose|systemd|supervisord|helm -out <dir>"];

// ---- reading stack.json ------------------------------------------------------------------------------
doc:.j.k raze read0 hsym`$inDir,"/stack.json";
// a list of identically-keyed dicts collapses into a table: turn it back into a list of dicts
rows:{$[98h=type x;{x y}[x]each til count x;99h=type x;enlist x;x]} doc`instances;
g:{[r;k;d] $[(k in key r)&not (::)~v:r k;v;d]};
str:{$[10h=type x;x;-10h=type x;enlist x;0h=type x;"";string x]};
strs:{$[0=count x;();10h=type x;enlist x;str each x]};
// The resolver leaves $RA_HOME symbolic; it becomes -raHome, where the target puts the repo
rh:{ssr[ssr[x;"${RA_HOME}";raHome];"$RA_HOME";raHome]};
svcOf:{ssr[lower x;"_";"-"]};
envd:{$[99h=type x;(string key x)!rh each str each value x;()!()]};

norm:{[r] `name`svc`kind`lc`port`after`env`cmd`expose`image`sched`ready`res`files`user`xports!(
  str r`name; str g[r;`svc;svcOf str r`name]; str g[r;`kind;"q"]; str g[r;`lifecycle;"service"];
  $[(::)~p:g[r;`port;::];0N;null p:"j"$p;0N;p]; strs g[r;`after;()]; envd g[r;`env;()!()];
  rh each strs g[r;`cmd;()]; str g[r;`expose;"internal"]; $[(::)~i:g[r;`image;::];"";str i];
  str g[r;`schedule;"0 0 * * *"]; strs g[r;`ready;()]; g[r;`resources;::];
  rh each strs g[r;`files;()]; str g[r;`user;""]; "J"$strs g[r;`extraPorts;()])};
ins:norm each rows;
ins:ins where not "external"~/:ins@\:`kind;          // externals are not rendered
senv:envd doc`env;                                    // stack-level env (appended settings)
extras:strs g[doc;`extras;()];                        // -extra add-on directories, as absolute host paths
nameToSvc:(ins`name)!ins`svc;
isLc:{[l] ins where l~/:ins`lc};
svcs:isLc "service";jobs:isLc "job";crons:isLc "cron";
// an AFTER entry becomes a dependency only when it is a rendered long-running service
deps:{[r] distinct nameToSvc (r`after) where (r`after) in (svcs`name)};
envOf:{[r] senv,r`env};                               // instance env wins
out:{(`$":",outDir,"/",x) 0: y};
cmdOf:{[r] r`cmd};

// ---- quoting helpers -----------------------------------------------------------------------------------
jq:{.j.j x};                                          // JSON string == valid YAML double-quoted scalar
esc:{[x;chars] raze {$[y in x;"\\",y;enlist y]}[chars] each x};
join:{[sep;l] $[0=count l;"";sep sv l]};

// ---- compose -------------------------------------------------------------------------------------------
dollar:{ssr[x;"$";"$$"]};                             // compose interpolates $; keep literal
// A `files entry is SRC[=DEST][:rw]: a bind mount of SRC at DEST (default: the same path), read-only unless :rw.
mountOf:{[f] rw:f like "*:rw"; f:$[rw;-3_f;f]; i:f?"="; src:i#f; dst:$[i<count f;(i+1)_f;src];
  "      - ",jq src,":",dst,$[rw;"";":ro"]};
// The add-on directories an instance refers to (in its command, env or files), mounted at their own path, so the
// absolute paths the resolver wrote for an out-of-repo component hold in the container too.
extrasOf:{[r] t:" " sv (r`cmd),(value r`env),r`files; extras where {[t;x] 0<count t ss x}[t] each extras};
// `ready (`cmd;"...") is a command run in the container; the q and http forms are not rendered here.
healthOf:{[r] rd:r`ready; $[(2=count rd)&"cmd"~first rd;
  ("    healthcheck:";"      test: [\"CMD-SHELL\", ",(jq dollar last rd),"]";
   "      interval: 2s";"      timeout: 5s";"      retries: 60");()]};
healthy:{[n] any n~/:(svcs`name) where 0<count each healthOf each svcs};
// public: on every interface; loopback: on 127.0.0.1 only, reachable from the host but not the network
portsOf:{[r] ps:(enlist r`port),r`xports; ps:ps where not null ps;
  $[0=count ps;();"public"~r`expose;(enlist "    ports:"),{"      - ",jq (string x),":",string x} each ps;
    "loopback"~r`expose;(enlist "    ports:"),{"      - ",jq "127.0.0.1:",(string x),":",string x} each ps;()]};
composeSvc:{[r;job]
  q:(enlist "q")~r`kind;                              // a `command role is any program, in its own image
  l:enlist "  ",(r`svc),":";
  l,:enlist "    image: ",jq $[count r`image;r`image;image];
  l,:("    init: true";"    restart: ",$[job;"\"no\"";"on-failure"]);
  if[job;l,:("    profiles: [jobs]")];
  if[count r`user;l,:enlist "    user: ",jq dollar r`user];
  if[q;l,:enlist "    working_dir: ",jq raHome];
  if[count r`cmd;l,:enlist "    command: [",(join[", ";jq each dollar each cmdOf r]),"]"];
  e:(enlist["TZ"]!enlist "UTC"),envOf r;
  l,:enlist "    environment:";
  l,:{"      ",(jq x),": ",jq dollar y}'[key e;value e];
  d:distinct (r`after) where (r`after) in svcs`name;  // as deps, by instance name
  if[q|count d;l,:enlist "    depends_on:"];
  if[q;l,:("      prepare:";"        condition: service_completed_successfully")];
  l,:raze {("      ",(nameToSvc x),":";"        condition: ",$[healthy x;"service_healthy";"service_started"])} each d;
  l,:healthOf r;
  l,:portsOf r;
  v:$[q;("      - ${KX_LICENSE_FILE:-${HOME}/.kx/kc.lic}:/run/secrets/kx/kc.lic:ro";
         "      - ${RA_REPO:-.}:",raHome,":ro";
         "      - data:",dataDir);()];
  v,:{"      - ",jq x,":",x,":ro"} each extrasOf r;
  v,:mountOf each r`files;
  if[count v;l,:(enlist "    volumes:"),v];
  l};
// The data directories every container needs before it starts: the values of each row's declared
// `writes vars and PROCESS_LOG_DIR, then the stack's prepare steps. Bare metal does this in the runner;
// in Compose it is a one-shot service that every other service waits for.
prepOps:{[s] o:str s`op; a:rh each strs s`args;
  $[o~"mkdir";"mkdir -p ",join[" ";a]; o~"link";"ln -sfn ",join[" ";a]; o~"rm";"rm -rf ",join[" ";a];
    o~"unlink";"{ [ -L ",a[0]," ] && rm -f ",a[0],"; true; }"; die "unknown prepare op ",o]};
prepCmd:{
  ws:distinct raze {strs g[x;`writes;()]} each rows;
  ds:distinct (rh each senv ws where (ws:ws,enlist "PROCESS_LOG_DIR") in key senv) except enlist "";
  st:$[(::)~p:doc`prepare;();99h=type p;enlist p;p];   // a table iterates as one dict per row
  " && " sv (enlist "mkdir -p ",join[" ";ds]),prepOps each st};
renderCompose:{
  l:("# generated by core/scripts/render.q from stack.json -- do not edit";
     "# repo mounted read-only at ",raHome,"; set RA_REPO (default .) and KX_LICENSE_FILE";
     "name: ",prefix;"";"services:");
  l,:("  prepare:";"    image: ",jq image;"    restart: \"no\"";
      "    entrypoint: [\"/bin/sh\", \"-c\"]";"    command: [",(jq dollar prepCmd[]),"]";
      "    volumes:";"      - data:",dataDir);
  l,:raze composeSvc[;0b] each svcs;
  if[count jobs;l,:enlist "  # one-shot jobs: run with  docker compose --profile jobs run --rm <name>"];
  l,:raze composeSvc[;1b] each jobs;
  if[count crons;l,:{"  # cron (not rendered; no scheduler in compose): ",x[`name],"  schedule ",x[`sched]} each crons];
  l,:("";"volumes:";"  data: {}");
  out["compose.yaml";l]};

// ---- systemd -------------------------------------------------------------------------------------------
unitName:{prefix,"-",x,".service"};
sdq:{[t] t:ssr[ssr[t;"%";"%%"];"$";"$$"];                       // specifiers and env expansion
  $[(0=count t)|any t in " \t\"'\\;";"\"",(esc[t;"\"\\"]),"\"";t]};
sdEnv:{"Environment=\"",(esc[x,"=",ssr[y;"%";"%%"];"\"\\"]),"\""};
execStart:{[r] c:cmdOf r;
  c:$[(c 0)~enlist"q";enlist[qBin],1_c;"/"=first c 0;c;enlist["/usr/bin/env"],c];
  "ExecStart=",join[" ";sdq each c]};
unit:{[r;oneshot]
  d:unitName each deps r;
  l:enlist "[Unit]";
  l,:enlist "Description=",(r`name)," (",prefix,")";
  if[count d;l,:("After=",join[" ";d];"Wants=",join[" ";d])];
  if[not oneshot;l,:enlist "PartOf=",prefix,".target"];
  l,:("";"[Service]";$[oneshot;"Type=oneshot";"Type=simple"];"WorkingDirectory=",raHome);
  e:envOf r;
  l,:sdEnv'[key e;value e];
  l,:(execStart r;$[oneshot;"RemainAfterExit=no";"Restart=on-failure"]);
  l};
renderSystemd:{
  {out[unitName x`svc;unit[x;0b]]} each svcs;
  {out[unitName x`svc;enlist["# job: start explicitly with systemctl start ",unitName x`svc],unit[x;1b]]} each jobs;
  // cron schedules are not mapped to timers: the unit is a plain oneshot, scheduling is left to the operator
  {out[unitName x`svc;enlist["# cron schedule ",x[`sched]," is not rendered (no OnCalendar mapping); trigger with a timer or cron"],unit[x;1b]]} each crons;
  w:unitName each svcs`svc;
  out[prefix,".target";("[Unit]";"Description=",prefix," stack";"Wants=",join[" ";w];"";"[Install]";"WantedBy=multi-user.target")]};

// ---- supervisord ---------------------------------------------------------------------------------------
spq:{[t] t:ssr[t;"%";"%%"];$[(0=count t)|any t in " \t\"'\\;$&|<>()*?";"'",(ssr[t;"'";"'\"'\"'"]),"'";t]};
spEnv:{"\"",(esc[ssr[y;"%";"%%"];"\"\\"]),"\""};
renderSuper:{
  l:("; generated by core/scripts/render.q from stack.json -- do not edit";
     "[supervisord]";"logfile=/var/log/",prefix,"-supervisord.log";"pidfile=/var/run/",prefix,"-supervisord.pid";"";
     "[unix_http_server]";"file=/var/run/",prefix,"-supervisor.sock";"";
     "[rpcinterface:supervisor]";"supervisor.rpcinterface_factory=supervisor.rpcinterface:make_main_rpcinterface";"";
     "[supervisorctl]";"serverurl=unix:///var/run/",prefix,"-supervisor.sock";"";
     "[group:",prefix,"]";"programs=",join[",";svcs`svc];"");
  l,:raze {[i;r] e:envOf r;
     ("[program:",(r`svc),"]";"command=",join[" ";spq each $[(c:cmdOf r)[0]~enlist"q";enlist[qBin],1_c;c]];"directory=",raHome;
      "environment=",join[",";(key e),'"=",'value[e]spEnv'value e];
      "priority=",string 100+i;"autostart=true";"redirect_stderr=true";"autorestart=unexpected";"stopasgroup=true";"killasgroup=true";"")}'[til count svcs;svcs];
  l,:{"; job ",x[`name]," (lifecycle ",x[`lc],") not rendered: supervisord has no one-shot or scheduled unit"} each jobs,crons;
  out[prefix,".conf";l]};

// ---- helm ----------------------------------------------------------------------------------------------
// The chart is generic (render/helm); what it gets is values.json: the stack's rows with paths relocated to
// -raHome, the stack env, the image, and the same prepare command Compose runs (the chart runs it as a Job).
symk:{(`$key x)!value x};                             // .j.j needs symbol keys
helmRow:{[r] if[`cmd in key r;r[`cmd]:rh each strs r`cmd]; if[`env in key r;r[`env]:symk envd r`env]; r};
// A cluster cannot mount this host, so an instance's `files (and the -extra directories it refers to) are baked
// into an image of its own: its image plus each SRC copied to DEST, the add-on directories and :rw entries owned
// by its `user (so it can read what it ships, credentials included). The renderer
// writes each image's Dockerfile and images/build.sh, which builds them all with named build contexts; the
// instance's row then names that image.
imgBuilds:();
imgOf:{[n]
  fs:n`files; xs:extrasOf n;
  if[("external"~n`kind)|0=(count fs)+count xs;:""];
  d:outDir,"/images/",n`svc; system "mkdir -p ",d;
  own:$[count n`user;" --chown=",n`user;""];
  c:(); l:enlist "FROM ",$[count n`image;n`image;image];
  k:0; while[k<count xs; c,:enlist "x",(string k),"=",xs k; l,:enlist "COPY",own," --from=x",(string k)," / ",(xs k),"/"; k+:1];
  k:0; while[k<count fs;
    f:fs k; rw:f like "*:rw"; f:$[rw;-3_f;f]; i:f?"="; src:i#f; dst:$[i<count f;(i+1)_f;src];
    t:type key hsym `$src; nm:"f",string k;
    if[not t in -11 11h;die "files: ",src," not found (",(n`name),")"];
    $[t=-11h;
      [pp:"/" vs src; c,:enlist nm,"=","/" sv -1_pp; l,:enlist "COPY",$[rw;own;"" ]," --from=",nm," ",(last pp)," ",dst];
      [c,:enlist nm,"=",src; l,:enlist "COPY",$[rw;own;""]," --from=",nm," / ",dst,"/"]];
    k+:1];
  (hsym `$d,"/Dockerfile") 0: l;
  tag:prefix,"-",(n`svc),":addon";
  imgBuilds,:enlist "docker buildx build --load -q -t ",tag," ",(" " sv {"--build-context ",x} each c)," ",d;
  tag};
renderHelm:{
  rs:{[r;n] t:imgOf n; if[count t;r[`image]:t]; helmRow r}'[rows;norm each rows];
  v:`image`raHome`dataDir`env`prepareCmd`instances!(image;raHome;dataDir;symk senv;prepCmd[];rs);
  out["values.json";enlist .j.j v];
  if[count imgBuilds;out["images/build.sh";("#!/bin/sh";"# generated by core/scripts/render.q: the images that carry an instance's files";"set -e"),imgBuilds];
    -1 "helm: ",(string count imgBuilds)," instance image(s) to build first: sh ",outDir,"/images/build.sh"];
  f:$[10h=type .z.f;.z.f;string .z.f];chart:$[any f="/";(last where f="/")#f;"."],"/render/helm";
  -1 "helm: chart is ",chart;
  -1 "  helm install ",prefix," ",chart," -f ",outDir,"/values.json"};

// ---- dispatch ------------------------------------------------------------------------------------------
system "mkdir -p ",outDir;
fn:(`compose`systemd`supervisord`helm!(renderCompose;renderSystemd;renderSuper;renderHelm)) `$target;
if[null fn;die "unknown target ",target];
fn[];
-1 "rendered ",target," (",(string count svcs)," services, ",(string count jobs)," jobs, ",(string count crons)," cron) -> ",outDir;
exit 0;
