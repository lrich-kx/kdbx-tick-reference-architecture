// core/scripts/resolve.q — the stack resolver (ADDONS.md, and its Reference section).
//
//   q core/scripts/resolve.q [-show [settings|capabilities]] [-out <dir>] [-components c,...|all] [-extra dir,...]
//                            [-scale n] [-hostMode local|service]
//
// Loads core/component.q, each component's component.q (the -components closure over .comp.requires, then
// each -extra dir) with the needs.q generated beside it from its scripts' @needs (core/scripts/needs.q; a stale
// one is refused), and unions their .comp.roles, .comp.needs and .comp.extend tables in that order. Then it
// composes the settings (each .comp.defaults, overridden by the environment), expands every instance, fills
// its needs, binds the extensions, validates, and writes stack.tsv, stack.env, stack.modules
// and stack.json into <dir>; -show prints the resolved stack (-show settings, the settings and their source;
// -show capabilities, each capability with its meaning, its providers and the instances that need it).
// -contract <dir> saves the unioned tables to <dir>/contract without reading any needs.q, for the catalog step
// (core/scripts/catalog.sh), which regenerates them.
// Exits 0, or 1 with "resolve: <message>" on stderr. An -extra dir that is refused as it loads (another core major,
// a stale needs.q, no component.q, a bad table) is left out and the rest resolved, so refusal.json names the add-on
// (component, dir, and the fix when it is a command) and holds the stack without it.

// A refusal prints "resolve: <message>" and exits 1. With -out it also writes <dir>/refusal.json (.res.refuse), which
// names the kind of refusal and the stack as far as it was resolved; .res.failx carries the kind and the facts
// (instances, setting, capability, flag) a caller knows, .res.fail is the kind `other.
// A refusal raised while a component.q is being loaded (.res.cur: its name and directory) also carries `component,
// `dir and `addon (it came from -extra). While an add-on loads (.res.soft) its refusal is kept (.res.deferred) and
// the add-on is left out, so the stack resolves on without it: the refusal is then written with that stack, in
// place of any later one, which the missing add-on may itself have caused. An internal error after that (a fault
// of the resolver, not a refusal) is printed too, as "resolve: internal error: <error>" after the add-on's message,
// and is the record's `note.
.res.out:"";
.res.cur:(); .res.soft:0b; .res.deferred:();
.res.failx:{[k;m;x]
  if[count .res.cur;m:(`component`dir`addon!(.res.cur`name;.res.cur`dir;not (.res.cur`dir) like "$RA_HOME*")),m];
  if[.res.soft;if[0=count .res.deferred;.res.deferred:(k;m;x)]; '"resolve: deferred"];
  if[count d:.res.deferred;k:d 0; m:d 1; x:d 2];
  .res.refuse[k;m;x]; -2 "resolve: ",x; exit 1};
