// render.q -- renders a resolved stack (stack.json) for Compose or Helm. The bash runner (stack.sh) needs no
// renderer: it reads stack.tsv, which the resolver writes from the same table.
//
//   q core/scripts/render.q -in <dir with stack.json> -target compose|helm -out <dir>
//        [-image I] [-raHome /opt/ra] [-project kdbx-tick] [-filesInImage 1]
//
// -project names the Compose project and the Helm release. -image is the image of every instance that names none:
// by default the RA's own targets of core/scripts/render/docker/Dockerfile, kdbx-ra:dev on Compose (the repo is
// mounted) and kdbx-ra:app on Helm (the repo is in the image). The base image tags live in that Dockerfile only.
// No composition logic and no knowledge of any role: one service per instance, built only from that instance's
// row of the resolved stack plus the stack-level `env`. All wiring (ports, hosts, ordering) is the resolver's.

a:.Q.opt .z.x;
arg:{[k;d] $[k in key a;first a k;d]};
die:{-2 "render: ",x;exit 1};
inDir:arg[`in;""];outDir:arg[`out;""];target:arg[`target;""];
if[`unitPrefix in key a;die"-unitPrefix is now -project (the Compose project and the Helm release name)"];
if[`dataDir in key a;die"-dataDir is gone: the data volume mounts at the stack's DATA_DIR (resolve.q -hostMode service makes it /data)"];
image:arg[`image;$[target~"helm";"kdbx-ra:app";"kdbx-ra:dev"]];
raHome:arg[`raHome;"/opt/ra"];prefix:arg[`project;"kdbx-tick"];
inImage:"1"~arg[`filesInImage;"0"];                   // helm: -image already holds the add-on files (ADDONS.md)
if[(""~inDir)|(""~outDir)|not target in ("compose";"helm");die"usage: -in <dir> -target compose|helm -out <dir>"];

// ---- reading stack.json ------------------------------------------------------------------------------
doc:.j.k raze read0 hsym`$inDir,"/stack.json";
// a list of identically-keyed dicts collapses into a table: turn it back into a list of dicts
rows:{$[98h=type x;{x y}[x]each til count x;99h=type x;enlist x;x]} doc`instances;
g:{[r;k;d] $[(k in key r)&not (::)~v:r k;v;d]};
str:{$[10h=type x;x;-10h=type x;enlist x;0h=type x;"";string x]};
strs:{$[0=count x;();10h=type x;enlist x;str each x]};
// The resolver leaves $RA_HOME symbolic; it becomes -raHome, where the target puts the repo
rh:{ssr[ssr[x;"${RA_HOME}";raHome];"$RA_HOME";raHome]};
envd:{$[99h=type x;(string key x)!rh each str each value x;()!()]};
senv:envd doc`env;                                    // the stack's settings, as stack.env holds them
// the data volume's mount point: the stack's DATA_DIR, which every shared directory defaults under
if[not "service"~str g[doc;`hostMode;""];
  die"stack.json was resolved for one host (-hostMode ",(str g[doc;`hostMode;"?"]),"): resolve it with -hostMode service, which names each instance's service and puts its state in the data volume"];
dataDir:$[count d:senv"DATA_DIR";d;die"the stack has no DATA_DIR: resolve it with this core (resolve.q -hostMode service)"];
// An instance's environment: the stack settings it reads (its `settings, from the @env in its files), then its
// own env (RA_EXT_*, its role's and extensions' env), which wins. No other setting reaches its container.
envOf:{[r] s:strs g[r;`settings;()]; s:s where s in key senv; (s!senv s),envd g[r;`env;()!()]};
norm:{[r] `name`svc`port`after`env`cmd`expose`ready`mounts`image!(
  str r`name; str g[r;`svc;ssr[lower str r`name;"_";"-"]]; $[(::)~p:g[r;`port;::];0N;"j"$p]; strs g[r;`after;()]; envOf r;
  rh each strs g[r;`cmd;()]; str g[r;`expose;"internal"]; strs g[r;`ready;()]; rh each strs g[r;`mounts;()]; str g[r;`image;image])};   // an instance's own image, else -image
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
// own port, as the bash runner and Helm do. The http form is not rendered here.
healthOf:{[r] rd:r`ready; t:$[2<>count rd;();"cmd"~first rd;("CMD-SHELL";last rd);
    ((1#"q")~first rd)&not null r`port;("CMD";(),"q";raHome,"/core/scripts/ready.q";"-port";string r`port;"-expr";last rd;"-q");()];
  $[count t;("    healthcheck:";"      test: [",(", " sv jq each dollar each t),"]";
   "      interval: 2s";"      timeout: 5s";"      retries: 60");()]};
healthy:{[n] 0<count healthOf svcs (svcs`name)?n};
// public: on every interface; loopback: on 127.0.0.1 only, reachable from the host but not the network
portsOf:{[r] p:string r`port; $[null r`port;();"public"~r`expose;("    ports:";"      - ",jq p,":",p);
  "loopback"~r`expose;("    ports:";"      - ",jq "127.0.0.1:",p,":",p);()]};
composeSvc:{[r]
  l:("  ",(r`svc),":";"    image: ",jq r`image;"    init: true";"    restart: on-failure";"    working_dir: ",jq raHome);
  if[count r`cmd;l,:enlist "    command: [",(", " sv jq each dollar each r`cmd),"]"];
  e:(enlist["TZ"]!enlist "UTC"),r`env;
  l,:(enlist "    environment:"),{"      ",(jq x),": ",jq dollar y}'[key e;value e];
  if[count d:distinct r`after;
    l,:(enlist "    depends_on:"),raze {("      ",(nameToSvc x),":";"        condition: ",$[healthy x;"service_healthy";"service_started"])} each d];
  l,:healthOf[r],portsOf r;
  // the licence directory at the images' QLIC, as kdbx-docker mounts it: q finds kc.lic, else k4.lic, there
  v:("${QLIC:-${HOME}/.kx}:/run/secrets/kx:ro";"${RA_REPO:-.}:",raHome,":ro";"data:",dataDir);
  v,:{jq x,":",x,":ro"} each extrasOf r;
  v,:{jq x[0],":",x[1],$[x 2;"";":ro"]} each mnt each r`mounts;
  l,(enlist "    volumes:"),"      - ",/:v};
renderCompose:{
  l:("# generated by core/scripts/render.q from stack.json -- do not edit";
     "# repo mounted read-only at ",raHome,"; set RA_REPO (default .) and QLIC, the licence directory (default ~/.kx)";
     "name: ",prefix;"";"services:"),(raze composeSvc each svcs),("";"volumes:";"  data: {}");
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
    o[`cmd]:n`cmd; o[`env]:symk envd g[r;`env;()!()]; if[count v:$[inImage;();volsOf n];o[`files]:v]; o}'[rows;svcs];
  out["values.json";enlist .j.j `image`raHome`dataDir`env`configMaps`instances!(image;raHome;dataDir;symk senv;cms;rs)];
  f:string .z.f; -1 "helm: helm install ",prefix," ",($[any f="/";(last where f="/")#f;"."]),"/render/helm -f ",outDir,"/values.json"};

// ---- dispatch ------------------------------------------------------------------------------------------
system "mkdir -p ",outDir;
$[target~"compose";renderCompose;renderHelm][];
-1 "rendered ",target," (",(string count svcs)," services) -> ",outDir;
exit 0;
