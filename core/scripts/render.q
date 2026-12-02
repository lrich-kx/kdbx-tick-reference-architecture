// render.q -- renders a resolved stack (stack.json) for Compose, Helm, systemd or supervisord. Compose and Helm
// take a stack resolved with -hostMode service, systemd and supervisord one resolved with -hostMode local. The
// bash runner (stack.sh) needs no renderer: it reads stack.tsv, which the resolver writes from the same table.
//
//   q core/scripts/render.q -in <dir with stack.json> -target compose|helm|systemd|supervisord -out <dir>
//        [-image I] [-raHome /opt/ra] [-project kdbx-tick] [-filesInImage 1] [-readyTimeout 300]
//
// -project names the Compose project, the Helm release, and the systemd target and supervisord programs' prefix.
// -image is the image of every instance that names none: by default the RA's own targets of
// core/scripts/render/docker/Dockerfile, kdbx-ra:dev on Compose (the repo is mounted) and kdbx-ra:app on Helm (the
// repo is in the image). The base image tags live in that Dockerfile only. systemd and supervisord use no image.
// No composition logic and no knowledge of any role: one service per instance, built only from that instance's
// row of the resolved stack plus the stack-level `env`. All wiring (ports, hosts, ordering) is the resolver's.

a:.Q.opt .z.x;
arg:{[k;d] $[k in key a;first a k;d]};
die:{-2 "render: ",x;exit 1};
inDir:arg[`in;""];outDir:arg[`out;""];target:arg[`target;""];
if[`unitPrefix in key a;die"-unitPrefix is now -project (the Compose project and the Helm release name)"];
if[`dataDir in key a;die"-dataDir is gone: each shared directory is its own volume, mounted at its setting's path (resolve.q -hostMode service puts them under /data)"];
image:arg[`image;$[target~"helm";"kdbx-ra:app";"kdbx-ra:dev"]];
raHome:arg[`raHome;"/opt/ra"];prefix:arg[`project;"kdbx-tick"];
inImage:"1"~arg[`filesInImage;"0"];
// systemd, supervisord: seconds each dependent waits for an upstream's readiness before it fails (ADDONS.md, Readiness)
readyTimeout:arg[`readyTimeout;"300"];
if[not all readyTimeout in .Q.n; die"-readyTimeout must be a whole number of seconds (got ",readyTimeout,")"];                   // helm: -image already holds the add-on files (ADDONS.md)
if[(""~inDir)|(""~outDir)|not target in ("compose";"helm";"systemd";"supervisord");die"usage: -in <dir> -target compose|helm|systemd|supervisord -out <dir>"];

// ---- reading stack.json ------------------------------------------------------------------------------
doc:.j.k raze read0 hsym`$inDir,"/stack.json";
// a list of identically-keyed dicts collapses into a table: turn it back into a list of dicts
rows:{$[98h=type x;{x y}[x]each til count x;99h=type x;enlist x;x]} doc`instances;
g:{[r;k;d] $[(k in key r)&not (::)~v:r k;v;d]};
str:{$[10h=type x;x;-10h=type x;enlist x;0h=type x;"";string x]};
strs:{$[0=count x;();10h=type x;enlist x;str each x]};
// The resolver leaves $RA_HOME symbolic; it becomes -raHome, where the target puts the repo
// systemd keeps $RA_HOME literal: its environment files, which install.sh writes on the target, name the repo there
rh:{$[target in ("systemd";"supervisord");x;ssr[ssr[x;"${RA_HOME}";raHome];"$RA_HOME";raHome]]};
envd:{$[99h=type x;(string key x)!rh each str each value x;()!()]};
senv:envd doc`env;                                    // the stack's settings, as stack.env holds them
if[(target in ("compose";"helm"))&not "service"~str g[doc;`hostMode;""];
  die"stack.json was resolved for one host (-hostMode ",(str g[doc;`hostMode;"?"]),"): resolve it with -hostMode service, which names each instance's service and puts its state in the data volume"];
if[(target in ("systemd";"supervisord"))&not "local"~str g[doc;`hostMode;""];
  die"systemd and supervisord run on one host: resolve the stack with -hostMode local (got ",(str g[doc;`hostMode;"?"]),")"];

// ---- shared directories: one volume each --------------------------------------------------------------
// Each directory an instance writes or reads (its `writes and `reads settings, by value) is a volume, named after
// the first setting that names it (HDB_DIR -> hdb, TPLOG_DIR -> tplog) and mounted at its path in every instance
// that uses it: read-write in a writer, read-only in a reader.
volName:{[s] n:ssr[lower s;"_";"-"]; $[n like "*-dir";-4_n;n]};
dirsOf:{[r] w:strs g[r;`writes;()]; rd:strs g[r;`reads;()];
  f:{[rw;s] $[count p:senv s;enlist `setting`path`rw!(s;p;rw);()]};
  raze (f[1b] each w),f[0b] each rd};