.res.fail:{.res.failx[`other;()!();x]};
.res.US:"c"$31;
.res.g:{r:getenv x; $[10h=type r;r;""]};
.res.s:{$[10h=type x;x;-10h=type x;enlist x;string x]};                 // anything -> string
.res.syms:{$[10h=type x;enlist `$x;0=count x;`symbol$();(),x] except `}; // anything -> symbol list
.res.strs:{$[10h=type x;enlist x;-10h=type x;enlist enlist x;0=count x;();.res.s each x]};
.res.list:{", " sv string (),x};
.res.nc:.Q.an,"_";
.res.V:(`symbol$())!();                                                 // composed settings
.res.env:{[v] if[10h=type v;v:`$v]; $[v in key .res.V;.res.V v;.res.g v]};
.res.envj:{"J"$.res.env x};
.res.on:{v:.res.env x; (0<count v)&not v~enlist "0"};                    // a `when setting is set and not 0
.res.svc:{ssr[lower .res.s x;"_";"-"]};
.res.split:{x:" " vs x; x where 0<count each x};
.res.ld:{[f] @[system;"l ",f;{[f;e] .res.fail "error loading ",f,": ",e}[f]];};
.res.exists:{[f] not ()~key hsym `$f};

// $VAR expansion from the composed settings; a $ not followed by a name stays as it is
.res.xp:{[s] p:"$" vs (),s; (first p),raze {n:sum mins x in .res.nc; $[(0=n)|(first x) in .Q.n;"$",x;(.res.env `$n#x),n _x]} each 1_p};

// ---- settings: each component's .comp.defaults, overridden by the environment (ADDONS.md, Settings) -------
.res.decl:`symbol$();                                                   // declared names, in order: stack.env
.res.src:(`symbol$())!`symbol$();                                       // where each value came from: `env or a component
.res.isfn:{(type x) within 100 112h};
// the environment, or else the first component's string default ($VAR expanded); functions wait for .res.computed
// With -hostMode service a component's .comp.serviceDefaults replace those of its plain defaults (source
// <component>:service): container values, such as state in the data volume.
.res.plain:{[c] d:.res.man[c]`defaults; .res.decl:distinct .res.decl,key d;
  sd:$[.res.mode~"service";.res.man[c]`service;(`symbol$())!()];
  d:@[d;key sd;:;value sd];
  {[c;sd;d;n] if[n in key .res.V;:(::)];
    $[count e:.res.g n;[.res.V[n]:e;.res.src[n]:`env];not .res.isfn d n;[.res.V[n]:.res.xp d n;.res.src[n]:$[n in key sd;`$(string c),":service";c]];::]}[c;sd;d] each key d};
// a function default, after every plain one, in component order; the environment still wins
.res.computed:{[c] d:.res.man[c]`defaults;
  {[c;d;n] if[(not .res.isfn d n)|`env~.res.src n;:(::)];
    .res.V[n]:@[{r:.res.s x[]; $[10h=type r;r;'"it returned no string"]};d n;
      {[c;n;e] .res.fail "component ",(string c),", .comp.defaults ",(string n),": its function failed ('",e,"); make it return a string"}[c;n]];
    .res.src[n]:c}[c;d] each key d};
// each component's .comp.schemas join the effective SCHEMA_DIR (core's default or the environment's), in component order
.res.schemas:{[] c:.res.comps where 0<count each .res.man[.res.comps;`schemas]; if[0=count c;:(::)];
  .res.V[`SCHEMA_DIR]:":" sv distinct (":" vs .res.env`SCHEMA_DIR),raze .res.man[c;`schemas];
  .res.src[`SCHEMA_DIR]:`$"+" sv string (.res.src`SCHEMA_DIR),c};

// ---- components: each component.q is plain tables -------------------------------------------------------
// The columns of each table and their defaults. An extension's mounts, ready, expose, resources, placement
// and image override the role row's (a role has no resources or placement of its own); unset is empty.
.res.COLS:`roles`needs`extend!(
  `name`script`port`args`provides`expose`scale`writes`reads`mounts`ready`env`image`replace!
    (`;"";`;();`symbol$();`internal;`;`symbol$();`symbol$();();();();"";0b);
  `role`arg`provides`many`optional`pair`wait`flow!(`;"";`;0b;0b;0b;1b;`pull);
  `role`load`args`env`when`writes`reads`mounts`ready`expose`resources`placement`image!(`;();();();`;`symbol$();`symbol$();();();`;();();""));
.res.OV:`mounts`ready`expose`resources`placement`image;
.res.img:{$[-11h=type x;$[null x;"";"$",string x];.res.s x]};            // an image: "$SETTING", or `SETTING
.res.EXPOSE:`internal`loopback`public;
.res.when:{[c;t] `tag`cond`tokens!(`when;c;.res.strs t)};               // a conditional argument: c is a setting name
.res.fn:{$[.res.isfn x;1b;(t:type x) in 0 98 99h;any .res.fn each $[t=0h;x;t=99h;value x;value flip x];0b]};  // a lambda, at any depth
.res.litems:{$[(type x) in 10 -10 99h;enlist x;x]};                     // an args cell -> its items
.res.lbl:{$[10h=type x;x;(type x) in -11 11h;" " sv string (),x;""]};    // a row's first cell, to name it
.res.at:{[c;k;i;l] "component ",(string c),", .comp.",(string k)," row ",(string i),$[count l;" (",l,")";""]};

// t as written -> every column (defaults filled), cells normalised, plus the component and row it came from
.res.table:{[c;k;t]
  d:.res.COLS k;
  if[t~();t:flip (key d)!(count d)#enlist ()];
  if[not 98h=type t;.res.fail "component ",(string c),": .comp.",(string k)," is not a table; write it as flip `col`col!flip (row;row)"];
  bad:(cols t) except key d;
  if[count bad;.res.fail .res.at[c;k;0;.res.lbl first t 0],": unknown column ",(.res.list bad),"; the columns are ",.res.list key d];
  n:count t;
  t:flip (key d)!{[t;d;n;x] $[x in cols t;t x;n#enlist d x]}[t;d;n] each key d;
  // contracts are data: a lambda anywhere in a cell is refused (computation lives in .comp.defaults)
  if[count b:raze {[t;x] (where .res.fn each t x),\:x}[t] each key d;
    .res.fail .res.at[c;k;b[0;0];.res.lbl t[first key d] b[0;0]],": its ",(string b[0;1]),
      " holds a lambda; contracts are data, so compute the value in a .comp.defaults function and name that setting (when, .res.when[`SETTING;..], or \"$SETTING\")"];
  t:update comp:c, row:til n from t;
  // `load is a q keyword, so the cells are normalised with @ rather than q-sql
  f:$[k=`roles;`script`provides`writes`reads`mounts`args`image!(.res.s;.res.syms;.res.syms;.res.syms;.res.strs;.res.litems;.res.img);
    k=`needs;(enlist `arg)!enlist .res.s;
    `load`mounts`args`when`writes`reads`image!(.res.strs;.res.strs;.res.litems;{$[10h=type x;`$x;x]};.res.syms;.res.syms;.res.img)];
  t:{[t;c;f] @[t;c;f each]}/[t;key f;value f];
  // a shared directory is named by a setting ending _DIR, whose storage a deployment names after it (HDB_DIR -> hdb)
  if[k in `roles`extend; {[c;k;t;col] b:where {any not (string x) like "*_DIR"} each t col;
      if[count b; i:first b; s:first (t[col] i) where not (string t[col] i) like "*_DIR";
        .res.fail .res.at[c;k;t[`row] i;.res.lbl t[first cols t] i],": its ",(string col)," names ",(string s),
          ", which is not a shared directory's setting: a shared directory is a setting ending _DIR; rename it, or drop it from ",string col]}[c;k;t] each `writes`reads];
  t};

.res.TABS:`roles`needs`extend!3#enlist ();
.res.comps:`symbol$(); .res.mods:`symbol$(); .res.man:(`symbol$())!(); .res.cat:();
.res.semver:{[v] p:"." vs v; (3=count p)&all {(0<count x)&all x in .Q.n} each p};
// load one component.q, check its core version, take its tables; returns its .comp.requires
.res.loadc:{[c;f;dir;core]
  .comp.name:`; .comp.core:""; .comp.requires:.comp.modules:`symbol$(); .comp.catalog:.comp.schemas:.comp.common:();
  .comp.roles:.comp.needs:.comp.extend:.comp.needsFrom:.comp.env:(); .comp.defaults:(enlist `)!enlist (::);  // general, so .comp.defaults[`X]:"1" stays a list
  .comp.serviceDefaults:(`symbol$())!();
  .res.cur:`name`dir!(c;dir);
  .comp.dir:dir; .res.ld f;
  if[not ()~.comp.needs;.res.fail "component ",(.res.s c),": ",f," sets .comp.needs, but needs come from the scripts now: put each one as an @needs line right below its flag's @param, in the script or extension file that reads the flag, and run core/scripts/catalog.sh"];
  if[not ()~.comp.env;.res.fail "component ",(.res.s c),": ",f," sets .comp.env, but the settings a process reads come from its files: put an @env line in the header of the file that reads each one, and run core/scripts/catalog.sh"];
  if[(not ()~.comp.common)&not c~`core;.res.fail "component ",(.res.s c),": ",f," sets .comp.common, which only core does (the files core/utils/main.q loads); list a file every process loads in .comp.catalog"];
  if[not null .comp.name;if[(dir like "$RA_HOME/*")&not c=.comp.name;.res.fail f,": .comp.name must be its directory's name, ",string c]; c:.comp.name; .res.cur[`name]:c];
  cc:.res.s .comp.core;
  if[not .res.semver cc;.res.fail "component ",(string c),": ",f," lacks a semver .comp.core:\"x.y.z\" (the core it was written against)"];
  if[not (first "." vs cc)~first "." vs core;
    .res.failx[`pin;`componentCore`core!(cc;core);"component ",(string c)," was written against core ",cc," but this core is ",core,"; update it for core ",core]];
  d:.comp.defaults; if[99h=type d;d:(key[d] except `)#d]; if[not (99h=type d)&11h=type key d;.res.fail "component ",(string c),": .comp.defaults is not a dictionary; write it as `NAME`NAME!(\"value\";{[] ...})"];
  if[count b:where not ((type each value d) in -10 10h)|.res.isfn each value d;
    .res.fail "component ",(string c),", .comp.defaults ",(string first key[d] b),": a default is a string or a niladic function; write it as \"",(.res.s d first key[d] b),"\""];
  sd:.res.strs .comp.schemas; if[count b:where not {(type key hsym `$x)~11h} each {$["/"=first x;x;.res.home,"/",x]} each sd;
    .res.fail "component ",(string c),", .comp.schemas row ",(string first b)," (",(sd first b),"): not a directory; name one relative to the repo root, or absolute (.comp.dir,\"/schemas\")"];
  sx:.comp.serviceDefaults;
  if[not (99h=type sx)&11h=type key sx;.res.fail "component ",(string c),": .comp.serviceDefaults is not a dictionary; write it as `NAME`NAME!(\"value\";\"value\")"];
  if[count b:where not (type each value sx) in -10 10h;.res.fail "component ",(string c),", .comp.serviceDefaults ",(string (key sx) first b),": a service default is a string"];
  if[count b:(key sx) except key d;.res.fail "component ",(string c),", .comp.serviceDefaults ",(string first b),": it replaces a default, so declare ",(string first b)," in .comp.defaults too"];
  .res.man[c]:`requires`modules`dir`defaults`catalog`schemas`common`service!(.res.syms .comp.requires;.res.syms .comp.modules;dir;{$[.res.isfn x;x;.res.s x]} each d;.res.strs .comp.catalog;
    {$["/"=first x;x;"$RA_HOME/",x]} each sd;.res.strs .comp.common;.res.s each sx);
  // its needs and settings: the generated needs.q beside component.q, refused when a header it was read from has changed
  rt:.res.table[c;`roles;.comp.roles]; xt:.res.table[c;`extend;.comp.extend];
  if[not .res.contractOnly;.res.needs[c;dir;rt;xt]];
  .res.common,:{.needs.abs[.res.home;x]} each .res.strs .comp.common;
  // (not ,: which, on a table, insists the new rows have the old rows' column types)
  .res.TABS:.res.TABS,'(rt;.res.table[c;`needs;.comp.needs];xt);
  .res.cat,:.res.strs .comp.catalog;
  .res.mods:distinct .res.mods,.res.syms .comp.modules;
  .res.cur:();
  (c;.res.syms .comp.requires)};
// a component's generated needs and settings (core/scripts/needs.q): load its needs.q, if any, check it is current,
// and record the settings each of its files reads (.res.envf: a file's absolute path -> its @env settings)
.res.contractOnly:0b;
.res.envf:(enlist `)!enlist `symbol$(); .res.common:();
.res.needs:{[c;dir;rt;xt]
  d:.needs.expand[.res.home;dir]; nf:d,"/needs.q";
  if[.res.exists nf;.res.ld nf];
  S:.needs.srcs[.res.home;rt;xt],.needs.every[.res.home;.res.strs .comp.catalog;.res.strs .comp.common];
  p:.needs.stale[.res.home;dir;S;.comp.needsFrom];
  if[count p;fx:"core/scripts/catalog.sh",$[dir like "$RA_HOME*";"";" ",dir];
    .res.failx[`stale;enlist[`fix]!enlist fx;"component ",(string c),": ",p,"; run ",fx," to regenerate its needs.q"]];
  if[98h=type .comp.env;{[dir;r] .res.envf[`$.needs.unrec[.res.home;dir;r`file]]:(),r`settings}[dir] each .comp.env]};
// the settings an instance reads: those its script, its extension files, the catalog files and core's common files name
.res.settingsOf:{[scr;ld] fs:`$distinct (.needs.abs[.res.home] each enlist[scr],ld,.res.cat),.res.common;
  distinct raze .res.envf fs where fs in key .res.envf};
// the components whose requires are being added, outermost first: a component met again among them is a cycle
.res.visiting:`symbol$();
.res.addc:{[home;core;c]
  if[c in .res.visiting;.res.failx[`requires;enlist[`instances]!enlist ((.res.visiting?c)_.res.visiting),c;"components require each other: "," -> " sv string ((.res.visiting?c)_.res.visiting),c]];
  if[c in .res.comps,key .res.man;:(::)];
  if[c=`deploy;.res.fail "component deploy is not attachable: it holds the renderers' files, not roles"];
  if["_"=first string c;.res.fail "component ",(string c)," is not attachable: a name starting with _ is a template; copy it under another name"];
  f:home,"/components/",(string c),"/component.q";
  if[not .res.exists f;.res.fail "unknown component ",(string c)," (no components/",(string c),"/component.q)"];
  rq:last .res.loadc[c;f;"$RA_HOME/components/",string c;core];
  .res.visiting,:c;
  .res.addc[home;core] each rq;
  .res.visiting:-1_.res.visiting;
  .res.comps,:c};
// every attachable component: a directory with a component.q, skipping the template (_*) and deploy
.res.allc:{[home]
  d:key hsym `$home,"/components";
  d where {[home;c] (not "_"=first string c)&(not c=`deploy)&.res.exists home,"/components/",(string c),"/component.q"}[home] each d};

// ---- instances -------------------------------------------------------------------------------------------
// One row per instance, in stack order. A scaled role (X_N, scale S) expands index-major with every other row
// scaled by S, at the first such row: RDB_0 HDB_0 QP_0 RDB_1 ...
.res.expand:{[R]
  sc:R`scale; out:(); done:`symbol$(); k:0;
  while[k<count R;
    s:sc k; nm:string R[`name] k; at:.res.at[R[`comp] k;`roles;R[`row] k;nm];
    if[(not null s)<>"_N"~-2#nm;.res.fail at,": a scaled role's name ends in _N and its scale names a setting; give it both or neither"];
    $[null s; out,:enlist (k;0N);
      not s in done;
        [done,:s; n:.res.envj s;
         if[null n;.res.fail at,": scale setting ",(string s)," is '",(.res.env s),"', not a number; set it to an instance count"];
         out,:raze {[rs;i] rs,\:i}[where sc=s] each til n];
      ::];
    k+:1];
  r:`long$out[;0]; ix:`long$out[;1];
  nms:{[nm;i] $[null i;nm;`$(-1_string nm),string i]}'[R[`name] r;ix];
  ([] name:nms; role:R[`name] r; index:ix; r:r)};

// a port cell -> (token after -p; the port number as a string)
.res.port:{[p;i;at]
  if[-11h=type p;t:$[null p;"";.res.env p];:(t;t)];
  if[10h=type p;t:.res.xp p;:(t;last "," vs t)];
  b:.res.envj p 0;
  if[(3<>count p)|null b;.res.fail at,": port must be a setting name, a token, or (`BASE;stride;offset) with BASE a number"];
  t:string b+(p 2)+(p 1)*i; (t;t)};

.res.ok:{$[null x;1b;.res.on x]};                                       // an extension's `when: none, or its setting is on
.res.isset:{not (x~`)|0=count x};                                       // an override column a row sets
// the instances an extension's `role cell names: role or instance names, or "$SETTING" holding them
.res.hit:{[x] tg:$[10h=type x;`$.res.split ssr[.res.xp x;",";" "];.res.syms x]; where (.res.I[`role] in tg)|.res.I[`name] in tg};

// ---- extensions: their files, args and env, and the deployment columns they override --------------------
.res.bind:{[]
  n:count .res.I; X:.res.X;
  .res.xk:n#enlist `long$();                                          // the extend rows applied to each instance
  .res.ob:.res.OV!(count .res.OV)#enlist n#0N;                        // the extend row that set each column
  k:0;
  while[k<count X;
    x:X k; ix:$[.res.ok x`when;.res.hit x`role;0#0];
    sc:.res.OV where .res.isset each x .res.OV;
    j:0;
    while[j<count ix;
      i:ix j; j+:1;
      .res.xk[i],:k;
      {[k;i;c] o:.res.ob[c;i];
        if[not null o;.res.fail .res.at[.res.X[`comp] k;`extend;.res.X[`row] k;""]," and ",.res.at[.res.X[`comp] o;`extend;.res.X[`row] o;""],
          " both set ",(string c)," on ",(string .res.I[`name] i),"; only one extension may change it, so drop one"];
        .res.ob[c;i]:k}[k;i] each sc];
    k+:1];};

// ---- one instance: its needs, then its command line ------------------------------------------------------
.res.fill:{[i]
  me:.res.I i; N:select from .res.N where role in me`role`name;
  tk:(); wt:`long$(); k:0;
  while[k<count N;
    n:N k; k+:1;
    at:"component ",(string n`comp),", the @needs on ",(string n`role),"'s ",n`arg;
    m:(where (n`provides) in/: .res.I[`provides]) except i;
    if[n`pair;m:m where (.res.I[`index] m)=me`index];
    if[(0=count m)&not n`optional;
      .res.failx[`unmet;`instances`capability`flag!(enlist me`name;n`provides;`$n`arg);at,": nothing in the stack provides ",(string n`provides)," for ",(string me`name),"; add a component that does, or make the flag optional ([",(n`arg),"] on its @param)"]];
    if[(not n`many)&1<count m;
      .res.failx[`ambiguous;`instances`capability`flag!(me[`name],.res.I[`name] m;n`provides;`$n`arg);at,": ",(string count m)," instances provide ",(string n`provides)," (",(.res.list .res.I[`name] m),") for ",(string me`name),"; give its @param a list type ({long[]}) to take them all"]];
    .res.W,:enlist `name`arg`provides`flow`from!(me`name;n`arg;n`provides;n`flow;.res.I[`name] m);
    if[count m;
      ps:.res.I[`port] m;
      if[any 0=count each ps;.res.fail at,": ",(.res.list .res.I[`name] m where 0=count each ps)," has no port"];
      tk,:(enlist n`arg),ps;
      ha:$["Port"~-4#n`arg;(-4_n`arg),"Host";""];
      if[(.res.mode~"service")&0<count ha;tk,:(enlist ha),.res.svc each .res.I[`name] m];
      if[n`wait;wt,:m]]];
  (tk;wt;distinct N`comp)};
.res.items:{[l] raze {$[99h=type x;$[.res.on x`cond;.res.xp each x`tokens;()];()~x;();enlist .res.xp .res.s x]} each l};   // a token is one argument
.res.envs:{[ev;e] $[99h=type e;ev,(key e)!.res.xp each .res.s each value e;ev]};
.res.build:{[i]
  me:.res.I i; r:.res.R me`r; nm:string me`name; nf:.res.fill i;
  xk:.res.xk i; ld:raze .res.X[`load] xk; ev:(`symbol$())!();
  if[count ld;ev[`$"RA_EXT_",nm]:" " sv ld];
  if[count .res.cat;ev[`RA_EXT_ALL]:" " sv .res.cat];
  ev:.res.envs/[.res.envs[ev;r`env];.res.X[`env] xk];
  scr:r`script; if[not (first scr) in "$/";scr:"$RA_HOME/",scr];
  sf:.res.env`S_FLAG;
  cmd:("q";scr),$[count me`token;("-p";me`token);()],.res.items[r`args],(nf 0),(raze .res.items each .res.X[`args] xk),
    ("-s";sf),$[.res.on`TLS_MODE;("-E";.res.env`TLS_MODE);()],("-procName";nm);
  wt:.res.I[`name] asc distinct (nf 1) except i;
  // what it writes: its role's directories and every applied extension row's; and the code it runs
  wr:distinct r[`writes],raze .res.X[`writes] xk;
  rd:(distinct r[`reads],raze .res.X[`reads] xk) except wr;           // a writer of a directory is not its reader
  `cmd`wait`env`from`load`settings`writes`reads`code!(.res.s each cmd;wt;ev;distinct (r`comp),(nf 2),.res.X[`comp] xk;ld;
    .res.settingsOf[r`script;ld];wr;rd;(enlist .needs.abs[.res.home;r`script]),asc distinct .needs.abs[.res.home] each ld)};

// ---- the capability map (-show capabilities, and stack.json's capabilities) ------------------------------
.res.W:(); .res.repl:();                                                 // each need's matches; each replacement
// a capability's meaning: its @capability in a file of a role that provides it (the header, scanned in plain q)
.res.meaning:{[k] fs:.needs.abs[.res.home] each exec script from .res.R where k in/: provides;
  fs,:raze {.needs.abs[.res.home] each x} each (.res.X`load) where {[k;r] $[10h=type r;0b;any (),r in exec name from .res.R where k in/: provides]}[k] each .res.X`role;
  m:raze {[k;f] .needs.capability[k] .needs.header .needs.lines f}[k] each distinct fs where 0<count each fs; $[count m;first m;""]};
// how replacements changed a capability's providers, in words
.res.replNote:{[k] if[0=count .res.repl;:""];
  "; " sv raze {[k;r] o:k in r`old; n:k in r`new; w:(string r`name)," is ",(string r`by),"'s replacement of ",(string r`was),"'s";
    $[o&n;enlist w;o;enlist w,", which provided it: the replacement doesn't";n;enlist w,", which didn't provide it";()]}[k] each .res.repl};
.res.capmap:{[T]
  ex:(T`name)!T`expose; W:$[count .res.W;.res.W;()];
  ks:distinct (raze .res.I`provides),$[count W;W`provides;`symbol$()];
  {[ex;W;k] pv:.res.I[`name] where k in/: .res.I`provides;
    w:$[count W;W where k=W`provides;()];
    nb:{(string x`name)," ",x`arg} each w;
    // flow, one per neededBy entry: which way data moves along that need (pull: provider to needer)
    `capability`providers`neededBy`flow`external`meaning`note!(k;pv;nb;$[count w;w`flow;`symbol$()];any ex[pv] in `loopback`public;.res.meaning k;.res.replNote k)}[ex;W] each ks};

// ---- validation ------------------------------------------------------------------------------------------
.res.validate:{[res]
  .res.res:res;
  I:.res.I; who:{[i] (string .res.I[`name] i)," (",(string .res.R[`comp] .res.I[`r] i),")"};
  // two instances on one port ("rp," reuse ports are exempt)
  k:where (0<count each I`port)&not (I`token) like "rp,*";
  ky:(I[`host] k),'":",'I[`port] k; d:where 1<count each g:group ky;
  if[count d;p:k g first d;
    .res.failx[`port;enlist[`instances]!enlist I[`name] p 0 1;"instances ",(who p 0)," and ",(who p 1)," both bind port ",(I[`port] p 0),"; give one of them another port"]];
  // a reader needs a writer: a shared directory is state some instance in the stack produces
  wv:distinct raze {[res;i] .res.env each res[i]`writes}[res] each til count I;
  rv:raze {[res;i] {[i;s] (i;s;.res.env s)}[i] each res[i]`reads}[res] each til count I;
  if[count rv; rv:rv where 0<count each rv[;2]];
  if[count b:where not (rv[;2]) in wv; x:rv first b;
    .res.failx[`reader;`instances`setting!(enlist I[`name] x 0;x 1);"instance ",(who x 0)," reads the directory ",(x 2)," (",(string x 1),"), which no instance in the stack writes; a shared directory needs a writer: add the component whose role writes it, or drop the read"]];
  // every writer of a directory runs the same code (its script and extension files): that code decides which of
  // them writes when, as the TP's promotion of one RDB does. Writers running different code are refused.
  w:raze {[res;i] {[i;v] (i;v;.res.env v)}[i] each res[i]`writes}[res] each til count I;
  if[0=count w;:(::)];
  w:w where 0<count each w[;2];
  cd:{[res;i] res[i]`code}[res];
  d:where 1<count each distinct each (cd each w[;0]) group w[;2];
  if[count d;p:w (group w[;2]) first d; c:cd each p[;0]; j:first where not c~\:first c;
    rp:{h:.res.home,"/"; $[h~(count h)#x;(count h)_x;x]};             // a path from the repo root
    sh:{[rp;c] (rp first c),$[1<count c;" + ",", " sv rp each 1_c;""]}[rp];
    .res.failx[`writers;`instances`setting!(I[`name] p[0;0],p[j;0];p[0;1]);"instances ",(who p[0;0])," and ",(who p[j;0])," both write the directory ",(p[0;2]),
      " (",(string p[0;1]),", ",(string p[j;1]),") but run different code (",(sh first c),"; ",(sh c j),
      "); every writer of a directory runs the same code, which decides which of them writes when: give them the same script and extension files, or let one of them write it"]]};

// start order: a topological order over the waits, stack order breaking ties
.res.order:{[res]
  .res.res:res;
  nm:.res.I`name; deps:nm?res`wait; done:`long$();
  while[(count done)<count nm;
    left:(til count nm) except done;
    ok:left where {[dn;d] all d in dn}[done] each deps left;
    if[0=count ok;.res.failx[`cycle;enlist[`instances]!enlist nm left;"the instances ",(.res.list nm left)," wait for each other; mark one of their @needs nowait"]];
    done,:first ok];
  done};

// $VAR expansion inside pass-through values (strings, lists, dicts)
.res.xpv:{[v] t:type v; $[t=10h;.res.xp v;t=99h;(key v)!.res.xpv each value v;(t=0h)&0<count v;.res.xpv each v;v]};
.res.wr:{[p;l] $[count l;(hsym `$p) 0: l;system "printf '' > \"",p,"\""]};

// the resolved stack's rows, in the order ord, with the deployment columns after overrides
.res.mkT:{[res;ord]
  ov:{[c] {[c;i] o:.res.ob[c;i]; $[not null o;.res.X[c] o;c in cols .res.R;.res.R[c] .res.I[`r] i;()]}[c] each til count .res.I} each .res.OV;
  T:`name`role`index`port`token`host`expose`from`load`cmd`wait`env`settings`provides`writes`reads!
    (.res.I`name;.res.I`role;.res.I`index;.res.I`port;.res.I`token;.res.I`host;ov 2;res`from;res`load;res`cmd;res`wait;res`env;res`settings;
     .res.I`provides;res`writes;res`reads);
  (T,(.res.OV except `expose)!ov 0 1 3 4 5)@\:ord};

// stack.json's text for the resolved table T (a refusal's "stack" is the same object, as far as it got)
.res.stackJson:{[T]
  rv:.res.decl where 0<count each .res.env each .res.decl;
  rm:{[m;x] m[x`name]:x`was; m}/[(`symbol$())!`symbol$();.res.repl];     // role -> the component whose role it replaced
  rp:{[rm;r] $[r in key rm;string rm r;""]}[rm];
  js:{[T;rv;rp;i] r:T[;i]; d:`name`role`port`token`svc`expose`from`load`after`env`cmd!
      (r`name;r`role;$[count r`port;"J"$r`port;0N];r`token;.res.svc r`name;r`expose;r`from;r`load;r`wait;r`env;r`cmd);
    if[not null r`index;d[`index]:r`index]; if[count r`host;d[`host]:r`host];
    if[count s:rv inter r`settings;d[`settings]:s];                      // the stack's settings it reads, in stack.env order
    if[count q:rp r`role;d[`replaces]:q];                                // the component whose role this one replaced
    p:`provides`writes`reads`mounts`ready`resources`placement`image; v:.res.xpv each r p;
    k:where 0<count each v; .j.j d,p[k]!v k}[T;rv;rp] each til count T`name;   // after expansion: an unset image setting is no image
  "{\"instances\":[",(",\n" sv js),"],\"env\":",(.j.j rv!.res.env each rv),
    ",\"capabilities\":",(.j.j .res.C),",\"hostMode\":",(.j.j .res.mode),",\"components\":",(.j.j string 1_.res.comps),",\"modules\":",(.j.j string .res.mods),",\"extras\":",(.j.j .res.extras),",\"addons\":",(.j.j .res.addons),"}"};

// refusal.json: kind, the message, the facts the refusal knows, and the stack as far as it got
.res.refuse:{[k;m;x]
  if[0=count .res.out;:(::)];
  st:@[{[]
      n:$[`I in key `.res;count .res.I;0]; if[0=n;:"{\"instances\":[],\"env\":{},\"capabilities\":[],\"components\":[]}"];
      res:$[`res in key `.res;.res.res;n#enlist `cmd`wait`env`from`load`settings`writes`reads`code!(();`symbol$();(`symbol$())!();`symbol$();();`symbol$();();();())];
      if[not `ob in key `.res;.res.ob:.res.OV!(count .res.OV)#enlist n#0N];
      T:$[`T in key `.res;.res.T;.res.mkT[res;til n]]; .res.C:@[.res.capmap;T;{()}]; .res.stackJson T};();
    {[e] "{\"instances\":[],\"env\":{},\"capabilities\":[],\"components\":[]}"}];
  f:{[k;v] ",\"",k,"\":",.j.j v};
  j:"{\"kind\":",(.j.j string k),",\"message\":",.j.j x;
  j,:raze {[f;m;k] $[k in key m;f[string k;$[(type m k) in -11 11h;string m k;m k]];""]}[f;m] each `instances`setting`capability`flag`component`addon`dir`fix`componentCore`core`note;
  j,:",\"stack\":",st,"}";
  .[{system "mkdir -p \"",x,"\""; system "rm -f \"",x,"/stack.json\" \"",x,"/stack.tsv\" \"",x,"/stack.env\"";   // a refused stack leaves no stack
      .res.wr[x,"/refusal.json";enlist y]};(.res.out;j);{[e] -2 "refusal.json: ",e}]};

.res.main:{[]
  a:.Q.opt .z.x; show_:`show in key a;
  if[(`out in key a)&10h=type first a`out;.res.out:first a`out];
  opt:{[a;k] $[k in key a;{x where 0<count each x} raze "," vs' a k;()]}[a];   // -k a,b c -> ("a";"b";"c")
  if[not show_|(`out in key a)|`contract in key a;
    .res.fail "usage: q core/scripts/resolve.q [-show] [-out <dir>] [-components c,..|all] [-extra dirs] [-scale n] [-hostMode local|service]"];
  home:.res.g `RA_HOME;
  if[0=count home;                                         // core/scripts/resolve.q -> the repo root
    f:string .z.f; if[not "/"=first f;f:(first system "pwd"),"/",f];
    home:{(last where x="/")#x}/[3;f]];
  .res.home:home; .res.ld home,"/core/scripts/needs.q";
  .res.contractOnly:`contract in key a;
  .res.mode:$[count m:opt`hostMode;first m;"local"];
  if[not .res.mode in ("local";"service");.res.fail "-hostMode must be local or service (got ",.res.mode,")"];
  // components: core, the requires closure of -components in dependency order, then each -extra dir
  core:raze read0 hsym `$home,"/core/VERSION"; core:core where not core in " \t";
  .res.loadc[`core;home,"/core/component.q";"$RA_HOME/core";core];
  .res.comps:`core,.res.comps;
  // `all may stand alone or appear in the list: every attachable component, then the others named
  cs:`$opt`components; if[`all in cs;cs:distinct (.res.allc home),cs except `all];
  .res.addc[home;core] each cs;
  xs:opt`extra;
  .res.extras:xs:{$["/"=first x;x;(first system "pwd"),"/",x]} each {$["/"=last x;-1_x;x]} each xs;   // absolute
  .res.addons:(`symbol$())!();                                          // each add-on in the stack -> its directory
  {[home;core;x] f:x,"/component.q"; nm:`$last "/" vs x;
    // an add-on that is refused as it loads is left out (.res.failx), and the stack resolves on without it
    .res.soft:not .res.contractOnly; .res.cur:`name`dir!(nm;x);
    nr:.[{[nm;f;x;core] if[not .res.exists f;.res.failx[`missing;()!();"extra component directory ",x," has no component.q"]];
        .res.loadc[nm;f;x;core]};(nm;f;x;core);{[e] if[not e~"resolve: deferred";'e]; ()}];
    if[()~nr;.res.man:(enlist .res.cur`name)_.res.man];
    .res.soft:0b; .res.cur:();
    if[()~nr;:(::)];
    .res.addons[nr 0]:x;
    if[(c:nr 0) in .res.comps;.res.fail "extra component ",x," is named ",(string c),", as a component already in the stack; give it another .comp.name"];
    .res.addc[home;core] each nr 1; .res.comps,:c}[home;core] each xs;
  // settings: RA_HOME stays symbolic; each component's plain defaults, the scale, then the computed defaults
  if[count opt`env;.res.fail "-env is gone: source the file before calling the resolver (stack.sh -e does), so its exports override the defaults"];
  .res.V[`RA_HOME]:"$RA_HOME"; .res.src[`RA_HOME]:`core;
  .res.plain each .res.comps; .res.schemas[];
  if[count sc:opt`scale;.res.V[`RA_SCALE]:first sc; .res.src[`RA_SCALE]:`$"-scale"];
  if[0=count .res.env`RA_SCALE;.res.V[`RA_SCALE]:"1"];
  if[0=count .res.env`S_FLAG;.res.V[`S_FLAG]:"0"];
  .res.V[`RA_COMPONENTS]:" " sv string 1_.res.comps;
  .res.computed each .res.comps;
  // the stack's tables: each component's, in component order
  o:{[c;t] raze {[c;t;x] select from t where comp=x}[c;t] each c}[.res.comps];
  R:o .res.TABS`roles; .res.N:o .res.TABS`needs; .res.X:o .res.TABS`extend;
  if[count ct:opt`contract;.res.R:R; .res.ld home,"/core/scripts/catalog.q"; .cat.contract first ct; exit 0];
  // a replacement takes the place of the earlier role of its name, and drops the needs declared before it
  ci:{.res.comps?x};
  k:0;
  while[k<count R;
    if[R[`replace] k;
      nm:R[`name] k; e:first where nm=R`name;
      if[e=k;.res.fail .res.at[R[`comp] k;`roles;R[`row] k;string nm],": replaces ",(string nm)," but nothing before it declares that role; set replace 0b"];
      .res.N:delete from .res.N where role=nm, (ci comp)<ci R[`comp] k;
      .res.repl,:enlist `name`was`by`old`new!(nm;R[`comp] e;R[`comp] k;R[`provides] e;R[`provides] k);
      R[e]:R k; R:R _ k; k-:1];
    k+:1];
  if[count d:where 1<count each g:group R`name;
    p:g first d;
    .res.fail .res.at[R[`comp] p 1;`roles;R[`row] p 1;string R[`name] p 1],": the role ",(string R[`name] p 0)," is already declared by ",(string R[`comp] p 0),"; rename it, or set replace 1b to replace it"];
  if[count b:where not (R`expose) in .res.EXPOSE;.res.fail .res.at[R[`comp] b 0;`roles;R[`row] b 0;string R[`name] b 0],": expose must be one of ",.res.list .res.EXPOSE];
  if[count b:where not ((.res.X`expose) in .res.EXPOSE)|null .res.X`expose;.res.fail .res.at[.res.X[`comp] b 0;`extend;.res.X[`row] b 0;""],": expose must be one of ",.res.list .res.EXPOSE];
  if[count b:where (null .res.N`provides)|0=count each .res.N`arg;.res.fail .res.at[.res.N[`comp] b 0;`needs;.res.N[`row] b 0;""],": a need names its flag (arg) and what it needs (provides)"];
  .res.R:R;
  // instances: one row per instance, before extensions bind
  // -scale with nothing to scale: said once, not refused (the same options then work with a scaling component)
  if[(count opt`scale)&all null R`scale;-2 "resolve: warning: -scale ",(first opt`scale)," has no effect: no role in this stack scales"];
  I:.res.expand R;
  pt:{[R;r;i] .res.port[R[`port] r;i;.res.at[R[`comp] r;`roles;R[`row] r;string R[`name] r]]}[R]'[I`r;I`index];
  hs:$[.res.mode~"service";.res.svc each I`name;(count I)#enlist ""];
  .res.I:update token:pt[;0], port:pt[;1], provides:R[`provides] r, host:hs from I;
  .res.bind[];
  res:.res.build each til count .res.I;
  .res.validate[res];
  ord:.res.order res;
  // the resolved stack: one row per instance, in start order, with the deployment columns after overrides
  T:.res.mkT[res;ord];
  .res.T:T;
  .res.C:.res.capmap T;
  if[count .res.deferred;.res.failx . .res.deferred];                   // an add-on was refused: the stack without it
  if[show_;system "c 2000 2000"; $[(enlist "capabilities")~a`show;
    show {x[`providers]:" " sv string x`providers; x[`neededBy]:", " sv x`neededBy; x[`flow]:", " sv string x`flow; `capability`external`providers`neededBy`flow`meaning`note#x} each .res.C;
    (enlist "settings")~a`show;
    [ks:.res.decl,`RA_SCALE`S_FLAG`RA_COMPONENTS; show flip `setting`value`source!(ks;`$.res.env each ks;{$[null s:.res.src x;$[count .res.g x;`env;`resolver];s]} each ks)];
    show `name`role`port`expose`image`from`load`cmd#update cmd:" " sv' cmd, image:`$.res.xp each image from flip T]];
  if[not `out in key a;:(::)];
  od:first a`out; US:.res.US;
  system "mkdir -p \"",od,"\"";
  system "rm -f \"",od,"/refusal.json\"";                              // a stack that resolves leaves no refusal
  .res.wr[od,"/stack.tsv";"\t" sv' flip (string T`name;T`port;US sv' string T`wait;{.res.US sv {(string x),"=",y}'[key x;value x]} each T`env;US sv' T`cmd;
    {.res.US sv .res.s each .res.xpv x} each T`ready)];                 // READY: kind and value, $VAR expanded
  // The stack's runtime settings: every name a .comp.defaults declares, set. stack.env holds them all, for the
  // bash runner and the tools that run beside a stack; each instance's `settings (in stack.json) are the ones
  // its files name with @env, which is all a renderer gives its container. $RA_HOME in a value is still symbolic.
  rv:.res.decl where 0<count each .res.env each .res.decl;
  // An extension of a name no instance has is for a tool run on demand beside the stack (BATCH, run by
  // batch-load.sh): stack.env carries its RA_EXT_<NAME>, and RA_EXT_ALL, which `stack.sh env` hands the tool.
  tl:raze {[x] $[(.res.ok x`when)&not 10h=type x`role;{[x;n] (n;x`load)}[x] each .res.syms[x`role] except .res.I[`role],.res.I`name;()]} each .res.X;
  tl:tl where not (string tl[;0]) like "*_N";
  te:{[tl;n] "RA_EXT_",(string n),"="," " sv raze tl[where n=tl[;0];1]}[tl] each distinct tl[;0];
  if[count .res.cat;te,:enlist "RA_EXT_ALL="," " sv .res.cat];
  .res.wr[od,"/stack.env";({(string x),"=",.res.env x} each rv),te];
  // KDB-X modules the components declare: checked by whatever runs the stack, on the host that runs it
  .res.wr[od,"/stack.modules";string .res.mods];
  top:.res.stackJson T;
  .res.wr[od,"/stack.json";enlist top];};

// An internal error is the resolver's own fault and is always printed. When an add-on was refused before it, that
// refusal stays the record and the first line printed (the fault may follow from the add-on's absence), and the
// record carries the error as its `note.
.res.safe:{[] if[count .res.g `RES_DEBUG;.res.main[];exit 0];
  @[.res.main;(::);{[e]
    if[count d:.res.deferred; .res.refuse[d 0;d[1],(enlist `note)!enlist "internal error: ",e;d 2]; -2 "resolve: ",d 2];
    -2 "resolve: internal error: ",e; exit 1}];
  exit 0};
.res.safe[];
