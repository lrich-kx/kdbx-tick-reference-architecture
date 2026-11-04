// core/scripts/resolve.q — the stack resolver (tests/resolver/FORMAT.md).
//
// Usage:  q core/scripts/resolve.q -out <dir> [-components c,...|all] [-scale n] [-env file] [-extra dir,...]
//                                   [-hostMode local|service|env]
//
// Expands -components through each component.q's requires (checking the core contract); composes the settings
// from -env, samples/env/core.env, each components/<c>/component.env and each <x>/component.env (FORMAT.md
// §1a); loads core/roles.q, components/<c>/roles.q and <x>/roles.q; resolves every instance's command
// line; validates; writes stack.tsv, stack.env, stack.prepare, stack.modules and stack.json into <dir>.
// Needs no shell setup. Exits 0, or 1 with "resolve: <message>" on stderr.
//
// Representation notes (q gotchas): a list of same-keyed dicts collapses into a table, so dicts that
// travel in lists are "boxed" as (dict;::). Instances live column-wise in the dict .res.C.

.res.fail:{-2 "resolve: ",x; exit 1};
.res.US:"c"$31;

// ---- small helpers ------------------------------------------------------------------------------
.res.g:{[v] r:getenv v; $[10h=type r;r;""]};
.res.s:{$[10h=type x;x;-10h=type x;enlist x;string x]};                 // anything -> string
.res.syms:{$[10h=type x;enlist `$x;0=count x;`symbol$();(),x]};         // anything -> symbol list
.res.strs:{$[10h=type x;enlist x;-10h=type x;enlist enlist x;0=count x;();.res.s each x]};
.res.bx:{(x;::)};
.res.gen:{1_(enlist (::)),x};
.res.nc:.Q.an,"_";
.res.E:(`symbol$())!();                                                 // appended settings (override .res.V)
.res.V:(`symbol$())!();                                                 // composed settings (the env files)
.res.env:{[v] if[10h=type v;v:`$v]; $[v in key .res.E;.res.E v;v in key .res.V;.res.V v;.res.g v]};
.res.envj:{"J"$.res.env x};
.res.svc:{[n] ssr[lower .res.s n;"_";"-"]};
.res.split:{x:" " vs x; x where 0<count each x};

// ${VAR}, $VAR and ${VAR:-default} expansion from the composed env
.res.xp:{[s]
  r:""; i:0; n:count s;
  while[i<n;
    c:s i; j:i+1; done:0b;
    if[(c="$")&j<n;
      if["{"=s j;
        k:s?"}";
        if[k<n;
          spec:(j+1)_k#s;
          p:spec ss ":-"; o:2;
          if[0=count p;p:spec ss "-"; o:1];                       // ${VAR-d} reads as ${VAR:-d}: getenv has no "unset"
          v:$[count p;(first p)#spec;spec];
          d:$[count p;(o+first p)_spec;""];
          val:.res.env `$v;
          r,:$[count val;val;d]; i:k+1; done:1b]];
      if[(not done)&(s[j] in .res.nc)&not s[j] in .Q.n;
        m:j; while[(m<n)&s[m] in .res.nc; m+:1];
        r,:.res.env `$(m-j)#j _s; i:m; done:1b]];
    if[not done; r,:c; i+:1]];
  r};

// the variable name when the whole token is a single $VAR / ${VAR}, else null
.res.tokvar:{[t]
  n:count t;
  if[n<2;:`$""];
  if[not "$"=t 0;:`$""];
  if["{"=t 1;
    if[not "}"=last t;:`$""];
    v:2_-1_t;
    if[(0<count v)&(all v in .res.nc)&not (first v) in .Q.n;:`$v];
    :`$""];
  v:1_t;
  if[(all v in .res.nc)&not (first v) in .Q.n;:`$v];
  `$""};
.res.tok:{[t] v:.res.tokvar t; $[null v;enlist .res.xp t;.res.split .res.env v]};   // -> list of strings