allDirs:$[count a:raze dirsOf each rows;a;([] setting:();path:();rw:`boolean$())];
vpaths:distinct allDirs`path;
vnames:{[p] volName first exec setting from allDirs where path~\:p} each vpaths;
if[count b:where 1<count each group vnames; die"two shared directories would share the volume name ",(vnames first b),": give one of their settings another name"];
vol:vpaths!vnames;                                    // a shared directory's path -> its volume's name
// an instance's volumes: (volume; mount path; read-write), each path once, read-write if it writes it
volsOfRow:{[r] d:dirsOf r; if[0=count d;:()]; p:distinct d`path;
  {[d;p] `volume`path`rw!(vol p;p;any exec rw from d where path~\:p)}[d] each p};
// An instance's environment: the stack settings it reads (its `settings, from the @env in its files), then its
// own env (RA_EXT_*, its role's and extensions' env), which wins. No other setting reaches its container.
envOf:{[r] s:strs g[r;`settings;()]; s:s where s in key senv; (s!senv s),envd g[r;`env;()!()]};
norm:{[r] `name`svc`port`after`env`cmd`expose`ready`mounts`image`vols`resources!(
  str r`name; str g[r;`svc;ssr[lower str r`name;"_";"-"]]; $[(::)~p:g[r;`port;::];0N;"j"$p]; strs g[r;`after;()]; envOf r;
  rh each strs g[r;`cmd;()]; str g[r;`expose;"internal"]; strs g[r;`ready;()]; rh each strs g[r;`mounts;()]; str g[r;`image;image];   // an instance's own image, else -image
  volsOfRow r; $[99h=type x:g[r;`resources;()!()];x;()!()])};
svcs:norm each rows;
extras:strs g[doc;`extras;()];                        // -extra add-on directories, as absolute host paths
nameToSvc:(svcs`name)!svcs`svc;
out:{(`$":",outDir,"/",x) 0: y};
jq:{.j.j x};                                          // JSON string == valid YAML double-quoted scalar
// A `mounts entry is SRC[=DEST][:rw] -> (SRC;DEST;rw), DEST defaulting to SRC
mnt:{[f] rw:f like "*:rw"; f:$[rw;-3_f;f]; i:f?"="; (i#f;$[i<count f;(i+1)_f;i#f];rw)};
// The add-on directories an instance refers to (in its command, env, mounts or readiness check), mounted at their
// own path, so the absolute paths the resolver wrote for an out-of-repo component hold in the container too.
extrasOf:{[r] t:" " sv (r`cmd),(value r`env),(r`mounts),r`ready; extras where {[t;x] 0<count t ss x}[t] each extras};

// ---- compose -------------------------------------------------------------------------------------------
dollar:{ssr[x;"$";"$$"]};                             // compose interpolates $; keep literal
// `ready (`cmd;"...") is a command run in the container; (`q;expr) runs core/scripts/ready.q against the instance's
// own port, as the bash runner and Helm do; (`http;path) GETs the path on its own port with curl, which the KDB-X
// images carry, as the bash runner does (Helm: an httpGet probe).
// The readiness check in one form every target reads: (`cmd;line), (`q;expr) or (`http;path), or () for none.
// Anything else is no check, as before; the resolver has already checked the form.
readyOf:{[r] rd:r`ready; $[2<>count rd;();`cmd~k:`$first rd;(`cmd;last rd);`q~k;(`q;last rd);`http~k;(`http;last rd);()]};
healthOf:{[r] k:readyOf r; t:$[0=count k;();`cmd~first k;("CMD-SHELL";last k);
    (`q~first k)&not null r`port;("CMD";(),"q";raHome,"/core/scripts/ready.q";"-port";string r`port;"-expr";last k;"-q");
    (`http~first k)&not null r`port;("CMD";"curl";"-sf";"-o";"/dev/null";"--max-time";(),"5";"http://127.0.0.1:",(string r`port),last k);()];
  $[count t;("    healthcheck:";"      test: [",(", " sv jq each dollar each t),"]";
   "      interval: 2s";"      timeout: 5s";"      retries: 60");()]};
healthy:{[n] 0<count healthOf svcs (svcs`name)?n};
// public: on every interface; loopback: on 127.0.0.1 only, reachable from the host but not the network
portsOf:{[r] p:string r`port; $[null r`port;();"public"~r`expose;("    ports:";"      - ",jq p,":",p);
  "loopback"~r`expose;("    ports:";"      - ",jq "127.0.0.1:",p,":",p);()]};
// `resources, in Kubernetes' terms, as Compose's: limits under deploy.resources.limits (cpus, memory), requests
// under reservations, and a GPU (nvidia.com/gpu) as a device reservation, as kdbx-docker's GPU examples request one.
// cpu: "500m" -> "0.5"; memory: Ki/Mi/Gi/Ti -> k/m/g/t (Docker's units are binary too). Other keys are refused.
cpus:{[v] v:str v; $[v like "*m";string 0.001*"J"$-1_v;v]};
mem:{[v] v:str v; u:("Ki";"Mi";"Gi";"Ti")!("k";"m";"g";"t"); s:-2#v; $[s in key u;(-2_v),u s;v]};
deployOf:{[r] rs:r`resources; if[0=count rs;:()];
  one:{[nm;k;d] if[0=count d;:()]; d:$[99h=type d;d;()!()];
    if[count b:(key d) except `cpu`memory,`$"nvidia.com/gpu";
      die"compose: ",nm,"'s resources name ",(string first b),", which Compose has no equivalent of; use cpu, memory or nvidia.com/gpu"];
    l:$[`cpu in key d;enlist "          cpus: ",jq cpus d`cpu;()],$[`memory in key d;enlist "          memory: ",jq mem d`memory;()];
    $[count l;(enlist "        ",k,":"),l;()]}[r`name];
  lim:$[`limits in key rs;rs`limits;()!()]; req:$[`requests in key rs;rs`requests;()!()];
  gpu:{[d] g:`$"nvidia.com/gpu"; $[(99h=type d)&g in key d;"j"$d g;0]} each (lim;req);
  rv:one["reservations";req];
  if[g:max gpu; rv:$[count rv;rv;enlist "        reservations:"],("          devices:";"            - driver: nvidia";
      "              count: ",string g;"              capabilities: [\"gpu\"]")];
  b:one["limits";lim],rv; $[count b;("    deploy:";"      resources:"),b;()]};
composeSvc:{[r]
  l:("  ",(r`svc),":";"    image: ",jq r`image;"    init: true";"    restart: on-failure";"    working_dir: ",jq raHome);
  if[count r`cmd;l,:enlist "    command: [",(", " sv jq each dollar each r`cmd),"]"];
  e:(enlist["TZ"]!enlist "UTC"),r`env;
  l,:(enlist "    environment:"),{"      ",(jq x),": ",jq dollar y}'[key e;value e];
  dp:raze {("      ",(nameToSvc x),":";"        condition: ",$[healthy x;"service_healthy";"service_started"])} each distinct r`after;
  if[count r`vols; dp,:("      ",initSvc,":";"        condition: service_completed_successfully")];   // its volumes are kx's
  if[count dp; l,:(enlist "    depends_on:"),dp];
  l,:healthOf[r],portsOf[r],deployOf r;
  // the licence directory at the images' QLIC, as kdbx-docker mounts it: q finds kc.lic, else k4.lic, there
  v:("${QLIC:-${HOME}/.kx}:/run/secrets/kx:ro";"${RA_REPO:-.}:",raHome,":ro");
  v,:{jq x[`volume],":",x[`path],$[x`rw;"";":ro"]} each r`vols;  // its shared directories: read-only in a reader
  v,:{jq x,":",x,":ro"} each extrasOf r;
  v,:{jq x[0],":",x[1],$[x 2;"";":ro"]} each mnt each r`mounts;
  l,(enlist "    volumes:"),"      - ",/:v};
// A new named volume at a path the image lacks comes up root-owned, which q (kx, uid 10001) cannot write. This
// one-shot service makes every volume kx's before an instance that uses one starts; processes still create
// their own subdirectories.
initSvc:"ra-volumes";
if[any initSvc~/:svcs`svc; die"an instance's service is named ",initSvc,", which the volume-ownership service needs; rename the role"];
composeInit:{
  if[0=count vpaths;:()];
  l:("  ",initSvc,":";"    image: ",jq image;"    user: \"0:0\"";"    restart: \"no\"";
    "    command: [",(", " sv jq each ("sh";"-c";"chown 10001:10001 ",(" " sv vpaths))),"]";"    volumes:");
  l,{"      - ",jq (vol x),":",x} each vpaths};
renderCompose:{
  l:("# generated by core/scripts/render.q from stack.json -- do not edit";
     "# repo mounted read-only at ",raHome,"; set RA_REPO (default .) and QLIC, the licence directory (default ~/.kx)";
     "name: ",prefix;"";"services:"),composeInit[],(raze composeSvc each svcs),enlist "";
  l,:$[count vpaths;(enlist "volumes:"),{"  ",x,": {}"} each distinct value vol;enlist "volumes: {}"];
  out["compose.yaml";l]};

// ---- helm ----------------------------------------------------------------------------------------------
// The chart is generic (render/helm); what it gets is values.json: the stack's rows with $RA_HOME relocated, the
// stack's settings, the image, and the ConfigMaps. The image carries the repo; an instance's own files reach its pod as
// ConfigMaps at the paths the contract names: each -extra directory it refers to, at its own path, and each
// `mounts SRC[=DEST] at DEST, read-only. One ConfigMap per source, shared, each file a binaryData key. A source
// over a ConfigMap's 1 MB is refused: build an image FROM the app image instead (ADDONS.md).
symk:{(`$key x)!value x};                             // .j.j needs symbol keys
tree:{[p] k:key hsym `$p; $[-11h=type k;enlist p;raze .z.s each (p,"/"),/:string k where not (string k) like ".*"]};
cms:(); cmOf:(`$())!();
cm:{[r;src]
  if[(`$src) in key cmOf;:cmOf`$src];
  t:type key hsym `$src; if[not t in -11 11h;die "helm: ",(r`name),": ",src," not found"];
  fs:$[t=-11h;enlist src;tree src]; b:{"c"$read1 hsym `$x} each fs;
  if[1000000<sum count each b;die "helm: ",(r`name),": ",src," is over a ConfigMap's 1 MB; build an image FROM the app image (ADDONS.md)"];
  k:"f",/:string til count fs; n:"files-",string count cms;
  cms,:enlist `name`binaryData!(n;(`$k)!.Q.btoa each b);
  cmOf[`$src]:`name`items`file!(n;{`key`path!(x;y)}'[k;$[t=-11h;enlist last "/" vs src;(1+count src)_/:fs]];t=-11h); cmOf`$src};
// An instance's (SRC;DEST) sources: its -extra directories at their own paths, then its mounts, leaving out in-repo
// sources (the image has them) and a same-path mount inside a directory already mounted
srcsOf:{[r] x:{(x;x)} each extrasOf r; m:{2#mnt x} each r`mounts;
  m:m where not {[x;m] (m[0]~m 1)&any (m 0) like/: (x[;0]),\:"/*"}[x] each m;
  f:x,m; f where not (f[;0]) like raHome,"/*"};
volsOf:{[r] f:srcsOf r; {[r;i;f] c:cm[r;f 0]; v:`name`configMap`mountPath`items!("f",string i;c`name;f 1;c`items);
  $[c`file;v,enlist[`subPath]!enlist c[`items;0;`path];v]}[r]'[til count f;f]};
renderHelm:{
  // each value once: the stack's settings in `env, each instance's own env in its row, and the names of the
  // settings it reads in its `settings, which the chart looks up (render/helm/templates/_helpers.tpl). A row
  // carries only what the chart reads; cmd and env are already relocated to -raHome, and svc is always set.
  rs:{[r;n] o:((`name`svc`port`expose`after`settings`ready`resources`image) inter key r)#r;
    o[`cmd]:n`cmd; o[`env]:symk envd g[r;`env;()!()]; if[count v:$[inImage;();volsOf n];o[`files]:v];
    // its shared directories, and whether it writes one (the chart's Recreate: never two writers at once)
    if[count n`vols; o[`dirs]:{`volume`path`readOnly!(x`volume;x`path;not x`rw)} each n`vols; o[`writer]:any n[`vols]`rw];
    o}'[rows;svcs];
  // The pods share node-local volumes, so the chart keeps a release on one node; the stack's placements (gpu's
  // GPU node) are merged into one nodeSelector that every pod gets. Two that want different nodes are refused.
  ns:raze {[r] p:g[r;`placement;()!()]; $[(99h=type p)&`nodeSelector in key p;enlist p`nodeSelector;()]} each rows;
  ns:{[a;b] k:(key b) inter key a; c:k where not (a k)~'b k;
    if[count c; die"helm: the stack's placements disagree on ",(string first c),": its pods share one node, so they need one placement"];
    a,b}/[(`symbol$())!();ns];
  vm:(`$distinct value vol)!(count distinct value vol)#enlist (`symbol$())!();
  out["values.json";enlist .j.j `image`raHome`env`configMaps`volumes`nodeSelector`instances!(image;raHome;symk senv;cms;vm;ns;rs)];
  f:string .z.f; -1 "helm: helm install ",prefix," ",($[any f="/";(last where f="/")#f;"."]),"/render/helm -f ",outDir,"/values.json"};

// ---- systemd -------------------------------------------------------------------------------------------
// One service unit per instance, a ready unit that waits for every instance's readiness, and a target that wants
// them all. Nothing in a unit is a path from this machine: $RA_HOME, QBIN and the instance's settings are in the
// environment files install.sh writes on the target (under /etc/<project>/), and the account, the working
// directory and the sandbox paths are in a drop-in per unit that install.sh writes too (ADDONS.md, Renderers).
// A dependent waits for each upstream's readiness (wait-ready.sh) before its own q starts.
// systemd's quoting: an argument in double quotes, \ and " escaped, % doubled (a specifier); $ is left for
// systemd's ${VAR} expansion, from the environment files.
sdq:{"\"",ssr[ssr[ssr[x;"\\";"\\\\"];"\"";"\\\""];"%";"%%"],"\""};
sdTok:{ssr[x;"$RA_HOME";"${RA_HOME}"]};
sdHdr:"# generated by core/scripts/render.q from stack.json -- do not edit";
// The instance's command line: its q is QBIN, its paths are $RA_HOME (both from the environment)
execOf:{[r] c:@[r`cmd;0;{$[x~enlist "q";"${QBIN}";x]}]; " " sv sdq each sdTok each c};
byName:(svcs`name)!svcs;
// the readiness check of an upstream as wait-ready.sh's arguments (kind value port), or () for none and no port
waitArgs:{[u] k:readyOf u; p:$[null u`port;"";string u`port];
  $[count k;(string k 0;k 1;p);not null u`port;("none";"";p);()]};
waitLine:{[a] "/bin/sh ${RA_HOME}/core/scripts/render/wait-ready.sh ",(" " sv sdq each a,enlist readyTimeout)};
// the lines that wait for each of a list of instances, by name (none for an instance with no check and no port)
waitsOf:{[names] raze {[u] a:waitArgs byName u; $[count a;enlist waitLine a;()]} each names};
// systemd's start timeout for a unit that runs n waits in turn: each may take the whole readiness timeout
startTimeout:{[n] "TimeoutStartSec=",string 60+n*"J"$readyTimeout};
// install.sh, beside the rendered files: it is shared by the systemd and supervisord targets
copyInstall:{[] f:string .z.f; d:$[any f="/";(last where f="/")#f;"."];
  system "cp ",d,"/render/systemd/install.sh ",outDir,"/install.sh"};
gpuKey:`$"nvidia.com/gpu";
// `resources as systemd limits: cpu (500m -> 50%) to CPUQuota, memory to MemoryMax. A GPU and requests are refused:
// systemd has no GPU, and no request to set a unit's limit from.
sdMem:{[v] v:str v; u:("Ki";"Mi";"Gi";"Ti")!("K";"M";"G";"T"); s:-2#v; $[s in key u;(-2_v),u s;v]};
sdCpu:{[v] v:str v; p:$[v like "*m";100*0.001*"F"$-1_v;100*"F"$v]; if[null p;die"systemd: cpu ",v," is not a number of cores or millicores"]; string["j"$p],"%"};
// a list of lines, where an element is a line or a list of lines (an empty list adds nothing)
flat:{raze {$[10h=type x;enlist x;x]} each x};
resOf:{[r] rs:r`resources; if[0=count rs;:()];
  if[`requests in key rs; die"systemd: ",r[`name],"'s resources name requests, which a unit has no equivalent of; set limits"];
  lim:$[`limits in key rs;rs`limits;()!()];
  if[gpuKey in key lim; die"systemd: ",r[`name],"'s resources ask for a GPU (nvidia.com/gpu), which a unit cannot provide: render it for Compose or Helm"];
  if[count b:(key lim) except `cpu`memory; die"systemd: ",r[`name],"'s resources name ",(string first b),", which a unit has no equivalent of; use cpu or memory"];
  l:$[`cpu in key lim;enlist "CPUQuota=",sdCpu lim`cpu;()],$[`memory in key lim;enlist "MemoryMax=",sdMem lim`memory;()];
  l};
// The units. Paths here are $RA_HOME (environment), never this machine's.
unitOf:{[r]
  ups:{prefix,"-",x[`svc],".service"} each byName each r`after;
  waits:("ExecStartPre=",) each waitsOf r`after;
  mounts:$[count r`mounts;enlist "# mounts are n/a on this target: every file is on the host";()];
  flat (sdHdr;
   "[Unit]";"Description=",prefix," ",r`name;
   // stopping or restarting the target stops or restarts every instance; an upstream's stop still leaves its dependents
   "PartOf=",prefix,".target";
   $[count ups;"Wants=",(" " sv ups);()];$[count ups;"After=",(" " sv ups);()];
   "";"[Service]";"Type=simple";
   "EnvironmentFile=/etc/",prefix,"/",prefix,".env";
   "EnvironmentFile=/etc/",prefix,"/",r[`svc],".env";
   waits;$[count waits;enlist startTimeout count waits;()];"ExecStart=",execOf r;
   "Restart=on-failure";"RestartSec=5";
   resOf r;
   mounts)};
// The environment of one instance: the stack's settings it reads and its own env, in KEY=value lines
// The service manager keeps each instance's output (the journal on systemd, a rotated file per program on
// supervisord), as a container runtime does: console only, no log files under PROCESS_LOG_DIR (.comp.serviceDefaults)
// Each value is single-quoted: systemd's EnvironmentFile= strips the quotes, and supervisord's program shell, which
// sources the file, takes the value whole (unquoted, RA_EXT_GW=a b would set nothing and run b). A value with a single
// quote in it cannot be written either way, so it is refused.
envFileOf:{[r] e:(enlist["TZ"]!enlist "UTC"),r`env; e,:("LOG_STDOUT";"LOG_FILE")!("1";"0");
  if[count b:where {"'" in x} each value e; die target,": ",(r`name),"'s setting ",(str first key[e] b)," has a single quote, which an environment file cannot carry"];
  {str[x],"='",y,"'"}'[key e;value e]};
// its shared directories, as the sandbox install.sh writes into a drop-in: rw or ro, then the path ($RA_HOME)
pathsOf:{[r] {$[x`rw;"rw ";"ro "],x`path} each r`vols};
// the instances in start order (an upstream before what waits on it), one per line: install.sh reads it to start
// the instances a new render adds and to stop the ones it drops, last started first
orderOf:{[] flat (sdHdr;(svcs`svc)@iasc startLevel each svcs`name)};
renderSystemd:{
  if[0=count svcs;die"systemd: the stack has no instances"];
  out[prefix,".order";orderOf[]];
  svcNames:{x,".service"} each prefix,/:"-",/:svcs`svc;
  // the target: wants the ready unit, which wants the services, so the target is up only when the stack is usable
  out[prefix,".target";flat (sdHdr;"[Unit]";"Description=",prefix," stack";
     "Wants=",(" " sv enlist[prefix,"-ready.service"],svcNames);"After=",prefix,"-ready.service";"";"[Install]";"WantedBy=multi-user.target")];
  // the ready unit: a oneshot that waits for each instance's readiness, after all the services start
  rdy:waitsOf svcs`name;
  out[prefix,"-ready.service";flat (sdHdr;"[Unit]";"Description=",prefix," stack is ready";"PartOf=",prefix,".target";
     "After=",(" " sv svcNames);"Wants=",(" " sv svcNames);"";"[Service]";"Type=oneshot";"RemainAfterExit=yes";
     "EnvironmentFile=/etc/",prefix,"/",prefix,".env";
     startTimeout count rdy;
     "ExecStart=",/:rdy)];
  {[r] n:prefix,"-",r`svc;
    out[n,".service";unitOf r];
    out[n,".env";envFileOf r];
    out[n,".paths";flat (sdHdr;pathsOf r)]}'[svcs];
  copyInstall[];
  };

// ---- supervisord ---------------------------------------------------------------------------------------------
// One config file: a program per instance. There is deliberately no [group:] (supervisor restarts every program of a group when
// any of them changes, so a scale or a one-instance change would restart the whole stack). A program is a shell that loads the
// environment files (install.sh writes them on the target), waits for each upstream's readiness, then replaces itself
// with q, so the process supervisord tracks is q. A program's priority is its level in the start order (no upstream
// is 10, one that waits on a level-0 instance is 20, and so on). Each instance logs to a file under /var/log/<project>,
// with a size limit and rotation. Supervisord has no sandboxing and no resource limits, so the shared directories and
// any cpu or memory are written as comments: the file says what it does not enforce.
// Quoting is the systemd target's double-quoted argument (% doubled, which supervisord reads as its own escape too),
// inside the single quotes of the program's command, which supervisord splits with shell rules.
startLevel:{[n] u:(byName n)`after; $[0=count u;0;1+max startLevel each u]};
supRes:{[r] rs:r`resources; if[0=count rs;:()];
  b:raze {[rs;k] $[(k in key rs)&99h=type v:rs k;key v;()]}[rs] each `limits`requests;
  if[gpuKey in b; die"supervisord: ",(r`name),"'s resources ask for a GPU (nvidia.com/gpu), which supervisord cannot provide: render it for Compose or Helm"];
  if[count x:b except `cpu`memory;
    die"supervisord: ",(r`name),"'s resources name ",(string first x),", which supervisord has no equivalent of; use cpu or memory"];
  $[count b;enlist "; resources, not enforced here (supervisord has no limits): ",", " sv string b;()]};
supWaits:{[r] waitsOf r`after};
supCmd:{[r] s:"set -a; . /etc/",prefix,"/",prefix,".env; . /etc/",prefix,"/",r[`svc],".env; set +a; cd \"${RA_HOME}\"";
  s,:raze (" && ",) each (supWaits r),enlist "exec ",execOf r;
  if["'" in s;die"supervisord: ",(r`name),": an argument has a single quote, which the program's command cannot carry"];
  "/bin/sh -c '",s,"'"};
renderSupervisord:{
  if[0=count svcs;die"supervisord: the stack has no instances"];
  out[prefix,".order";orderOf[]];
  progs:{[r] flat (enlist "[program:",prefix,"-",r[`svc],"]";
      "command=",supCmd r;
      "priority=",string 10*1+startLevel r`name;
      "autostart=true";"autorestart=unexpected";   // as systemd's on-failure: a clean exit stays down
      "stdout_logfile=/var/log/",prefix,"/",r[`svc],".log";
      "stdout_logfile_maxbytes=10MB";"stdout_logfile_backups=5";"redirect_stderr=true";
      supRes r;
      $[count r`mounts;enlist "; mounts are n/a on this target: every file is on the host";()];
      $[count v:pathsOf r;enlist "; shared directories, not enforced here: ",(", " sv v);()];
      "")}'[svcs];
  out[prefix,".conf";flat (enlist sdHdr;raze progs)];
  // the same environment and shared-directory files as systemd: install.sh writes them on the target
  {[r] n:prefix,"-",r`svc; out[n,".env";envFileOf r]; out[n,".paths";flat (sdHdr;pathsOf r)]}'[svcs];
  copyInstall[];
  };

// ---- units.json -----------------------------------------------------------------------------------------------
// Every target also writes units.json: what this renderer made of each instance and of each shared directory, so a
// reader (the Stack Visualizer's deployment view) places an instance in its unit without knowing the naming rules.
//   target, project; units: one per instance, in stack.json's order: instance, unit (the Compose service, the Helm
//   Deployment, the systemd unit file, the supervisord program), kind (service, Deployment, unit, program), group
//   (the Compose project, the Helm release, the systemd target, none on supervisord, which has no [group:]), image
//   (Compose and Helm), ports (published to the host on Compose, the Service's on Helm, the instance's own on
//   systemd and supervisord), expose, serviceType (Helm, with a port), replicas (Helm);
//   volumes: one per shared directory: name, setting, path, kind (named, pvc, host), writers, readers, and on Helm
//   claim, accessMode, storageClass, size (the chart's defaults from render/helm/values.yaml; values.json sets none).
// Helm's chart renders no Ingress, so there is no `ingress` key.
chartDefault:{[k] f:string .z.f; f:($[any f="/";(last where f="/")#f;"."]),"/render/helm/values.yaml"; if[()~key hsym `$f;:""];
  l:read0 hsym `$f; m:l where l like k,":*"; if[0=count m;:""];
  v:trim first "#" vs trim (1+(first m)?":")_first m; ssr[v;"\"";""]};
unitOfRow:{[r]
  p:$[null r`port;"j"$();enlist r`port];
  u:`instance`unit`kind`group!(r`name;"";"";"");
  $[target~"compose";[u[`unit]:r`svc;u[`kind]:"service";u[`group]:prefix;u[`image]:r`image;
       u[`ports]:$[r[`expose] in ("public";"loopback");p;"j"$()]];
    target~"helm";[u[`unit]:r`svc;u[`kind]:"Deployment";u[`group]:prefix;u[`image]:r`image;u[`ports]:p;
       if[count p;u[`serviceType]:$["public"~r`expose;"LoadBalancer";"ClusterIP"]];u[`replicas]:1];
    target~"systemd";[u[`unit]:prefix,"-",r[`svc],".service";u[`kind]:"unit";u[`group]:prefix,".target";u[`ports]:p];
    [u[`unit]:prefix,"-",r`svc;u[`kind]:"program";u[`ports]:p]];
  if[target~"supervisord";u:`group _ u];
  u[`expose]:r`expose; u};
// an instance's use of a shared directory: `w if it writes it, `r if it only reads it, ` if it does not use it
useOf:{[p;r] v:{x} each r`vols; hit:$[count v;v where {[p;x] p~x`path}[p] each v;()];
  $[0=count hit;`;any {x`rw} each hit;`w;`r]};
volumeOf:{[p] n:vol p; st:first exec setting from allDirs where path~\:p; u:useOf[p] each svcs;
  w:(svcs`name) where u=`w; rd:(svcs`name) where u=`r;
  v:`name`setting`path`kind!(n;st;p;$[target~"compose";"named";target~"helm";"pvc";"host"]);
  if[target~"helm";v[`claim]:prefix,"-",n;v[`accessMode]:chartDefault "accessMode";v[`storageClass]:chartDefault "storageClass";v[`size]:chartDefault "volumeSize"];
  v,`writers`readers!(w;rd)};
renderUnits:{
  out["units.json";enlist .j.j `target`project`units`volumes!(target;prefix;unitOfRow each svcs;volumeOf each vpaths)]};

// ---- dispatch ------------------------------------------------------------------------------------------
system "mkdir -p ",outDir;
$[target~"compose";renderCompose;target~"helm";renderHelm;target~"supervisord";renderSupervisord;renderSystemd][];
renderUnits[];
-1 "rendered ",target," (",(string count svcs)," services) -> ",outDir;
exit 0;
