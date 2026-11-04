// core/scripts/resolve.q — the stack resolver (ADDONS.md; tests/resolver/FORMAT.md).
//
//   q core/scripts/resolve.q [-show [settings]] [-out <dir>] [-components c,...|all] [-extra dir,...]
//                            [-scale n] [-hostMode local|service]
//
// Loads core/component.q, each component's component.q (the -components closure over .comp.requires, then
// each -extra dir) and unions their .comp.roles, .comp.needs and .comp.extend tables in that order. Then it
// composes the settings (each .comp.defaults, overridden by the environment), expands every instance, fills
// its needs, binds the extensions, validates, and writes stack.tsv, stack.env, stack.prepare, stack.modules
// and stack.json into <dir>; -show prints the resolved stack (-show settings, the settings and their source).
// Exits 0, or 1 with "resolve: <message>" on stderr.

.res.fail:{-2 "resolve: ",x; exit 1};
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
// a token that is a single $VAR is word-split, as bash does unquoted; any other token is expanded whole
.res.tokvar:{[t] v:1_t; $[("$"=first t)&(0<count v)&(all v in .res.nc)&not (first v) in .Q.n;`$v;`]};
.res.tok:{[t] v:.res.tokvar t; $[null v;enlist .res.xp t;.res.split .res.env v]};

// ---- settings: each component's .comp.defaults, overridden by the environment (ADDONS.md, Settings) -------
.res.decl:`symbol$();                                                   // declared names, in order: stack.env
.res.src:(`symbol$())!`symbol$();                                       // where each value came from: `env or a component
.res.isfn:{(type x) within 100 112h};
// the environment, or else the first component's string default ($VAR expanded); functions wait for .res.computed
.res.plain:{[c] d:.res.man[c]`defaults; .res.decl:distinct .res.decl,key d;
  {[c;d;n] if[n in key .res.V;:(::)];
    $[count e:.res.g n;[.res.V[n]:e;.res.src[n]:`env];not .res.isfn d n;[.res.V[n]:.res.xp d n;.res.src[n]:c];::]}[c;d] each key d};
// a function default, after every plain one, in component order; the environment still wins
.res.computed:{[c] d:.res.man[c]`defaults;
  {[c;d;n] if[(not .res.isfn d n)|`env~.res.src n;:(::)];
    .res.V[n]:@[{r:.res.s x[]; $[10h=type r;r;'"it returned no string"]};d n;
      {[c;n;e] .res.fail "component ",(string c),", .comp.defaults ",(string n),": its function failed ('",e,"); make it return a string"}[c;n]];
    .res.src[n]:c}[c;d] each key d};

// ---- components: each component.q is plain tables -------------------------------------------------------
// The columns of each table and their defaults. An extension's mounts, ready, expose, resources and
// placement override the role row's (a role has no resources or placement of its own); unset is empty.
.res.COLS:`roles`needs`extend!(
  `name`script`port`args`provides`expose`scale`writes`mounts`ready`env`replace!
    (`;"";`;();`symbol$();`internal;`;`symbol$();();();();0b);
  `role`arg`provides`many`optional`pair`wait!(`;"";`;0b;0b;0b;1b);
  `role`load`args`env`when`mounts`ready`expose`resources`placement!(`;();();();`;();();`;();()));
.res.OV:`mounts`ready`expose`resources`placement;
.res.EXPOSE:`internal`loopback`public;
.res.when:{[c;t] `tag`cond`tokens!(`when;c;.res.strs t)};               // a conditional argument: c is a setting name
.res.fn:{$[.res.isfn x;1b;(t:type x) in 0 98 99h;any .res.fn each $[t=0h;x;t=99h;value x;value flip x];0b]};  // a lambda, at any depth
.res.litems:{$[(type x) in 10 -10 99h;enlist x;x]};                     // an args cell -> its items
// Prepare steps take {[i;s]} lambdas: the one exemption from the no-lambda rule, as ticket 12 deletes prepare.
.res.P:();
.res.prepare:{[d] .res.P,:enlist (.res.from;d)};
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
  f:$[k=`roles;`script`provides`writes`mounts`args!(.res.s;.res.syms;.res.syms;.res.strs;.res.litems);
    k=`needs;(enlist `arg)!enlist .res.s;
    `load`mounts`args`when!(.res.strs;.res.strs;.res.litems;{$[10h=type x;`$x;x]})];
  {[t;c;f] @[t;c;f each]}/[t;key f;value f]};

