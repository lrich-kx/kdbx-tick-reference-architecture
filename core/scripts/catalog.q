// core/scripts/catalog.q — writes CATALOG.md: what every component declares, as written.
//
//   q core/scripts/resolve.q -components all -catalog CATALOG.md -out <scratch dir>
//
// Loaded by resolve.q after it has read the manifests, the env files and every roles.q. It reads the
// declaration log (.res.L: kind, dict, component), the manifests (.res.man) and each setting's first
// declaration (.res.raw), never this run's environment, so the output is the same on every machine.

.cat.esc:{ssr[x;"|";"\\|"]};
.cat.c:{$[0=count x;"";"`" in x;"`` ",(.cat.esc x)," ``";"`",(.cat.esc x),"`"]};   // a code span
.cat.syms:{", " sv .cat.c each $[11h=abs type x;string (),x;.res.strs x]};   // symbols or strings
.cat.lam:{[f] t:string f; t:ssr[t;"\n";" "]; $[60<count t;(57#t),"...";t]};   // a predicate's source
.cat.s:{$[100h=type x;"computed";10h=type x;x;-11h=type x;string x;-10h=type x;enlist x;string x]};
.cat.comp:{[c] $[c~"core";"core";c like "/*";"(out of repo) ",last "/" vs c;c]};

// args: fixed tokens, conditional groups (.res.when) and computed items
.cat.arg:{[it]
  if[100h=type it;:"(computed)"];
  if[99h=type it;
    if[`tag in key it;
      cd:it`cond; w:$[-11h=type cd;"if $",string cd;"if ",.cat.lam cd];
      :"[",(" " sv $[100h=type it`tokens;enlist "(computed)";.res.strs it`tokens])," ",w,"]"]];
  .cat.s it};
.cat.args:{[a] $[100h=type a;"(computed)";0=count a;"";" " sv .cat.arg each .res.litems a]};

.cat.need:{[b]
  n:b 0;
  w:$[count n`tier;"tier ",", " sv string n`tier;", " sv string n`provides];
  a:$[count n`arg;n`arg;"env ",string n`env];
  fl:();
  if[n`many;fl,:enlist "many"];
  if[not n`required;fl,:enlist "optional"];
  if[`same=n`group;fl,:enlist "same group"];
  if[not n`wait;fl,:enlist "no wait"];
  (.cat.c a)," → ",w,$[count fl;" (",(", " sv fl),")";""]};
.cat.needs:{[nl] "<br>" sv .cat.need each nl};

.cat.sel:{[d]
  if[0=count d;:"every q instance"];
  "; " sv {[d;k] (string k)," ",.cat.syms d k}[d] each key d};

.cat.row:{[l] "| ",(" | " sv l)," |"};
.cat.table:{[h;rows] (.cat.row h;.cat.row (count h)#enlist "---"),.cat.row each rows};

// ---- sections ------------------------------------------------------------------------------------
.cat.L:{[k] .res.L where k=first each .res.L};

.cat.components:{[]
  cs:key .res.man;
  rows:{[c] m:.res.man c;
    (.cat.c string c;.cat.syms m`requires;.cat.syms m`modules;
     $[c in .res.nocontract;"none yet";"[roles.q](components/",(string c),"/roles.q)"])} each cs;
  rows:(enlist ("core";"";"";"[roles.q](core/roles.q)")),rows;
  .cat.table[("Component";"Requires";"KDB-X modules";"Contracts")] rows};

.cat.roleRow:{[r;from;grp]
  run:$[`q=r`kind;"q ",.cat.c r`script;
        `command=r`kind;"command ",.cat.c " " sv .res.strs r`command;
        "external (an address only)"];
  if[not `service=r`lifecycle;run,:" (",(string r`lifecycle),")"];
  nm:$[count grp;(string r`name),"<i>";string r`name];
  pv:();
  if[count r`provides;pv,:enlist .cat.syms r`provides];
  if[count r`tiers;pv,:enlist "tier ",.cat.syms r`tiers];
  ex:$[`public=r`expose;"public";""];
  wh:.cat.comp[from],$[r`replace;" (replaces ",(.cat.c string r`name),")";""],$[count grp;" (group ",grp,")";""];
  (.cat.c nm;wh;run;.cat.c .cat.s r`port;.cat.needs r`needs;"<br>" sv pv;.cat.syms r`writes;.cat.syms r`produces;ex)};

.cat.roles:{[]
  rows:{[e] .cat.roleRow[e 1;e 2;""]} each .cat.L`role;
  rows,:raze {[e] g:e 1; gl:(string g`name)," × ",$[100h=type g`count;"computed";.cat.c .cat.s g`count];
    {[e;gl;b] .cat.roleRow[b 0;e 2;gl]}[e;gl] each g`roles} each .cat.L`group;
  .cat.table[("Role";"Declared by";"Runs";"Port";"Needs";"Provides";"Writes";"Produces";"Expose")] rows};

.cat.declared:{[]
  rs:{x 1} each .cat.L`role; ms:raze {{x 0} each (x 1)`roles} each .cat.L`group;
  `name`role!(distinct (rs`name),{x`name} each ms; distinct (rs`role),{x`role} each ms)};
.cat.exts:{[]
  dc:.cat.declared[];
  rows:{[dc;e] x:e 1;
    add:();
    if[count x`files;add,:enlist $[`all=x`stage;"`RA_EXT_ALL` ";""],.cat.syms x`files];
    if[count a:.cat.args x`args;add,:enlist "args ",.cat.c a];
    if[count x`needs;add,:enlist .cat.needs x`needs];
    ks:{$[99h=type x;.cat.syms key x;"(computed)"]};
    if[count x`env;add,:enlist "env ",ks x`env];
    if[count x`set;add,:enlist "sets ",ks x`set];
    cd:$["{[i;s] 1b}"~string x`when;"";.cat.c .cat.lam x`when];
    sel:x`select; dead:any {[dc;sel;k] $[k in key sel;not any (.res.syms sel k) in dc k;0b]}[dc;sel] each `name`role;
    ap:$[(`all=x`stage)&0=count sel;"every q instance";.cat.sel sel],$[dead;" **(no declared role matches)**";""];
    (.cat.comp e 2;ap;"<br>" sv add;cd)}[dc] each .cat.L`ext;
  .cat.table[("Declared by";"Applies to";"Adds";"Only when")] rows};

