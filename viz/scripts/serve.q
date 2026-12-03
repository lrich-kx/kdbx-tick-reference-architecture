// viz/scripts/serve.q — the Stack Visualizer's web server, started by viz/viz.sh (do not run it by hand).
//
//   VIZ_DIST        the built app, served at /
//   VIZ_OUT         the output directory: its stacks/ is served at /stacks/; meta/ and private/ are read here, never served
//   VIZ_AVAILABLE   every attachable component of the repository; VIZ_EXTRA_NAMES the names of the -x add-ons
//   VIZ_LOCAL       set when the command line named a stack (resolved as stacks/local/, described by meta/local)
//   VIZ_SH          viz.sh, which resolves a composition (viz.sh --resolve, the composition in VIZ_R_*)
//   VIZ_CONFIG_DIR  the per-user config directory: viz.json (the registered add-on repositories) and saved stack files
//   VIZ_REGISTER    repositories to register at start (viz.sh -r): lines of name=path, the name may be empty
//   VIZ_START_Q, VIZ_SNAPSHOTS, Q   start.q, the root stacks' snapshots and the q that runs it: the start page's model
//   VIZ_ENVFILE     viz.sh -e's settings file: its settings apply to every stack resolved here, and Save writes them
//   VIZ_LIVE_PORT, VIZ_LIVE_TOKEN, VIZ_LIVE_RUNNER  set by viz.sh --live: where the page finds the live bridge
//                   (bridge.q) and the token it presents there; /api/info.json then carries them as `live`, and
//                   composing is refused (the page shows the stack that runs). The token is read once and cleared
//                   from this process's environment, so no child (start.q, viz.sh --resolve, the resolver and the
//                   component.q it loads) inherits it
//
// Routes. GET: files under the two roots (no listings, no `..`; a symlink under a root is followed: both are written
// by viz.sh and the build), /api/info.json, /api/start.json (the start page's model; ?refresh=1 reads the repositories
// again) and /api/open (resolve a composition into stacks/<id>/ and say where). POST, with a JSON body:
// /api/repos (register an add-on repository), /api/repos/remove, /api/save (write a composition as a stack file).
//
// Who may ask. Every request must carry a loopback Host (no page elsewhere reaches it through a rebound name).
// A POST changes state (viz.json, a stack file), so it is taken only with this server's own page as its Origin and
// a JSON content type, which no other site's page can send without a preflight this server never answers.
// /api/open and a refresh are GETs that write (stacks/<id>/, the model), and /api/open runs the registered add-ons'
// component.q, so both are taken only with the header `X-Viz: 1`, which this server's page sends and another site's
// page cannot without a preflight this server never answers, and are refused to another site's page besides (its
// Origin, or Sec-Fetch-Site). No file of a repository is ever served: sources reach the page through
// sources.json. A composition names an add-on by repository and name; paths come only from viz.json and the command
// line. Every name is checked before it reaches a command line or a file path, and every path reaches a shell
// through the environment, never spliced into a command. Answers no q IPC call.

.viz.env:{$[count r:getenv x;r;""]};
.viz.dist:.viz.env`VIZ_DIST; .viz.out:.viz.env`VIZ_OUT;
.viz.list:{x where 0<count each x} "," vs;     // a comma list, empty items dropped
.viz.avail:.viz.list .viz.env`VIZ_AVAILABLE;
.viz.xnames:.viz.list .viz.env`VIZ_EXTRA_NAMES;
.viz.haslocal:0<count .viz.env`VIZ_LOCAL;
.viz.cfg:.viz.env`VIZ_CONFIG_DIR;
.viz.priv:.viz.out,"/private";

.viz.types:(".html";".js";".mjs";".css";".json";".svg";".txt";".woff2";".woff";".png";".ico";".map";".md")!
  ("text/html; charset=utf-8";"text/javascript; charset=utf-8";"text/javascript; charset=utf-8";"text/css; charset=utf-8";
   "application/json; charset=utf-8";"image/svg+xml";"text/plain; charset=utf-8";"font/woff2";"font/woff";"image/png";
   "image/x-icon";"application/json; charset=utf-8";"text/markdown; charset=utf-8");