.res.TABS:`roles`needs`extend!3#enlist ();
.res.comps:`symbol$(); .res.mods:`symbol$(); .res.man:(`symbol$())!(); .res.cat:();
.res.semver:{[v] p:"." vs v; (3=count p)&all {(0<count x)&all x in .Q.n} each p};
// load one component.q, check its core version, take its tables; returns its .comp.requires
.res.loadc:{[c;f;dir;core]
  .comp.name:`; .comp.core:""; .comp.requires:.comp.modules:`symbol$(); .comp.catalog:();
  .comp.roles:.comp.needs:.comp.extend:(); .comp.defaults:(enlist `)!enlist (::);  // general, so .comp.defaults[`X]:"1" stays a list
  .comp.dir:dir; .res.from:c; .res.ld f;
  if[not null .comp.name;if[(dir like "$RA_HOME/*")&not c=.comp.name;.res.fail f,": .comp.name must be its directory's name, ",string c]; c:.comp.name];
  cc:.res.s .comp.core;
  if[not .res.semver cc;.res.fail "component ",(string c),": ",f," lacks a semver .comp.core:\"x.y.z\" (the core it was written against)"];
  if[not (first "." vs cc)~first "." vs core;
    .res.fail "component ",(string c)," was written against core ",cc," but this core is ",core,"; update it for core ",core];
  d:.comp.defaults; if[99h=type d;d:(key[d] except `)#d]; if[not (99h=type d)&11h=type key d;.res.fail "component ",(string c),": .comp.defaults is not a dictionary; write it as `NAME`NAME!(\"value\";{[] ...})"];
  if[count b:where not ((type each value d) in -10 10h)|.res.isfn each value d;
    .res.fail "component ",(string c),", .comp.defaults ",(string first key[d] b),": a default is a string or a niladic function; write it as \"",(.res.s d first key[d] b),"\""];
  .res.man[c]:`requires`modules`dir`defaults`catalog!(.res.syms .comp.requires;.res.syms .comp.modules;dir;{$[.res.isfn x;x;.res.s x]} each d;.res.strs .comp.catalog);
  // (not ,: which, on a table, insists the new rows have the old rows' column types)
  .res.TABS:.res.TABS,'.res.table[c]'[key .res.TABS;(.comp.roles;.comp.needs;.comp.extend)];
  .res.cat,:.res.strs .comp.catalog;
  .res.mods:distinct .res.mods,.res.syms .comp.modules;
  (c;.res.syms .comp.requires)};
.res.addc:{[home;core;c]
  if[c in .res.comps,key .res.man;:(::)];
  f:home,"/components/",(string c),"/component.q";
  if[not .res.exists f;.res.fail "unknown component ",(string c)," (no components/",(string c),"/component.q)"];
  rq:last .res.loadc[c;f;"$RA_HOME/components/",string c;core];
  .res.addc[home;core] each rq;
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
// the instances an extension (or prepare) `role cell names: role or instance names, or "$SETTING" holding them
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
    at:.res.at[n`comp;`needs;n`row;(string n`role)," ",n`arg];
    m:(where (n`provides) in/: .res.I[`provides]) except i;
    if[n`pair;m:m where (.res.I[`index] m)=me`index];
    if[(0=count m)&not n`optional;
      .res.fail at,": nothing in the stack provides ",(string n`provides)," for ",(string me`name),"; add a component that does, or set optional 1b"];
    if[(not n`many)&1<count m;
      .res.fail at,": ",(string count m)," instances provide ",(string n`provides)," (",(.res.list .res.I[`name] m),") for ",(string me`name),"; set many 1b to take them all"];
    if[count m;
      ps:.res.I[`port] m;
      if[any 0=count each ps;.res.fail at,": ",(.res.list .res.I[`name] m where 0=count each ps)," has no port"];
      tk,:(enlist n`arg),ps;
      ha:$["Port"~-4#n`arg;(-4_n`arg),"Host";""];
      if[(.res.mode~"service")&0<count ha;tk,:(enlist ha),.res.svc each .res.I[`name] m];
      if[n`wait;wt,:m]]];
  (tk;wt;distinct N`comp)};
.res.items:{[l] raze {$[99h=type x;$[.res.on x`cond;raze .res.tok each x`tokens;()];()~x;();.res.tok .res.s x]} each l};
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
    ("-s";sf),(.res.tok "$TLS_FLAG"),("-procName";nm);
  wt:.res.I[`name] asc distinct (nf 1) except i;
  `cmd`wait`env`from`load!(.res.s each cmd;wt;ev;distinct (r`comp),(nf 2),.res.X[`comp] xk;ld)};

// ---- validation ------------------------------------------------------------------------------------------
.res.validate:{[]
  I:.res.I; who:{[i] (string .res.I[`name] i)," (",(string .res.R[`comp] .res.I[`r] i),")"};
  // two instances on one port ("rp," reuse ports are exempt)
  k:where (0<count each I`port)&not (I`token) like "rp,*";
  ky:(I[`host] k),'":",'I[`port] k; d:where 1<count each g:group ky;
  if[count d;p:k g first d;
    .res.fail "instances ",(who p 0)," and ",(who p 1)," both bind port ",(I[`port] p 0),"; give one of them another port"];
  // one writer per directory
  w:raze {[i] {[i;v] (i;v;.res.env v)}[i] each .res.R[`writes] .res.I[`r] i} each til count I;
  if[0=count w;:(::)];
  w:w where 0<count each w[;2];
  d:where 1<count each distinct each w[;0] group w[;2];
  if[count d;p:w (group w[;2]) first d; p:p (p[;0])?distinct p[;0];
    .res.fail "instances ",(who p[0;0])," and ",(who p[1;0])," both write the directory ",(p[0;2]),
      " (",(string p[0;1]),", ",(string p[1;1]),"); only one instance may write a directory"]};

// start order: a topological order over the waits, stack order breaking ties
.res.order:{[res]
  nm:.res.I`name; deps:nm?res`wait; done:`long$();
  while[(count done)<count nm;
    left:(til count nm) except done;
    ok:left where {[dn;d] all d in dn}[done] each deps left;
    if[0=count ok;.res.fail "the instances ",(.res.list nm left)," wait for each other; set wait 0b on one of their needs"];
    done,:first ok];
  done};

// $VAR expansion inside pass-through values (strings, lists, dicts)
.res.xpv:{[v] t:type v; $[t=10h;.res.xp v;t=99h;(key v)!.res.xpv each value v;(t=0h)&0<count v;.res.xpv each v;v]};
.res.wr:{[p;l] $[count l;(hsym `$p) 0: l;system "printf '' > \"",p,"\""]};

.res.prepSteps:{[]
  raze {[x] p:x 1; ar:p`args; wh:$[`when in key p;p`when;{[s] 1b}];
    if[not `role in key p;:$[wh .res.S;enlist (string p`op;$[100h=type ar;ar .res.S;.res.xp each ar]);()]];
    ix:.res.hit p`role; ix:ix where {[wh;i] wh[.res.I i;.res.S]}[wh] each ix;
    {[p;ar;i] (string p`op;$[100h=type ar;.res.strs ar[.res.I i;.res.S];.res.xp each ar])}[p;ar] each ix} each .res.P};

.res.main:{[]
  a:.Q.opt .z.x; show_:`show in key a;
  opt:{[a;k] $[k in key a;{x where 0<count each x} raze "," vs' a k;()]}[a];   // -k a,b c -> ("a";"b";"c")
  if[not show_|(`out in key a)|`catalog in key a;
    .res.fail "usage: q core/scripts/resolve.q [-show] [-out <dir>] [-components c,..|all] [-extra dirs] [-scale n] [-hostMode local|service]"];
  home:.res.g `RA_HOME;
  if[0=count home;                                         // core/scripts/resolve.q -> the repo root
    f:string .z.f; if[not "/"=first f;f:(first system "pwd"),"/",f];
    home:{(last where x="/")#x}/[3;f]];
  .res.mode:$[count m:opt`hostMode;first m;"local"];
  if[not .res.mode in ("local";"service");.res.fail "-hostMode must be local or service (got ",.res.mode,")"];
  // components: core, the requires closure of -components in dependency order, then each -extra dir
  core:raze read0 hsym `$home,"/core/VERSION"; core:core where not core in " \t";
  .res.loadc[`core;home,"/core/component.q";"$RA_HOME/core";core];
  .res.comps:`core,.res.comps;
  cs:`$opt`components; if[cs~enlist `all;cs:.res.allc home];
  .res.addc[home;core] each cs;
  xs:opt`extra;
  .res.extras:xs:{$["/"=last x;-1_x;x]} each xs;
  {[home;core;x] f:x,"/component.q";
    if[not .res.exists f;.res.fail "extra component directory ",x," has no component.q"];
    nr:.res.loadc[`$last "/" vs x;f;x;core];
    if[(c:nr 0) in .res.comps;.res.fail "extra component ",x," is named ",(string c),", as a component already in the stack; give it another .comp.name"];
    .res.addc[home;core] each nr 1; .res.comps,:c}[home;core] each xs;
  // settings: RA_HOME stays symbolic; each component's plain defaults, the scale, then the computed defaults
  if[count opt`env;.res.fail "-env is gone: source the file before calling the resolver (stack.sh -e does), so its exports override the defaults"];
  .res.V[`RA_HOME]:"$RA_HOME"; .res.src[`RA_HOME]:`core;
  .res.plain each .res.comps;
  if[count sc:opt`scale;.res.V[`RA_SCALE]:first sc; .res.src[`RA_SCALE]:`$"-scale"];
  if[0=count .res.env`RA_SCALE;.res.V[`RA_SCALE]:"1"];
  if[0=count .res.env`S_FLAG;.res.V[`S_FLAG]:"0"];
  .res.V[`RA_COMPONENTS]:" " sv string 1_.res.comps;
  .res.computed each .res.comps;
  // the stack's tables: each component's, in component order
  o:{[c;t] raze {[c;t;x] select from t where comp=x}[c;t] each c}[.res.comps];
  R:o .res.TABS`roles; .res.N:o .res.TABS`needs; .res.X:o .res.TABS`extend;
  if[count cat:opt`catalog;.res.R:R; .res.ld home,"/core/scripts/catalog.q"; .cat.write first cat; exit 0];
  // a replacement takes the place of the earlier role of its name, and drops the needs declared before it
  ci:{.res.comps?x};
  k:0;
  while[k<count R;
    if[R[`replace] k;
      nm:R[`name] k; e:first where nm=R`name;
      if[e=k;.res.fail .res.at[R[`comp] k;`roles;R[`row] k;string nm],": replaces ",(string nm)," but nothing before it declares that role; set replace 0b"];
      .res.N:delete from .res.N where role=nm, (ci comp)<ci R[`comp] k;
      R[e]:R k; R:R _ k; k-:1];
    k+:1];
  if[count d:where 1<count each g:group R`name;
    p:g first d;
    .res.fail .res.at[R[`comp] p 1;`roles;R[`row] p 1;string R[`name] p 1],": the role ",(string R[`name] p 0)," is already declared by ",(string R[`comp] p 0),"; rename it, or set replace 1b to replace it"];
  if[count b:where not (R`expose) in .res.EXPOSE;.res.fail .res.at[R[`comp] b 0;`roles;R[`row] b 0;string R[`name] b 0],": expose must be one of ",.res.list .res.EXPOSE];
  if[count b:where not ((.res.X`expose) in .res.EXPOSE)|null .res.X`expose;.res.fail .res.at[.res.X[`comp] b 0;`extend;.res.X[`row] b 0;""],": expose must be one of ",.res.list .res.EXPOSE];
  if[count b:where (null .res.N`provides)|0=count each .res.N`arg;.res.fail .res.at[.res.N[`comp] b 0;`needs;.res.N[`row] b 0;""],": a need names its flag (arg) and what it needs (provides)"];
  .res.R:R;
  // instances, then what prepare's lambdas see (until ticket 12): one row per instance before extensions bind
  I:.res.expand R;
  pt:{[R;r;i] .res.port[R[`port] r;i;.res.at[R[`comp] r;`roles;R[`row] r;string R[`name] r]]}[R]'[I`r;I`index];
  hs:$[.res.mode~"service";.res.svc each I`name;(count I)#enlist ""];
  .res.I:update token:pt[;0], port:pt[;1], provides:R[`provides] r, host:hs from I;
  .res.S:select name, role, index, provides from .res.I;
  .res.bind[];
  res:.res.build each til count .res.I;
  .res.validate[];
  ord:.res.order res;
  // the resolved stack: one row per instance, in start order, with the deployment columns after overrides
  ov:{[c] {[c;i] o:.res.ob[c;i]; $[not null o;.res.X[c] o;c in cols .res.R;.res.R[c] .res.I[`r] i;()]}[c] each til count .res.I} each .res.OV;
  T:`name`role`index`port`token`host`expose`from`load`cmd`wait`env`provides`writes!
    (.res.I`name;.res.I`role;.res.I`index;.res.I`port;.res.I`token;.res.I`host;ov 2;res`from;res`load;res`cmd;res`wait;res`env;
     .res.I`provides;.res.R[`writes] .res.I`r);
  T:(T,(.res.OV except `expose)!ov 0 1 3 4)@\:ord;
  .res.T:T;
  if[show_;system "c 2000 2000"; $[(enlist "settings")~a`show;
    [ks:.res.decl,`RA_SCALE`S_FLAG`RA_COMPONENTS; show flip `setting`value`source!(ks;`$.res.env each ks;{$[null s:.res.src x;$[count .res.g x;`env;`resolver];s]} each ks)];
    show `name`role`port`expose`from`load`cmd#update cmd:" " sv' cmd from flip T]];
  if[not `out in key a;:(::)];
  od:first a`out; US:.res.US;
  system "mkdir -p \"",od,"\"";
  .res.wr[od,"/stack.tsv";"\t" sv' flip (string T`name;T`port;US sv' string T`wait;{.res.US sv {(string x),"=",y}'[key x;value x]} each T`env;US sv' T`cmd)];
  // The stack's runtime settings: every name a .comp.defaults declares. q processes read
  // several with getenv (PROCESS_LOG_DIR, LOG_LEVEL, CATALOG_FILE, ...), so a target that does not inherit a
  // shell, such as a container, gets them from here. $RA_HOME in a value is still symbolic.
  rv:.res.decl where 0<count each .res.env each .res.decl;
  .res.wr[od,"/stack.env";{(string x),"=",.res.env x} each rv];
  steps:.res.prepSteps[];
  .res.wr[od,"/stack.prepare";{.res.US sv (enlist x 0),x 1} each steps];
  // KDB-X modules the components declare: checked by whatever runs the stack, on the host that runs it
  .res.wr[od,"/stack.modules";string .res.mods];
  js:{[T;i] r:T[;i]; d:`name`role`port`token`svc`expose`from`load`after`env`cmd!
      (r`name;r`role;$[count r`port;"J"$r`port;0N];r`token;.res.svc r`name;r`expose;r`from;r`load;r`wait;r`env;r`cmd);
    if[not null r`index;d[`index]:r`index]; if[count r`host;d[`host]:r`host];
    p:`provides`writes`mounts`ready`resources`placement; p:p where 0<count each r p;
    .j.j d,p!.res.xpv each r p}[T] each til count T`name;
  top:"{\"instances\":[",(",\n" sv js),"],\"prepare\":[",(",\n" sv {.j.j `op`args!x} each steps),"],\"env\":",(.j.j rv!.res.env each rv),
    ",\"hostMode\":",(.j.j .res.mode),",\"components\":",(.j.j string 1_.res.comps),",\"modules\":",(.j.j string .res.mods),",\"extras\":",(.j.j .res.extras),"}";
  .res.wr[od,"/stack.json";enlist top];};

.res.safe:{[] if[count .res.g `RES_DEBUG;.res.main[];exit 0]; @[.res.main;(::);{-2 "resolve: internal error: ",x; exit 1}]; exit 0};
if[0<count .z.x;.res.safe[]];