.cat.changes:{[]
  rows:{[e] a:e 1; (.cat.comp e 2;"append";(.cat.c string a`var)," += ",(.cat.c a`value),$[count a`sep;" (separator ",(.cat.c a`sep),")";""])} each .cat.L`append;
  rows,:{[e] (.cat.comp e 2;string e 0;(.cat.c string (e 1)`name)," = ",.cat.c .cat.lam (e 1)`fn)} each .cat.L[`default],.cat.L`derive;
  rows,:{[e] p:e 1;
    on:$[(::)~p`select;"the stack";"each ",.cat.sel p`select];
    w:$[((::)~p`when)|"{[s] 1b}"~string p`when;"";" when ",.cat.c .cat.lam p`when];
    ar:$[100h=type p`args;.cat.c .cat.lam p`args;.cat.c " " sv p`args];
    (.cat.comp e 2;"prepare";(string p`op)," ",ar," for ",on,w)} each .cat.L`prepare;
  .cat.table[("Declared by";"Kind";"What")] rows};

// every name a selector or a need can use, with who offers it and who asks for it
.cat.vocab:{[]
  // (role dict; declared by) pairs: a list of bare same-keyed dicts would collapse into a table
  ps:{(x 1;x 2)} each .cat.L`role;
  ps,:raze {[e] {[e;b] (b 0;e 2;1b)}[e] each (e 1)`roles} each .cat.L`group;
  t:(`symbol$())!();                                         // name -> (what;offered;needed)
  add:{[t;nm;what;col;who] if[not nm in key t;t[nm]:(what;();())]; v:t nm; v[col]:distinct v[col],enlist who; t[nm]:v; t};
  k:0;
  while[k<count ps;
    r:ps[k] 0; who:(string r`name),$[3=count ps k;"<i>";""]; k+:1;
    j:0; while[j<count r`provides; t:add[t;(r`provides) j;"provides";1;who]; j+:1];
    j:0; while[j<count r`tiers; t:add[t;(r`tiers) j;"tier";1;who]; j+:1];
    j:0; while[j<count r`capabilities; t:add[t;(r`capabilities) j;"capability";2;who]; j+:1];
    nl:r`needs; j:0;
    while[j<count nl;
      n:(nl j) 0; j+:1;
      i:0; while[i<count n`provides; t:add[t;(n`provides) i;"provides";2;who]; i+:1];
      i:0; while[i<count n`tier; t:add[t;(n`tier) i;"tier";2;who]; i+:1]]];
  es:.cat.L`ext; k:0;
  while[k<count es;
    x:(es k) 1; who:"ext from ",.cat.comp (es k) 2; k+:1;
    sel:x`select;
    if[`provides in key sel;i:0;ps:.res.syms sel`provides;while[i<count ps;t:add[t;ps i;"provides";2;who];i+:1]];
    if[`tier in key sel;i:0;ps:.res.syms sel`tier;while[i<count ps;t:add[t;ps i;"tier";2;who];i+:1]];
    if[`capability in key sel;i:0;ps:.res.syms sel`capability;while[i<count ps;t:add[t;ps i;"capability";1;who];i+:1]];
    nl:x`needs; j:0;
    while[j<count nl;
      n:(nl j) 0; j+:1;
      i:0; while[i<count n`provides; t:add[t;(n`provides) i;"provides";2;who]; i+:1];
      i:0; while[i<count n`tier; t:add[t;(n`tier) i;"tier";2;who]; i+:1]]];
  ks:asc key t;
  rows:{[t;nm] v:t nm; (.cat.c string nm;v 0;", " sv v 1;", " sv v 2)}[t] each ks;
  .cat.table[("Name";"Kind";"Offered by";"Used by")] rows};