// ---- registries --------------------------------------------------------------------------------
.res.DEF:`name`role`kind`script`command`port`portToken`host`args`needs`tiers`provides`writes`produces`env`after`lifecycle`expose`files`ready`placement`resources`image`capabilities`schedule`user`extraPorts`replace!(`;`;`q;"";();"";"";`;();();`symbol$();`symbol$();`symbol$();`symbol$();()!();();`service;`internal;();();();();();();();"";();0b);
.res.KS:((key .res.DEF) except `replace),`index`group;
.res.NK:`arg`tier`provides`many`required`group`hostArg`wait`env;
.res.DEFN:`arg`tier`provides`many`required`group`hostArg`wait`env!("";`symbol$();`symbol$();0b;1b;`any;`;1b;`);
.res.SK:`name`role`kind`tier`provides`capability;
.res.EK:`select`when`files`stage`args`needs`env`set;
.res.PTK:`expose`placement`resources`image`files`ready`schedule`user`extraPorts;
.res.OPS:`mkdir`link`rm`unlink;
.res.D:();
.res.reg:{[t;d] .res.D,:enlist (t;d)};
// every declaration as written, with the component it came from (the catalogue reads this, not .res.D)
.res.L:(); .res.from:"core";
.res.note:{[k;d] .res.L,:enlist (k;d;.res.from)};
.res.mode:"local";
.res.dir:"";

.res.list:{[l] "," sv string l};

// any shape -> list of boxed dicts
.res.dicts:{[x]
  t:type x;
  if[t=99h;:enlist (x;::)];
  if[t=98h;:{[tb;i] (tb i;::)}[x] each til count x];
  if[(t=0h)&0=count x;:()];
  if[t=0h;:raze .res.dicts each x];
  .res.fail "expected a dict (or list/table of dicts), got type ",string t};

.res.nsel:{[who;d]
  if[not 99h=type d;.res.fail who,": selector must be a dict"];
  bad:(key d) except .res.SK;
  if[count bad;.res.fail who,": unknown selector key ",.res.list[bad]," (allowed: ",.res.list[.res.SK],")"];
  d};

.res.nneeds:{[who;x]
  bs:.res.dicts x; out:(); k:0;
  while[k<count bs;
    d:(bs k) 0;
    bad:(key d) except .res.NK;
    if[count bad;.res.fail who,": need has unknown selector key ",.res.list[bad]," (allowed: ",.res.list[.res.NK],")"];
    n:.res.DEFN,d;
    n[`tier]:.res.syms n`tier; n[`provides]:.res.syms n`provides;
    n[`arg]:.res.s n`arg;
    if[0=count (n`tier),n`provides;.res.fail who,": need ",n[`arg]," names neither tier nor provides"];
    if[(0=count n`arg)&null n`env;.res.fail who,": need has neither arg nor env"];
    out,:enlist (n;::);
    k+:1];
  out};