.viz.reply:{[code;ct;body]   // body: a char vector (bytes as chars)
  "HTTP/1.1 ",code,"\r\nContent-Type: ",ct,"\r\nContent-Length: ",(string count body),"\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n",body};
.viz.text:{[code;m] .viz.reply[code;"text/plain; charset=utf-8";m]};
.viz.json:{[code;j] .viz.reply[code;"application/json; charset=utf-8";j]};
.viz.jstr:{"\"",(ssr/[x;("\\";"\"";"\n";"\r";"\t");("\\\\";"\\\"";"\\n";"\\r";"\\t")]),"\""};
.viz.jlist:{"[",(","sv .viz.jstr each x),"]"};
.viz.jobj:{[d] "{",(","sv {.viz.jstr[string x],":",y}'[key d;value d]),"}"};   // values already JSON
// a refusal of a request: signalled as "<code> <message>", answered as text
.viz.no:{[code;m] '(string code)," ",m};
.viz.CODES:400 403 404 409 415 500!("400 Bad Request";"403 Forbidden";"404 Not Found";"409 Conflict";"415 Unsupported Media Type";"500 Internal Server Error");
.viz.refused:{[e] c:"J"$3#e; $[(c in key .viz.CODES)&" "=e 3;.viz.text[.viz.CODES c;(4_e),"\n"];.viz.text["500 Internal Server Error";e,"\n"]]};

// percent-decoding, so %2e%2e is seen as ..
.viz.unhex:{[s] r:""; i:0;
  while[i<count s;
    $[("%"=s i)&(i+2)<count s;[r,:"c"$16 sv "0123456789abcdef"?lower s i+1 2; i+:3];[r,:s i; i+:1]]];
  r};

// the file for a url path under root, or "" (not found, a directory, a `..` segment, a NUL or backslash)
.viz.file:{[root;p]
  p:.viz.unhex p;
  if[(0=count p)|"/"<>first p;:""];
  if[any p in "\\",`char$0;:""];
  if[any ("..";".") in\: "/" vs p;:""];
  f:root,p; if[(last p)="/";f:f,"index.html"];
  $[-11h=type @[key;hsym`$f;`];f;""]};

.viz.serve:{[root;p]
  f:.viz.file[root;p];
  if[0=count f;:.viz.text["404 Not Found";"not found\n"]];
  ext:$[count i:where "."=f;(last i)_f;""]; ct:$[ext in key .viz.types;.viz.types ext;"application/octet-stream"];
  .viz.reply["200 OK";ct;"c"$read1 hsym`$f]};

.viz.query:{[q] d:(`$())!(); if[0=count q;:d]; kv:"=" vs/: "&" vs q; (`$.viz.unhex each first each kv)!{.viz.unhex ssr[$[1<count x;"="sv 1_x;""];"+";" "]} each kv};

// ---- names and paths ---------------------------------------------------------------------------------------------
.viz.okname:{(0<count x)&all x in .Q.an,"-_"};                             // a component or add-on
.viz.okfile:{(0<count x)&(all x in .Q.an,"-_.")&(not "."=first x)&not x like "*..*"};   // a repository's or a stack file's name
.viz.among:{[s;l] any s~/:l};                                                // a string is one of a list
.viz.field:{[d;k] v:$[k in key d;d k;""]; $[10h=type v;v;-10h=type v;enlist v;""]};   // a request's field as a string; "" when absent or not one
.viz.isdir:{11h=type @[key;hsym `$x;`]};
.viz.exists:{not ()~@[key;hsym `$x;()]};
// a shell command whose arguments are read from the environment ("$VIZ_A0", "$VIZ_A1" ...), so no path is spliced in
.viz.run:{[cmd;a] {(`$"VIZ_A",string x) setenv (),y}'[til count a;a]; system cmd};
.viz.phys:{[d] r:@[.viz.run["cd \"$VIZ_A0\" 2>/dev/null && pwd -P"];enlist d;{()}]; $[count r;first r;d]};
.viz.lines:{[f] $[(0<count f)&-11h=type @[key;hsym `$f;`];read0 hsym `$f;()]};   // a file's lines; () when it is not a file
// `to` as seen from the directory `from` (both absolute); `to` itself when they share no directory
.viz.rel:{[from;to] a:1_"/" vs from; b:1_"/" vs to; n:0;
  while[(n<count a)&(n<count b)&a[n]~b n; n+:1];
  if[n=0; :to];
  r:((count[a]-n)#enlist ".."),n _ b; $[count r;"/" sv r;"."]};
// what viz.sh resolved into stacks/<id>/: components, addons, scale, file, envfile, knobs, stackCommand, vizCommand
.viz.meta:{[id] L:.viz.lines .viz.out,"/meta/",id; i:L?\:"="; (`$i#'L)!(i+1)_'L};
.viz.m:{[m;k] $[k in key m;m k;""]};

// ---- the add-on repositories: the per-user viz.json ---------------------------------------------------------------
.viz.cfgfile:.viz.cfg,"/viz.json";
.viz.repos:();                                                             // dicts `name`path, in registration order
.viz.rnames:{$[count .viz.repos;.viz.repos@\:`name;()]};
.viz.rpaths:{$[count .viz.repos;.viz.repos@\:`path;()]};
.viz.loadRepos:{[]
  if[not .viz.exists .viz.cfgfile; :()];
  j:@[{.j.k raze read0 hsym `$x};.viz.cfgfile;{`bad}];
  if[not 99h=type j; '.viz.cfgfile," is not JSON; mend or remove it"];
  rs:$[`repositories in key j;j`repositories;()];
  .viz.repos:{`name`path!((),x`name;(),x`path)} each rs where {$[99h=type x;all `name`path in key x;0b]} each rs;};
.viz.saveRepos:{[]
  .viz.run["mkdir -p \"$VIZ_A0\"";enlist .viz.cfg];
  t:.viz.cfgfile,".tmp";
  (hsym `$t) 0: enlist "{\"repositories\":[",(",\n " sv {.viz.jobj `name`path!(.viz.jstr x`name;.viz.jstr x`path)} each .viz.repos),"]}";
  .viz.run["mv \"$VIZ_A0\" \"$VIZ_A1\"";(t;.viz.cfgfile)];};
// register a local directory under a short unique name; returns the name. Never a URL: nothing is cloned or fetched.
.viz.register:{[p;n]
  if[p like "~/*"; p:(getenv `HOME),1_p];
  if[(p like "*://*")|p like "git@*"; .viz.no[400;"a repository is a local directory; clone it yourself and register the path"]];
  if[(0=count p)|not "/"=first p; .viz.no[400;"give the repository's absolute path"]];
  if[any p in "\n\r\t",`char$0; .viz.no[400;"that path is not usable"]];
  if[not .viz.isdir p; .viz.no[400;"not a directory: ",p]];
  p:.viz.phys p;
  if[0=count n; n:last "/" vs p];
  if[not .viz.okfile n; .viz.no[400;"'",n,"' is not usable as a repository's name; give one of letters, digits, . _ and -"]];
  if[count i:where p~/:.viz.rpaths[];
    if[n~.viz.rnames[] first i; :n];
    .viz.no[409;"that directory is already registered as ",.viz.rnames[] first i]];
  if[.viz.among[n;.viz.rnames[]]; .viz.no[409;"a repository named ",n," is already registered (",(.viz.rpaths[] .viz.rnames[]?n),"); choose another name"]];
  .viz.repos,:enlist `name`path!(n;p);
  .viz.saveRepos[];
  n};
.viz.remove:{[n]
  if[not .viz.among[n;.viz.rnames[]]; .viz.no[404;"no repository named ",n]];
  .viz.repos:.viz.repos where not n~/:.viz.rnames[];
  .viz.saveRepos[];};

// ---- the start page's model: start.q in a child q -------------------------------------------------------------------
.viz.startErr:"";
.viz.addons:(); .viz.files:(); .viz.roots:();                             // (repo;name;dir) rows; (repo;name;path) rows; (name;components;knobs) rows
.viz.tsv:{[f] L:.viz.lines f; {3#("\t" vs x),("";"")} each L where 0<count each L};
.viz.build:{[]
  c:"\"$VIZ_A0\" \"$VIZ_A1\" -roots \"$VIZ_A2/roots.tsv\" -snapshots \"$VIZ_A3\" -private \"$VIZ_A2\" -out \"$VIZ_A2/start.json\"";
  t:" < /dev/null > \"$VIZ_A2/start.log\" 2>&1; echo $?";
  a:(.viz.env`Q;.viz.env`VIZ_START_Q;.viz.priv;.viz.env`VIZ_SNAPSHOTS;.viz.cfg);
  .viz.startErr:"";
  if[not "0"~first last .viz.run[c," -config \"$VIZ_A4\"",t;a];
    // the lister failed on a repository: say so, and list the rest without the repositories
    .viz.startErr:"the registered repositories could not be read: ",(" " sv -3#.viz.lines .viz.priv,"/start.log");
    .viz.run[c,t;a]];
  .viz.addons:.viz.tsv .viz.priv,"/addons.tsv"; .viz.files:.viz.tsv .viz.priv,"/files.tsv"; .viz.roots:.viz.tsv .viz.priv,"/roots.tsv";};
.viz.start:{[]
  f:.viz.priv,"/start.json";
  $[.viz.exists f;.viz.json["200 OK";"c"$read1 hsym `$f];.viz.text["500 Internal Server Error";"the start page's model could not be built: ",.viz.startErr,"\n"]]};

.viz.token:.viz.env`VIZ_LIVE_TOKEN; `VIZ_LIVE_TOKEN setenv "";              // read once, and kept from every child's environment
.viz.live:(0<count .viz.token)&(0<count .viz.env`VIZ_LIVE_PORT)&all (.viz.env`VIZ_LIVE_PORT) in .Q.n;
.viz.liveInfo:{$[.viz.live;",\"live\":{\"port\":",(.viz.env`VIZ_LIVE_PORT),",\"token\":",.viz.jstr[.viz.token],",\"runner\":",.viz.jstr[.viz.env`VIZ_LIVE_RUNNER],"}";""]};
.viz.info:{[]
  m:.viz.meta "local";
  loc:$[.viz.haslocal;.viz.jobj `components`addons`scale`file!(.viz.jlist .viz.list .viz.m[m;`components];.viz.jlist .viz.xnames;.viz.jstr .viz.m[m;`scale];.viz.jstr .viz.m[m;`file]);"null"];
  "{\"available\":",.viz.jlist[.viz.avail],",\"local\":",loc,",\"configDir\":",.viz.jstr[.viz.cfg],
    ",\"repos\":[",(","sv {.viz.jobj `name`path!(.viz.jstr x`name;.viz.jstr x`path)} each .viz.repos),"]",
    ",\"startError\":",.viz.jstr[.viz.startErr],.viz.liveInfo[],"}"};

// ---- a composition: a base (a root stack, the command line's `local`, or a stack file) and what is added to it -----
// from a request's fields (stack, file, c, x, scale) -> what viz.sh --resolve takes, every name checked
.viz.compose:{[c]
  g:.viz.field c;
  base:g`stack; file:g`file; cs:distinct .viz.list g`c; xs:distinct .viz.list g`x; sc:g`scale;
  if[(0=count base)=0=count file; .viz.no[400;"name one base: stack= (a root stack, or local) or file= (a stack file)"]];
  if[count sc; if[(not all sc in .Q.n)|(3<count sc)|"0"=first sc; .viz.no[400;"scale is a positive whole number"]]];
  if[not all .viz.okname each cs; .viz.no[400;"bad component name"]];
  if[count b:cs where not cs in .viz.avail; .viz.no[400;"not a component of this repository: ",", " sv b]];
  xp:{i:x?":"; (i#x;(i+1)_x)} each xs;                                     // repo:name -> (repo;name)
  if[not all {.viz.okfile[x 0]&.viz.okname x 1} each xp; .viz.no[400;"an add-on is named <repository>:<add-on>"]];
  dirs:{[p] i:where (.viz.addons[;0]~\:p 0)&.viz.addons[;1]~\:p 1;
    if[0=count i; .viz.no[404;"no add-on ",(p 1)," in a registered repository named ",p 0]]; .viz.addons[first i;2]} each xp;
  r:`base`file`path`comps`dirs`scale`knobs`how`canon!(base;file;"";cs;dirs;sc;"";"add";"stack=",base,"|file=",file,"|c=",(","sv cs),"|x=",(","sv xs),"|scale=",sc);
  if[count file;
    fp:$[":" in file;((file?":")#file;(1+file?":")_file);("";file)];
    if[not (.viz.okfile fp 1)&(0=count fp 0)|.viz.okfile fp 0; .viz.no[400;"a stack file is named <file>, or <repository>:<file>"]];
    i:where (.viz.files[;0]~\:fp 0)&.viz.files[;1]~\:fp 1;
    if[0=count i; .viz.no[404;"no stack file ",file]];
    r[`path]:.viz.files[first i;2]; :r];
  if[base~"local";
    if[not .viz.haslocal; .viz.no[404;"this server was started without a stack of its own (viz.sh -c, -x, -m or -f)"]];
    m:.viz.meta "local";
    r[`comps]:distinct (.viz.list .viz.m[m;`components]),cs; r[`dirs]:distinct (.viz.list .viz.m[m;`addons]),dirs;
    if[0=count sc; r[`scale]:.viz.m[m;`scale]]; r[`path]:.viz.m[m;`file]; r[`how]:"replace"; :r];
  if[not .viz.okname base; .viz.no[400;"bad stack name"]];
  i:where .viz.roots[;0]~\:base;
  if[0=count i; .viz.no[404;"no root stack named ",base]];
  kn:" " vs .viz.roots[first i;2]; kn:kn where 0<count each kn;
  rs:kn where kn like "RA_SCALE=*";
  if[(0=count sc)&0<count rs; r[`scale]:9_first rs];
  r[`knobs]:" " sv kn where not kn like "RA_SCALE=*";
  r[`comps]:distinct (.viz.list .viz.roots[first i;1]),cs;
  r};
.viz.plain:{[k] ((k`base)~"local")&(k[`canon]~"stack=local|file=|c=|x=|scale=")};   // the command line's stack, untouched
.viz.id:{[k] $[.viz.plain k;"local";"c-",12#raze string md5 k`canon]};
// resolve it (viz.sh --resolve writes stacks/<id>/ and meta/<id>); returns the id
.viz.resolve:{[k]
  id:.viz.id k;
  if[.viz.plain k; :id];
  if[.viz.live; .viz.no[409;"live mode shows the stack that runs; restart viz.sh without --live to compose"]];
  {(`$"VIZ_R_",string x) setenv (),y}'[`ID`COMPONENTS`EXTRA`SCALE`FILE`HOW`KNOBS;(id;","sv k`comps;","sv k`dirs;k`scale;k`path;k`how;k`knobs)];
  .viz.run["\"$VIZ_A0\" --resolve > /dev/null 2>&1; true";enlist .viz.env`VIZ_SH];
  id};
.viz.open:{[c]
  id:.viz.resolve .viz.compose c; m:.viz.meta id;
  .viz.json["200 OK";.viz.jobj `id`resolved`components`addons`scale`file`envfile`stackCommand`vizCommand!
    (.viz.jstr id;$[.viz.exists .viz.out,"/stacks/",id,"/stack.json";"true";"false"];.viz.jlist .viz.list .viz.m[m;`components];.viz.jlist .viz.list .viz.m[m;`addons]),
    .viz.jstr each .viz.m[m] each `scale`file`envfile`stackCommand`vizCommand]};

// ---- save a composition as a stack file (ADDONS.md, Stack files) ----------------------------------------------------
// into the config directory (saving into a registered repository is not offered yet); an existing file is replaced
// only when asked
.viz.sq:{$[(0<count x)&all x in .Q.an,"./,:=@%+-";x;"'",ssr[x;"'";"'\\''"],"'"]};   // a word quoted for a shell when it must be (viz.sh's sq)
.viz.lstrip:{(count[x]&(x in " \t")?0b)_x};                                  // without its leading blanks and tabs
// the name a settings file's line assigns ("" when it assigns none), whatever its indent and with `export` at any spacing
.viz.assigns:{[l] l:.viz.lstrip l; if[(l like "export *")|l like "export\t*"; l:.viz.lstrip 6_l]; (count[l]&(l in .Q.an)?0b)#l};
// the lines of a settings file that travel into a saved stack file: not blank, not a comment, not a STACK_ name
.viz.settings:{[f] L:.viz.lines f; t:.viz.lstrip each L; L:L where (0<count each t)&not t like "#*";
  L where not (.viz.assigns each L) in ("STACK_COMPONENTS";"STACK_ADDONS";"STACK_SCALE")};
.viz.save:{[b]
  nm:.viz.field[b;`name]; ow:$[`overwrite in key b;1b~b`overwrite;0b];
  if[nm like "*.stack.env"; nm:-10_nm];
  if[not .viz.okfile nm; .viz.no[400;"a stack file's name is letters, digits, . _ and -, with no / and no .."]];
  dir:.viz.cfg;
  if[count .viz.field[b;`repo]; .viz.no[400;"a stack file is saved to the config directory (",dir,"); move it into a repository yourself"]];
  k:.viz.compose b; id:.viz.resolve k; m:.viz.meta id;
  if[not .viz.exists .viz.out,"/stacks/",id,"/stack.json"; .viz.no[409;"the resolver refuses this stack, so it is not saved; open it to see why"]];
  .viz.run["mkdir -p \"$VIZ_A0\"";enlist dir];
  dir:.viz.phys dir; f:dir,"/",nm,".stack.env";
  if[.viz.exists[f]&not ow; :.viz.json["409 Conflict";.viz.jobj `exists`file!("true";.viz.jstr f)]];
  // add-on directories: relative to the saved file's directory, which is how a stack file reads STACK_ADDONS
  ad:{[dir;a] .viz.rel[dir;.viz.phys a]}[dir] each .viz.list .viz.m[m;`addons];
  if[count bad:ad where {any x in " ,'\"$`\\#;&|<>()*?~"} each ad; .viz.no[409;"an add-on directory a stack file cannot name (a space or a shell character in ",(first bad),")"]];
  // The settings the page's stack was resolved with travel with it, in the order viz.sh applied them: the base stack
  // file's, then viz.sh -e's (which override them), then a root stack's scale settings. The composition comes last,
  // so no line above it can change it. A relative path in a setting is left as it is: stack.sh runs from the
  // repository root wherever the file is. A line that asks where its own file is cannot move, and is refused.
  bl:.viz.settings .viz.m[m;`file]; el:.viz.settings .viz.m[m;`envfile];
  if[count w:(bl,el) where {any x like/: ("*BASH_SOURCE*";"*$0*";"*${0}*")} each bl,el;
    .viz.no[409;"not saved: a settings line depends on where its file is, and the saved file would be in ",dir,": ",.viz.lstrip first w]];
  kn:" " vs .viz.m[m;`knobs]; kn:kn where 0<count each kn;
  L:("# ",nm,".stack.env: a stack file (ADDONS.md, Stack files), saved by the Stack Visualizer.";
     "#   core/scripts/stack.sh up -f <this file>      start it";
     "#   viz/viz.sh -f <this file>                    draw it"),
    bl,el,kn,
    ("STACK_COMPONENTS=",.viz.m[m;`components];"STACK_ADDONS=","," sv ad),
    $[count s:.viz.m[m;`scale];enlist "STACK_SCALE=",s;()];
  t:f,".tmp"; (hsym `$t) 0: L; .viz.run["mv \"$VIZ_A0\" \"$VIZ_A1\"";(t;f)];
  .viz.build[];
  // the file holds every setting the page's stack had (-e's too), so this command starts that stack with no other flag
  .viz.json["200 OK";.viz.jobj `ok`name`file`stackCommand!("true";.viz.jstr nm;.viz.jstr f;.viz.jstr "core/scripts/stack.sh up -f ",.viz.sq f)]};

// ---- who may ask -------------------------------------------------------------------------------------------------------
.viz.hdr:{[hd;k] ks:lower string key hd; i:ks?k; $[i<count ks;(value hd) i;""]};
// a Host header naming the loopback: 127.0.0.1, localhost or [::1], with or without a port
.viz.local:{[hd] h:.viz.hdr[hd;"host"]; h:$[h like "[[]*";(1+h?"]")#h;(h?":")#h];
  .viz.among[h;("127.0.0.1";"localhost";"[::1]")]};
// an Origin that is this server's own page
.viz.own:{[hd] .viz.among[.viz.hdr[hd;"origin"];("http://127.0.0.1:";"http://localhost:";"http://[::1]:"),\:string system "p"]};
// not another site's page: no Origin or this one, and a Sec-Fetch-Site (which browsers send) that is not cross-site
.viz.same:{[hd] ((0=count .viz.hdr[hd;"origin"])|.viz.own hd)&.viz.among[.viz.hdr[hd;"sec-fetch-site"];("";"same-origin";"none")]};
// a GET that changes state or runs registered code: taken with X-Viz: 1, which this server's page sends and no simple
// cross-site request can carry, and never from another site's page
.viz.mine:{[hd] if[not ((),"1")~(),.viz.hdr[hd;"x-viz"]; .viz.no[403;"taken only with the header X-Viz: 1, which this server's own page sends"]]; if[not .viz.same hd; .viz.no[403;"not from another site's page"]];};

.z.ph:{[x]
  if[not .viz.local x 1;:.viz.text["403 Forbidden";"loopback Host only\n"]];
  u:"/",first x; i:first u?"?"; path:i#u; q:(i+1)_u;
  .[{[path;q;hd]
    if[path~"/api/info.json";:.viz.json["200 OK";.viz.info[]]];
    if[path~"/api/start.json";
      if[`refresh in key .viz.query q; .viz.mine hd; .viz.build[]];
      :.viz.start[]];
    if[path~"/api/open"; .viz.mine hd; :.viz.open .viz.query q];
    if[path like "/api/*";:.viz.text["404 Not Found";"not found\n"]];
    if[path like "/stacks/*";:.viz.serve[.viz.out,"/stacks";(count "/stacks")_ path]];
    .viz.serve[.viz.dist;path]};(path;q;x 1);.viz.refused]};
// a POST: "path body". State changes, so only this server's own page may send one (see the header).
.z.pp:{[x]
  if[not .viz.local x 1;:.viz.text["403 Forbidden";"loopback Host only\n"]];
  if[not .viz.own x 1;:.viz.text["403 Forbidden";"a request that changes state is taken only from this server's own page\n"]];
  if[not .viz.hdr[x 1;"content-type"] like "application/json*";:.viz.text["415 Unsupported Media Type";"send application/json\n"]];
  s:first x; i:s?" "; path:"/",i#s; path:(path?"?")#path; body:(i+1)_s;
  .[{[path;body]
    b:@[.j.k;body;{`bad}];
    if[not 99h=type b; .viz.no[400;"the body is a JSON object"]];
    g:.viz.field b;
    if[path~"/api/repos"; n:.viz.register[g`path;g`name]; .viz.build[]; :.viz.json["200 OK";.viz.jobj `ok`name!("true";.viz.jstr n)]];
    if[path~"/api/repos/remove"; .viz.remove g`name; .viz.build[]; :.viz.json["200 OK";"{\"ok\":true}"]];
    if[path~"/api/save"; :.viz.save b];
    .viz.text["404 Not Found";"not found\n"]};(path;body);.viz.refused]};
.z.pg:.z.ps:.z.pi:.z.ws:{'"no q IPC"};

// ---- start: the registry, viz.sh -r, the model ------------------------------------------------------------------------
@[.viz.loadRepos;(::);{-2 "viz.sh: ",x; exit 1}];
{[l] i:l?"="; r:@[{.viz.register[y;x]}[i#l];(i+1)_l;{-2 "viz.sh: -r: ",$[(x like "4?? *");4_x;x]; exit 1}];
  -2 "viz: add-on repository ",r,": ",(.viz.rpaths[] .viz.rnames[]?r),"";} each {x where 0<count each x} "\n" vs .viz.env`VIZ_REGISTER;
.viz.build[];
if[count .viz.startErr; -2 "viz: ",.viz.startErr];