.cat.settings:{[]
  ns:key .res.raw;
  rows:{(.cat.c string x;.cat.c .res.raw x;.cat.comp .res.rawBy x)} each ns;
  .cat.table[("Setting";"Default, as written";"Declared by")] rows};

.cat.write:{[f]
  l:("# Catalogue";"";
     "Generated by `q core/scripts/resolve.q -components all -catalog CATALOG.md -out <dir>`; do not edit.";
     "`tests/resolver/catalog.sh` fails when this file is out of date. How to read it: [STACKS.md](STACKS.md).";"");
  if[count .res.nocontract;
    l,:enlist "Components with no `roles.q` yet (not composable by the resolver): ",.cat.syms[.res.nocontract],".";
    l,:enlist ""];
  l,:("## Components";""),.cat.components[],enlist "";
  l,:("## Roles";"";"`<i>` marks a group member: one instance per group index (`RDB_0`, `RDB_1`, …).";""),.cat.roles[],enlist "";
  l,:("## Vocabulary";"";"Every name a need or a selector can use. Reuse one before inventing another.";""),.cat.vocab[],enlist "";
  l,:("## Extensions";"";"What components add to roles they don't own.";""),.cat.exts[],enlist "";
  l,:("## Settings changes, defaults and prepare steps";""),.cat.changes[],enlist "";
  l,:("## Settings";"";"Every name the env files declare, with its default as written (`$RA_HOME` is the repo).";""),.cat.settings[];
  (hsym `$f) 0: l;
  -1 "catalogue: ",f};