.res.nrole:{[d]
  if[not 99h=type d;.res.fail "role definition must be a dict"];
  if[not `name in key d;.res.fail "role definition has no name"];
  nm:`$.res.s d`name;
  who:"role ",string nm;
  bad:(key d) except key .res.DEF;
  if[count bad;.res.fail who,": unknown role key ",.res.list bad];
  r:.res.DEF,d;
  r[`name]:nm;
  if[null r`role;r[`role]:nm];
  if[not r[`kind] in `q`command`external;.res.fail who,": kind must be q, command or external"];
  if[not r[`lifecycle] in `service`job`cron;.res.fail who,": lifecycle must be service, job or cron"];
  if[(r[`kind]=`q)&0=count .res.s r`script;.res.fail who,": kind q needs a script"];
  if[(r[`kind]=`command)&0=count r`command;.res.fail who,": kind command needs a command"];
  r[`script]:.res.s r`script;
  r[`portToken]:.res.s r`portToken;
  r[`command]:.res.strs r`command;
  if[10h=type r`host;r[`host]:`$r`host];
  p:r`port; if[not (100h=type p)|-11h=type p;r[`port]:.res.s p];
  r[`tiers]:.res.syms r`tiers; r[`provides]:.res.syms r`provides;
  r[`writes]:.res.syms r`writes; r[`produces]:.res.syms r`produces;
  r[`capabilities]:.res.syms r`capabilities;
  r[`needs]:.res.nneeds[who;r`needs];
  ab:.res.dicts r`after; af:(); k:0;
  while[k<count ab;af,:enlist (.res.nsel[who,": after";(ab k) 0];::);k+:1];
  r[`after]:af;
  r};

// locate a role by name among the top-level roles and the members of groups: (entry;member) or (-1;-1)
.res.find:{[nm]
  k:0;
  while[k<count .res.D;
    e:.res.D k;
    if[`role=e 0;if[nm=(e 1)`name;:(k;-1)]];
    if[`group=e 0;
      rs:(e 1)`roles; j:0;
      while[j<count rs;if[nm=((rs j) 0)`name;:(k;j)];j+:1]];
    k+:1];
  (-1;-1)};

.res.role:{[d]
  r:.res.nrole d; .res.note[`role;r];
  rep:r`replace; r[`replace]:0b;
  f:.res.find r`name;
  if[rep;
    if[(f 0)<0;.res.fail "role ",string[r`name],": replacement has no original (nothing earlier declares that name)"];
    $[(f 1)<0;.res.D[f 0]:(`role;r);
      [g:(.res.D f 0) 1; rs:g`roles; rs[f 1]:(r;::); g[`roles]:rs; .res.D[f 0]:(`group;g)]];
    :(::)];
  if[(f 0)>=0;.res.fail "duplicate role name ",string[r`name]," (declare a replacement with replace=1b)"];
  .res.reg[`role;r]};

.res.group:{[d]
  if[not 99h=type d;.res.fail "group definition must be a dict"];
  bad:(key d) except `name`count`roles;
  if[count bad;.res.fail "group: unknown key ",.res.list bad];
  if[not all `name`count`roles in key d;.res.fail "group needs name, count and roles"];
  bs:.res.dicts d`roles; rs:(); k:0;
  while[k<count bs;
    r:.res.nrole (bs k) 0;
    if[(.res.find r`name)[0]>=0;.res.fail "duplicate role name ",string[r`name]," in group ",string d`name];
    rs,:enlist (r;::); k+:1];
  g:`name`count`roles!(d`name;d`count;rs); .res.note[`group;g];
  .res.reg[`group;g]};

.res.ext:{[d]
  if[not 99h=type d;.res.fail "ext contribution must be a dict"];
  bad:(key d) except .res.EK;
  if[count bad;.res.fail "ext: unknown key ",.res.list bad];
  e:`select`when`files`stage`args`needs`env`set!(()!();{[i;s] 1b};();`process;();();()!();()!());
  e:e,d;
  who:"ext ",$[count e`files;first .res.strs e`files;"(no files)"];
  e[`select]:.res.nsel[who;e`select];
  e[`files]:.res.strs e`files;
  e[`stage]:`$.res.s e`stage;
  if[not e[`stage] in `process`early`all;.res.fail who,": stage must be process, early or all"];
  e[`args]:$[100h=type e`args;e`args;.res.litems e`args];
  e[`needs]:.res.nneeds[who;e`needs];
  if[count e`set;
    bad:(key e`set) except .res.PTK;
    if[count bad;.res.fail who,": set may only override ",.res.list[.res.PTK]," (not ",.res.list[bad],")"]];
  .res.note[`ext;e]; .res.reg[`ext;e]};

.res.append:{[d]
  bad:(key d) except `var`value`sep;
  if[count bad;.res.fail "append: unknown key ",.res.list bad];
  a:`var`value`sep!(`$.res.s d`var;.res.s d`value;$[`sep in key d;.res.s d`sep;""]);
  .res.note[`append;a]; .res.reg[`append;a]};

.res.prepare:{[d]
  bad:(key d) except `op`when`args`select;
  if[count bad;.res.fail "prepare: unknown key ",.res.list bad];
  if[not d[`op] in .res.OPS;.res.fail "prepare: op must be one of ",.res.list .res.OPS];
  p:`op`when`args`select!(d`op;$[`when in key d;d`when;(::)];$[100h=type d`args;d`args;.res.strs d`args];$[`select in key d;.res.nsel["prepare";d`select];(::)]);
  .res.note[`prepare;p]; .res.reg[`prepare;p]};

.res.when:{[c;t] `tag`cond`tokens!(`when;c;$[100h=type t;t;.res.strs t])};

// list of arg items from a role/ext `args` value
.res.litems:{[x] $[10h=type x;enlist x;-10h=type x;enlist enlist x;99h=type x;enlist x;x]};

// ---- selectors ----------------------------------------------------------------------------------
.res.vsel:{[sel]
  if[not 99h=type sel;.res.fail "selector must be a dict"];
  bad:(key sel) except .res.SK;
  if[count bad;.res.fail "unknown selector key ",.res.list[bad]," (allowed: ",.res.list[.res.SK],")"];
  sel};
.res.m1:{[sel;r]
  all {[sel;r;k]
    v:.res.syms sel k;
    $[k in `name`role`kind;(r k) in v;
      k=`tier;any (r`tiers) in v;
      k=`provides;any (r`provides) in v;
      any (r`capabilities) in v]}[sel;r] each key sel};
.res.where:{[s;sel]
  sel:.res.vsel sel;
  if[0=count s;:`symbol$()];
  (s`name) where .res.m1[sel] each s};
.res.has:{[s;sel] 0<count .res.where[s;sel]};

// ---- loading ------------------------------------------------------------------------------------
.res.ld:{[f]
  @[system;"l ",f;{[f;e] .res.fail "error loading ",f,": ",e}[f]];};
.res.exists:{[f] not ()~key hsym `$f};

// ---- components: the requires closure and the core contract ------------------------------------------
// A component.q is pure data: load it, then read its fields (reset first: a field it omits is empty)
.res.manifest:{[f]
  .comp.requires:`symbol$(); .comp.core:""; .comp.modules:`symbol$();
  .res.ld f;
  `requires`core`modules!(.res.syms .comp.requires;.res.s .comp.core;.res.syms .comp.modules)};
.res.semver:{[v] p:"." vs v; (3=count p)&all {(0<count x)&all x in .Q.n} each p};
.res.comps:`symbol$(); .res.mods:`symbol$(); .res.man:(`symbol$())!();
.res.addc:{[home;core;c]
  if[c in .res.comps;:(::)];
  f:home,"/components/",(string c),"/component.q";
  if[not .res.exists f;.res.fail "unknown component ",(string c)," (no components/",(string c),"/component.q)"];
  mf:.res.manifest f; cc:mf`core; .res.man[c]:mf;
  if[not .res.semver cc;.res.fail "component ",(string c),": component.q lacks a semver .comp.core:\"x.y.z\""];
  if[not (first "." vs cc)~first "." vs core;
    .res.fail "component ",(string c)," requires core ",cc," but this core is ",core,": contract mismatch"];
  .res.addc[home;core] each mf`requires;
  .res.mods:distinct .res.mods,mf`modules;
  .res.comps,:c};
// every attachable component: a directory with a component.q, skipping the template (_*) and deploy
.res.allc:{[home]
  d:key hsym `$home,"/components";
  d where {[home;c] (not "_"=first string c)&(not c=`deploy)&.res.exists home,"/components/",(string c),"/component.q"}[home] each d};

// ---- settings: the env files, composed in q (FORMAT.md §1a) -----------------------------------------------
// A line is blank, a # comment, or  export NAME=VALUE  where VALUE is "double-quoted", 'single-quoted' or a
// bare word, then an optional # comment. "${NAME:-default}" on its own name fills a gap: an earlier file,
// or the caller's environment, wins (as bash). Anything else assigns. Values expand as each line is read,
// except $RA_HOME, which stays symbolic until a runner or renderer places the repo; $(pwd) means
// $RA_HOME (the launcher runs from there) and $COMPONENT_DIR is the file's own directory. Any other $(...)
// is shell: in a default it is deferred to a roles.q .res.default, elsewhere it is refused.
.res.decl:`symbol$();                                                   // declared names, in order: stack.env
.res.raw:(`symbol$())!(); .res.rawBy:(`symbol$())!();                   // first declaration's text, and where
.res.seen:{[n;v] if[not n in key .res.raw;.res.raw[n]:v;.res.rawBy[n]:.res.from]};
.res.defer:();                                                          // (name;file:line) awaiting .res.default
.res.ltrim:{$[count x;(sum mins x in " \t")_x;x]};
// index of the quote closing r's opening quote q; inside "...", quotes nested in $(...) do not close it
.res.closeq:{[r;q]
  i:1; n:count r; d:0;
  while[i<n;
    c:r i; st:1;
    $[(q="\"")&(c="$")&$[i+1<n;"("=r i+1;0b]; [d+:1; st:2];
      (d>0)&c=")"; d-:1;
      (d=0)&c=q; :i;
      ::];
    i+:st];
  n};
.res.envLine:{[at;l]
  l:.res.ltrim l;
  if[(0=count l)|"#"=first l;:(::)];
  bad:{[at;m] .res.fail at,": ",m," (a settings line is  export NAME=\"${NAME:-default}\"  or  export NAME=value)"}[at];
  if[not "export "~7#l;bad "not an export line"];
  l:.res.ltrim 7_l; e:l?"="; nm:e#l;
  if[(0=count nm)|(e=count l)|(not all nm in .res.nc)|(first nm) in .Q.n;bad "bad NAME="];
  r:(e+1)_l; q:first r;
  $[q in "\"'";
    [j:.res.closeq[r;q]; if[j>=count r;bad "unterminated quote"]; v:1_j#r; rest:(j+1)_r];
    [j:min r?" \t"; v:j#r; rest:j _r]];
  rest:.res.ltrim rest;
  if[(count rest)&not "#"=first rest;bad "text after the value"];
  n:`$nm; .res.decl:distinct .res.decl,n;
  if["'"=q;.res.seen[n;v]; .res.V[n]:v;:(::)];
  v:ssr[v;"$(pwd)";"$RA_HOME"];
  pre:"${",nm; dflt:0b;
  if[(pre~(count pre)#v)&"}"=last v;
    t:(count pre)_-1_v;
    if[":-"~2#t;dflt:1b;v:2_t];
    if[(not dflt)&(enlist "-")~1#t;dflt:1b;v:1_t]];
  .res.seen[n;v];
  c:.res.env n;
  if[dflt&0<count c;.res.V[n]:c;:(::)];
  if[0<count v ss "$(";
    if[not dflt;bad "command substitution $(...) is not evaluated"];
    .res.defer,:enlist (n;at); :(::)];
  .res.V[n]:.res.xp v};
.res.envFile:{[f;cdir;need]
  if[not .res.exists f;$[need;.res.fail "settings file not found: ",f;:(::)]];
  .res.V[`COMPONENT_DIR]:cdir;
  ls:read0 hsym `$f;
  {[f;i;l] .res.envLine[f,":",string i+1;l]}[f]'[til count ls;ls];
  .res.V:(key[.res.V] except `COMPONENT_DIR)#.res.V;};
// A roles.q completes the settings: .res.default fills a gap its env file could only fill with shell;
// .res.derive always computes (flags built from other settings).
.res.default:{[n;f] .res.note[`default;`name`fn!(n;f)]; .res.decl:distinct .res.decl,n; if[0=count .res.env n;.res.V[n]:.res.s f[]]};
.res.derive:{[n;f] .res.note[`derive;`name`fn!(n;f)]; .res.V[n]:.res.s f[]};

// ---- instances ----------------------------------------------------------------------------------
.res.mkInst:{[d;idx;grp;nm]
  r:d; r[`name]:nm; r[`index]:idx; r[`group]:grp;
  hv:r`host;
  hvv:$[null hv;"";.res.env hv];
  r[`host]:$[.res.mode~"service";$[`external=r`kind;hvv;.res.svc nm];.res.mode~"env";hvv;""];
  p:r`port;
  r[`port]:.res.s $[100h=type p;p r;-11h=type p;.res.env p;p];
  if[0=count r`portToken;r[`portToken]:r`port];
  r[`portToken]:.res.xp r`portToken;
  (r;::)};

.res.cols:{[ks;bs] ks!{[bs;k] {[k;b] (b 0) k}[k] each bs}[bs] each ks};
.res.SKS:`name`role`index`group`kind`tiers`provides`capabilities;
.res.mkS:{[bs] flip .res.SKS!(.res.cols[.res.SKS;bs]) .res.SKS};

.res.expand:{[]
  ents:.res.D; n:count ents;
  pre:n#enlist (); k:0; plain:();
  while[k<n;
    e:ents k;
    if[`role=e 0;pre[k]:.res.mkInst[e 1;0N;`;(e 1)`name];plain,:enlist pre k];
    k+:1];
  S0:.res.mkS plain;
  bs:(); k:0;
  while[k<n;
    e:ents k;
    if[`role=e 0;bs,:enlist pre k];
    if[`group=e 0;
      g:e 1; c:g`count;
      c:$[-11h=type c;.res.envj c;100h=type c;c S0;c];
      if[null c;.res.fail "group ",string[g`name],": count is not a number"];
      i:0;
      while[i<c;
        gr:`$string[g`name],"_",string i; rs:g`roles; j:0;
        while[j<count rs;
          d:(rs j) 0;
          bs,:enlist .res.mkInst[d;i;gr;`$string[d`name],string i];
          j+:1];
        i+:1]];
    k+:1];
  nms:{(x 0)`name} each bs;
  dup:distinct nms where 1<(count each group nms) nms;
  if[count dup;.res.fail "duplicate instance name ",.res.list dup];
  .res.C:.res.cols[.res.KS;bs];
  .res.n:count bs;
  .res.S:.res.mkS bs;};

.res.row:{[i] ks:key .res.C; ks!(value .res.C)@\:i};
.res.setc:{[k;i;v] c:.res.gen .res.C k; c[i]:v; .res.C[k]:c};

// ---- extension binding --------------------------------------------------------------------------
.res.bind:{[]
  n:.res.n; S:.res.S;
  .res.xf:n#enlist (); .res.xy:n#enlist (); .res.xa:n#enlist (); .res.xn:n#enlist (); .res.xe:n#enlist ();
  .res.allFiles:();
  k:0;
  while[k<count .res.D;
    e0:.res.D k; k+:1;
    if[not `ext=e0 0;];
    if[`ext=e0 0;
      e:e0 1; sel:e`select;
      if[e[`stage]=`all;
        .res.allFiles,:e`files];
      m:$[(e[`stage]=`all)&0=count sel;`symbol$();.res.where[S;sel]];
      ix:(.res.C`name)?m; j:0;
      while[j<count ix;
        i:ix j; j+:1;
        r:.res.row i;
        if[e[`when][r;S];
          if[e[`stage]=`process;.res.xf[i]:.res.xf[i],e`files];
          if[e[`stage]=`early;.res.xy[i]:.res.xy[i],e`files];
          .res.xa[i]:.res.xa[i],$[100h=type e`args;enlist (e`args;::);.res.litems e`args];
          .res.xn[i]:.res.xn[i],e`needs;
          .res.xe[i]:.res.xe[i],enlist (e`env;::);
          sst:e`set; sk:key sst; q:0;
          while[q<count sk;.res.setc[sk q;i;sst sk q];q+:1]]]]];};

// ---- arg items and needs ------------------------------------------------------------------------
.res.item:{[i;s;it]
  if[99h=type it;
    c:it`cond;
    ok:$[-11h=type c;0<count .res.env c;c[i;s]];
    :$[ok;raze .res.tok each it`tokens;()]];
  .res.tok .res.s it};
.res.items:{[i;s;items]
  out:(); k:0;
  while[k<count items;
    it:items k; k+:1;
    if[100h=type it;it:(it;::)];
    if[(0h=type it)&2=count it;if[(100h=type it 0)&(::)~it 1;
      out,:.res.strs it[0][i;s];:out]];
    out,:.res.item[i;s;it]];
  out};

.res.needs:{[r;s;nl]
  tk:(); wt:`symbol$(); ev:(`symbol$())!(); k:0;
  while[k<count nl;
    n:(nl k) 0; k+:1;
    sk:`symbol$(); svl:();
    if[count n`tier;sk,:`tier;svl,:enlist n`tier];
    if[count n`provides;sk,:`provides;svl,:enlist n`provides];
    m:.res.where[s;sk!svl];
    m:m except r`name;
    if[`same=n`group;m:m where (r`group)=(s`group) (s`name)?m];
    dsc:$[count n`tier;"tier ",.res.list n`tier;"provides ",.res.list n`provides];
    who:"instance ",string[r`name],": need ",$[count n`arg;n`arg;"env ",string n`env]," (",dsc,")";
    if[(0=count m)&n`required;.res.fail who," has no match (required need unmet)"];
    if[(not n`many)&1<count m;.res.fail who," matches ",string[count m]," instances but many=0b: ",.res.list m];
    if[count m;
      ix:(.res.C`name)?m; ps:(.res.C`port) ix; hs:(.res.C`host) ix;
      if[any 0=count each ps;.res.fail who," matches an instance with no port"];
      hsl:{$[count x;x;"localhost"]} each hs;
      if[not null n`env;
        ev[n`env]:" " sv {x,":",y}'[hsl;ps]];
      if[null n`env;
        tk,:enlist n`arg; tk,:ps;
        ha:n`hostArg;
        if[-11h=type ha;a:n`arg;ha:$[(4<=count a)&"Port"~-4#a;(neg[4]_a),"Host";""]];
        if[(not .res.mode~"local")&(any 0<count each hs)&0<count ha;
          tk,:enlist ha; tk,:hsl]];
      if[n`wait;wt,:m]]];
  (tk;wt;ev)};

// ---- one instance -------------------------------------------------------------------------------
.res.merge:{[ev;d;ex]
  ks:key d; k:0;
  while[k<count ks;
    v:.res.s d ks k;
    ev[ks k]:$[ex;.res.xp v;v];
    k+:1];
  ev};

.res.build:{[i]
  r:.res.row i; S:.res.S; nm:string r`name; kd:r`kind;
  nR:.res.needs[r;S;r`needs]; nX:.res.needs[r;S;.res.xn i];
  aR:.res.items[r;S;.res.litems r`args]; aX:.res.items[r;S;.res.xa i];
  ev:(`symbol$())!();
  f:.res.xf i;
  if[count f;ev[`$"RA_EXT_",nm]:" " sv f];
  if[(kd=`q)&count y:.res.xy i;ev[`$"RA_EXT_EARLY_",nm]:" " sv y];
  if[(kd=`q)&count .res.allFiles;ev[`RA_EXT_ALL]:" " sv .res.allFiles];
  es:enlist (r`env;::);
  es,:.res.xe i;
  j:0;
  while[j<count es;
    e:(es j) 0; j+:1;
    if[100h=type e;ev:.res.merge[ev;e[r;S];0b]];
    if[99h=type e;ev:.res.merge[ev;e;1b]]];
  ev:.res.merge[ev;nR 2;0b]; ev:.res.merge[ev;nX 2;0b];
  wt:(nR 1),nX 1;
  aft:r`after; j:0;
  while[j<count aft;wt,:.res.where[S;(aft j) 0];j+:1];
  all_:.res.C`name;
  ext:all_ where `external=.res.C`kind;
  wt:distinct wt except (r`name),ext;
  wt:all_ where all_ in wt;
  sf:.res.env`S_FLAG; if[0=count sf;sf:"0"];
  scr:r`script; if[not (first scr) in "$/";scr:"$RA_HOME/",scr];
  cmd:$[kd=`q;
    ("q";scr;"-p";r`portToken),aR,(nR 0),aX,(nX 0),("-s";sf),(.res.tok "$TLS_FLAG"),("-procName";nm);
    kd=`command;
    (.res.items[r;S;r`command]),aR,(nR 0),aX,nX 0;
    ()];
  cmd:.res.s each cmd;
  (cmd;wt;{(string x),"=",y}'[key ev;value ev];ev)};

// ---- validation ---------------------------------------------------------------------------------
.res.validate:{[]
  n:.res.n; nm:.res.C`name; ex:`external=.res.C`kind;
  // duplicate ports (rp, reuse ports are exempt)
  keys_:`symbol$(); kn:`symbol$(); k:0;
  while[k<n;
    p:(.res.C`port) k; tok:(.res.C`portToken) k;
    if[(not ex k)&(0<count p)&not "rp,"~3#tok;
      key_:`$(.res.s (.res.C`host) k),":",p;
      if[key_ in keys_;.res.fail "duplicate port ",p," (host '",(.res.s (.res.C`host) k),"'): instances ",string[kn keys_?key_]," and ",string[nm k]," both bind it"];
      keys_,:key_; kn,:nm k];
    k+:1];
  // single writer
  wv:`symbol$(); wi:`symbol$(); wvar:`symbol$(); k:0;
  while[k<n;
    if[not ex k;
      ws:(.res.C`writes) k; j:0;
      while[j<count ws;
        val:.res.env ws j;
        if[count val;
          key_:`$val;
          if[key_ in wv;
            o:wi wv?key_;
            if[not o=nm k;.res.fail "single-writer rule: instances ",string[o]," and ",string[nm k]," both write the directory ",val," (",string[wvar wv?key_],", ",string[ws j],")"]];
          wv,:key_; wi,:nm k; wvar,:ws j];
        j+:1]];
    k+:1];
  // single producer
  pt:`symbol$(); pi_:`symbol$(); k:0;
  while[k<n;
    ps:(.res.C`produces) k; j:0;
    while[j<count ps;
      if[ps[j] in pt;.res.fail "single-producer rule: instances ",string[pi_ pt?ps j]," and ",string[nm k]," both produce table ",string ps j];
      pt,:ps j; pi_,:nm k; j+:1];
    k+:1];};

// ---- ordering -----------------------------------------------------------------------------------
.res.order:{[res]
  n:.res.n; nm:.res.C`name;
  deps:{[nm;x] nm?x 1} [nm] each res;          // list of index lists
  done:`long$();
  while[(count done)<n;
    left:(til n) except done;
    ok:left where {[dn;d] all d in dn}[done] each deps left;
    if[0=count ok;
      .res.fail "after/wait cycle among instances: ",.res.list nm left];
    done,:first ok];
  done};

// $VAR expansion inside pass-through values (strings, lists, dicts)
.res.xpv:{[v]
  t:type v;
  if[t=10h;:.res.xp v];
  if[t=99h;:(key v)!.res.xpv each value v];
  if[(t=0h)&0<count v;:.res.xpv each v];
  v};

// ---- outputs ------------------------------------------------------------------------------------
.res.wr:{[p;l] $[count l;(hsym `$p) 0: l;system "printf '' > \"",p,"\""]};
.res.tsvq:{"\t" sv .res.s each x};

.res.prepSteps:{[]
  S:.res.S; out:(); k:0;
  while[k<count .res.D;
    e:.res.D k; k+:1;
    if[`prepare=e 0;
      p:e 1; sel:p`select; wh:p`when; ar:p`args;
      if[(::)~sel;
        if[$[(::)~wh;1b;wh S];
          out,:enlist (string p`op;$[100h=type ar;ar S;.res.xp each ar])]];
      if[not (::)~sel;
        m:.res.where[S;sel]; ix:(.res.C`name)?m; j:0;
        while[j<count ix;
          i:.res.row ix j; j+:1;
          if[$[(::)~wh;1b;wh[i;S]];
            out,:enlist (string p`op;$[100h=type ar;.res.strs ar[i;S];.res.xp each ar])]]]]];
  out};

.res.main:{[]
  a:.Q.opt .z.x;
  if[not `out in key a;.res.fail "usage: q core/scripts/resolve.q -out <dir> [-components c,..] [-scale n] [-env file] [-extra dirs] [-hostMode m]"];
  od:first a`out;
  opt:{[a;k] $[k in key a;{x where 0<count each x} raze "," vs' a k;()]}[a];   // -k a,b c -> ("a";"b";"c")
  home:.res.g `RA_HOME;
  if[0=count home;                                         // core/scripts/resolve.q -> the repo root
    f:string .z.f; if[not "/"=first f;f:(first system "pwd"),"/",f];
    home:{(last where x="/")#x}/[3;f]];
  m:opt`hostMode; if[count m;.res.mode:first m];
  if[not .res.mode in ("local";"service";"env");.res.fail "-hostMode must be local, service or env (got ",.res.mode,")"];
  // components: the requires closure, in dependency order
  core:raze read0 hsym `$home,"/core/VERSION"; core:core where not core in " \t";
  cs:`$opt`components; if[cs~enlist `all;cs:.res.allc home];
  .res.addc[home;core] each cs;
  xs:opt`extra; .res.extras:$[count xs;xs;()];
  // settings: -env first (it assigns), then the defaults in load order
  .res.V[`RA_HOME]:"$RA_HOME";
  ef:opt`env; if[count ef;.res.from:"-env"; .res.envFile[first ef;"";1b]];
  .res.from:"core"; .res.envFile[home,"/samples/env/core.env";"$RA_HOME/samples/env";0b];
  {[home;c] .res.from:string c; .res.envFile[home,"/components/",(string c),"/component.env";"$RA_HOME/components/",string c;0b]}[home] each .res.comps;
  {.res.from:x; .res.envFile[x,"/component.env";x;0b]} each xs;
  sc:opt`scale; if[count sc;.res.V[`RA_SCALE]:first sc];
  if[0=count .res.env`RA_SCALE;.res.V[`RA_SCALE]:"1"];
  if[0=count .res.env`S_FLAG;.res.V[`S_FLAG]:"0"];
  .res.V[`RA_COMPONENTS]:" " sv string .res.comps;
  // roles
  // -catalog <file.md>: load everything, describe it, stop (core/scripts/catalog.q); no stack is resolved
  cat:opt`catalog; .res.nocontract:`symbol$();
  .res.from:"core"; .res.dir:"$RA_HOME/core"; .res.ld home,"/core/roles.q";
  k:0;
  while[k<count .res.comps;
    c:string .res.comps k; k+:1;
    f:home,"/components/",c,"/roles.q";
    if[not .res.exists f;
      if[count cat;.res.nocontract,:`$c];
      if[not count cat;.res.fail "component ",c," has no roles.q (",f,")"]];
    if[.res.exists f;.res.from:c; .res.dir:"$RA_HOME/components/",c; .res.ld f]];
  k:0;
  while[k<count xs;
    f:(xs k),"/roles.q"; k+:1;
    if[not .res.exists f;.res.fail "extra component directory ",(xs k-1)," has no roles.q"];
    .res.from:xs k-1; .res.dir:xs k-1; .res.ld f];
  if[count cat;.res.ld home,"/core/scripts/catalog.q"; .cat.write first cat; exit 0];
  {if[0=count .res.env x 0;.res.fail (x 1),": ",(string x 0),"'s default needs the shell ($(...)); give it a .res.default in the component's roles.q"]} each .res.defer;
  // appended settings, in registration order: new value = old, sep, expanded value
  k:0; av:`symbol$();
  while[k<count .res.D;
    e:.res.D k; k+:1;
    if[`append=e 0;
      d:e 1; old:.res.env d`var; v:.res.xp d`value;
      .res.E[d`var]:$[count old;old,(d`sep),v;v];
      av:distinct av,d`var]];
  .res.expand[];
  .res.bind[];
  res:.res.build each til .res.n;
  .res.validate[];
  ord:.res.order res;
  nm:.res.C`name; US:.res.US;
  lines:{[res;nm;US;i]
    r:res i;
    .res.tsvq (string nm i;(.res.C`port) i;US sv string r 1;string (.res.C`lifecycle) i;string (.res.C`kind) i;US sv r 2;US sv r 0)}[res;nm;US] each ord;
  system "mkdir -p \"",od,"\"";
  .res.wr[od,"/stack.tsv";lines];
  // The stack's runtime settings: every variable the env files declare, plus the appended ones. q processes
  // read several with getenv (PROCESS_LOG_DIR, LOG_LEVEL, CATALOG_FILE, ...), so a target that does not
  // inherit a shell, such as a container, gets them from here. $RA_HOME in a value is still symbolic.
  rv:distinct .res.decl,av;
  rv:rv where 0<count each .res.env each rv;
  .res.wr[od,"/stack.env";{(string x),"=",.res.env x} each rv];
  steps:.res.prepSteps[];
  .res.wr[od,"/stack.prepare";{.res.US sv (enlist x 0),x 1}'[steps]];
  // KDB-X modules the components declare: checked by whatever runs the stack, on the host that runs it
  .res.wr[od,"/stack.modules";string .res.mods];
  js:{[res;i]
    r:.res.row i; x:res i;
    pass:(`script`command`files`ready`placement`resources`image`capabilities`schedule`user`extraPorts`tiers`provides`writes`produces) where not 0=count each (r`script`command`files`ready`placement`resources`image`capabilities`schedule`user`extraPorts`tiers`provides`writes`produces);
    d:`name`role`kind`lifecycle`expose`port`portToken`host`svc`group`index`after`env`cmd!(string r`name;string r`role;string r`kind;string r`lifecycle;string r`expose;$[count r`port;"J"$r`port;0N];r`portToken;r`host;.res.svc r`name;string r`group;r`index;string x 1;(`symbol$())!();x 0);
    d[`env]:x 3;
    d[`after]:string x 1;
    d[`cmd]:x 0;
    if[0=count r`host;d:(`host`group`index) _ d];
    if[0=count string r`group;d:(`group`index) _ d];
    j:0; while[j<count pass;d[pass j]:.res.xpv r pass j;j+:1];
    .j.j d}[res] each ord;
  pjs:{.j.j `op`args!(x 0;x 1)} each steps;
  envd:rv!.res.env each rv;
  top:"{\"instances\":[",(",\n" sv js),"],\"prepare\":[",(",\n" sv pjs),"],\"env\":",(.j.j envd),",\"hostMode\":",(.j.j .res.mode),",\"components\":",(.j.j string .res.comps),",\"modules\":",(.j.j string .res.mods),",\"extras\":",(.j.j .res.extras),"}";
  .res.wr[od,"/stack.json";enlist top];};

.res.safe:{[] if[count .res.g `RES_DEBUG;.res.main[];exit 0]; @[.res.main;(::);{-2 "resolve: internal error: ",x; exit 1}]; exit 0};
if[0<count .z.x;.res.safe[]];
