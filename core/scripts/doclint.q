// core/scripts/doclint.q — checks the qdoc of the components' scripts against their contract.
//
//   q core/scripts/doclint.q -contract <dir>/contract [-components c,...]
//
// Runs at catalog time only (tests/resolver/catalog.sh), on the tables resolve.q -contract <dir> saves; the
// resolver never loads it, so only the catalog step needs a qdoc parser. It reads comments with the one
// core/scripts/qdoc.q chooses (the pure-q parser when it is on the module path, else kx.ax). It checks structure, not
// prose, for the roles and extension rows of the components named (-components; default, every component in the
// contract):
//   0. each of their scripts and extension files has a header: a leading comment block with @kind script or
//      @kind extension, and an @name that is its path in the repo (an add-on's file, given by absolute path,
//      names its path in the add-on);
//   1. every flag their rows pass to a role, through its args, its needs (a -xPort need passes -xHost too) or an
//      extension row, has an @param in the role's script or one of its extension files;
//   2. every @param flag in a header is read by that file (by name, or for -<x>Port/-<x>Host by a name it
//      builds from "Port" or "Host");
//   3. every @see names a file in the repo or a q name some q file defines;
//   4. every capability in their provides has an @capability in a script or extension file of a role that
//      provides it;
//   5. each component's README.md opens with the section ## In a stack: its first ## heading, holding the
//      bullets - **Purpose:**, - **External capabilities:** and - **Qualities:**, in that order, each with
//      text. A component in the repo must have a README; an add-on's is checked when it has one.
//   6. every @needs sits directly below the @param of the flag it fills, and is well formed: after the capability
//      only pair, nowait and at most one flow word (pull, push, both, register); core/scripts/needs.q reads it, as the
//      catalog step does to generate needs.q;
//   7. every capability an @needs names is provided by some role in the contract;
//   8. in each of their scripts, extension files, catalog files and core's common files that calls getenv, every
//      setting the code names (`NAME, a name some .comp.defaults declares, or RA_SCALE, S_FLAG, RA_COMPONENTS)
//      has an @env in that file's header, since an instance's environment is only the settings its files name;
//      and every @env names a declared setting. An @env the code doesn't visibly read is allowed: q itself reads
//      SSL_*, and a Python library its own variables.
// One-letter flags are q's own options (-p, -T, -s, -E) and -procName is the resolver's, read by core/utils/main.q,
// so neither needs an @param. Exits 0, or 1 after printing "doclint: <file>: <problem>" for each problem.

.lint.here:{[] f:string .z.f; if[not "/"=first f;f:(first system "pwd"),"/",f]; (last where f="/")#f}[];
system "l ",.lint.here,"/qdoc.q";                                          // the qdoc parser, as .qd.*
system "l ",.lint.here,"/needs.q";                                         // the @needs reader the catalog step uses

.lint.errs:();
.lint.ne:(`symbol$())!();                                                  // each component's @needs problems
.lint.err:{[f;m] .lint.errs,:enlist f,": ",m};

// ---- reading a file ------------------------------------------------------------------------------------------------
.lint.isComment:{[l] l:trim l; (0<count l)&"/"=first l};
// a tag's values, one string per occurrence, its lines joined
.lint.vals:{[t;tag] if[not 98h=type t;:()]; k:`$"@",tag; {" " sv trim each $[10h=type x;enlist x;x]} each exec lines from t where tagType=k};
.lint.has:{[l;s] any l~\:s};                                                // string s is an item of list l
.lint.isHeader:{[t] any .lint.has[.lint.first each .lint.vals[t;"kind"]] each ("script";"extension")};
.lint.first:{[s] first " " vs trim s};                                       // a tag value's first word
// every other documented item, each with its tag table (header-like blocks left out: kx.ax returns the header
// as an item too when the file also has @kind function or data items)
.lint.items:{[f;p]
  t:@[.qd.items;p;{[f;e] .lint.err[f;"qdoc could not parse it: ",e]; ()}[f]];
  t where {not .lint.isHeader x} each t};
.lint.code:{[L] L where not .lint.isComment each L};
.lint.readsArgs:{[C] any {any (x ss "CLI_ARGS"),(x ss ".cli."),x ss ".Q.opt"} each C};
// a -<x>Port or -<x>Host flag is also read by a file that builds such names, "Port" or "Host" joined to a
// tier's name (qp.q reads a peer per catalog tier)
.lint.derives:{[C;n] s:$[n like "*Port";"\"Port\"";n like "*Host";"\"Host\"";""]; $[count s;any 0<count each C ss\: s;0b]};
.lint.mentions:{[C;n] s:"`",n; any {[s;l] any {[s;l;i] j:i+count s; (j>=count l)|not l[j] in .Q.an}[s;l] each l ss s}[s] each C};

.lint.F:(`symbol$())!();                                                   // path -> parsed file
.lint.parse:{[f]
  if[(`$f) in key .lint.F;:.lint.F`$f];
  p:.lint.abs f;
  r:$[()~key hsym `$p;`ok`header`items`code!(0b;();();());
    [L:read0 hsym `$p; `ok`header`items`code!(1b;.qd.header p;.lint.items[f;p];.lint.code L)]];
  .lint.F[`$f]:r; r};
.lint.abs:{[f] $["/"=first f;f;.lint.home,"/",f]};
.lint.rel:{[f] f:ssr[f;"$RA_HOME/";""]; h:.lint.home,"/"; $[h~(count h)#f;(count h)_f;f]};
// a header's @param flags, without - and brackets
.lint.params:{[h] if[()~h;:()]; n:.lint.first each .lint.vals[h;"param"]; n:n where (n like "-*")|n like "[[]-*"; {1_x except "[]"} each n};

// ---- the contract ----------------------------------------------------------------------------------------------------
.lint.flagsOf:{[a] t:raze {$[99h=type x;x`tokens;(type x) in 10 -10h;enlist (),x;()~x;();{$[(type x) in 10 -10h;(),x;string x]} each x]} each $[(type a) in 10 -10 99h;enlist a;a];
  t:t where {(2<count x)&("-"=first x)&x[1] in .Q.a,.Q.A} each t; distinct (1_) each t};
.lint.paths:{$[10h=type x;enlist x;0h=type x;x where 10h=type each x;()]};   // a load cell -> its file paths
.lint.hits:{[cell;nm] $[10h=type cell;0b;nm in (),cell]};                    // a "$SETTING" role names no role here
.lint.roleFiles:{[nm]                                                         // a role's scripts, then its extension files
  s:.lint.rel each exec script from .lint.R where name=nm;
  x:.lint.rel each raze .lint.paths each (.lint.X`load) where .lint.hits[;nm] each .lint.X`role;   // load is a q keyword: index, not exec
  distinct s,x};

// the flags a row passes that need an @param: not q's one-letter options, not the resolver's -procName
.lint.flags:{[a] f:.lint.flagsOf a; f where not (1=count each f)|f~\:"procName"};
.lint.doc:{[nm] distinct raze {.lint.params .lint.parse[x]`header} each .lint.roleFiles nm};
.lint.need:{[nm;fl;src] if[not .lint.has[.lint.doc nm;fl]; fs:.lint.roleFiles nm;
  .lint.err[first fs;"-",fl," is passed to ",(string nm)," (",src,") but no @param in ",(", " sv fs)," documents it"]]};

.lint.main:{[]
  a:.Q.opt .z.x;
  if[not `contract in key a; -2 "usage: q core/scripts/doclint.q -contract <dir>/contract [-components c,...]"; exit 1];
  f:string .z.f; if[not "/"=first f;f:(first system "pwd"),"/",f];
  .lint.home:{(last where x="/")#x}/[3;f];
  c:get hsym `$first a`contract;
  .lint.R:c`roles; .lint.X:c`extend;
  .lint.D:$[`dirs in key c;c`dirs;(`symbol$())!()];
  .lint.M:$[`man in key c;c`man;(`symbol$())!()];
  // the needs, read from the sources as the catalog step reads them (a contract saved with -contract has none)
  .lint.N:raze {[x] m:.lint.M x;
    S:.needs.srcs[.lint.home;select from .lint.R where comp=x;select from .lint.X where comp=x],.needs.every[.lint.home;m`catalog;m`common];
    b:.needs.build[.qd.header;.lint.home;.lint.D x;S];
    .lint.ne[x]:b`errors; update comp:x from b`needs} each key .lint.D;
  conv:$[`components in key a;`$"," vs first a`components;distinct (key .lint.D),(.lint.R`comp),(.lint.N`comp),.lint.X`comp];
  R:select from .lint.R where comp in conv; N:select from .lint.N where comp in conv; X:select from .lint.X where comp in conv;
  files:distinct (.lint.rel each R`script),.lint.rel each raze .lint.paths each X`load;
  // the files every process loads: each component's catalog files, and core's common files
  every:distinct .lint.rel each raze {m:.lint.M x; .needs.abs[.lint.home] each (m`catalog),m`common} each conv where conv in key .lint.M;

  // 0. a header on each file
  {[f] p:.lint.parse f;
    if[not p`ok; :.lint.err[f;"file not found"]];
    h:p`header;
    if[()~h; :.lint.err[f;"no qdoc header: start the file with a comment block holding @kind script (or extension) and @name, and a blank line after it"]];
    if[not .lint.isHeader h; .lint.err[f;"the header has no @kind script or @kind extension"]];
    if[not "/"=first f; if[not (enlist f)~.lint.first each .lint.vals[h;"name"]; .lint.err[f;"the header's @name is not ",f]]]} each files;

  // 1. every flag passed has an @param in the role's files
  {[r] .lint.need[r`name;;"its args"] each .lint.flags r`args} each R;
  {[n] fl:enlist 1_n`arg; if[fl[0] like "*Port"; fl,:enlist (-4_fl 0),"Host"];
    .lint.need[n`role;;"a need for `",string n`provides] each fl} each N;
  {[x] fl:.lint.flags x`args; {[fl;nm] .lint.need[nm;;"an extension row"] each fl}[fl] each $[10h=type x`role;();(),x`role]} each X;

  // 2. every documented flag is read by its file
  {[f] p:.lint.parse f; if[not p`ok;:()];
    if[not .lint.readsArgs p`code; if[count .lint.params p`header; .lint.err[f;"documents flags but never reads its arguments (CLI_ARGS, .cli.*, .Q.opt)"]]; :()];
    {[f;C;fl] if[not .lint.mentions[C;fl] or .lint.derives[C;fl]; .lint.err[f;"@param -",fl," is documented, but the file never reads it"]]}[f;p`code] each .lint.params p`header} each files;

  // 3. every @see names something that exists
  defs:.lint.defs[];
  {[defs;f] p:.lint.parse f; if[not p`ok;:()];
    sees:distinct .lint.first each raze {.lint.vals[x;"see"]} each (enlist p`header),p`items;
    {[defs;f;s] t:first "[" vs first "#" vs s;
      if[s like "http*";:()];
      if[$[("."=first t)&not "/" in t;not (`$t) in defs;()~key hsym `$.lint.abs t];
        .lint.err[f;"@see ",s," names nothing that exists"]]}[defs;f] each sees}[defs] each files;

  // 4. every capability provided has an @capability where it is provided
  caps:distinct raze R`provides;
  {[k] provs:exec name from .lint.R where k in/: provides;
    fs:distinct raze .lint.roleFiles each provs;
    have:distinct raze {h:.lint.parse[x]`header; $[()~h;();.lint.first each .lint.vals[h;"capability"]]} each fs;
    if[not .lint.has[have;string k];
      .lint.err[first fs;"`",(string k)," is provided by ",(", " sv string provs)," but no @capability in ",(", " sv fs)," says what it means"]]} each caps;

  // 6. every @needs is below a flag's @param and well formed
  {[x] {.lint.err[.lint.rel x 0;x 1]} each .lint.ne x} each conv;

  // 7. every capability needed is provided by some role
  pv:distinct raze .lint.R`provides;
  {[pv;n] if[not (n`provides) in pv;
    .lint.err[.lint.rel .needs.unrec[.lint.home;.lint.D n`comp;n`file];"@needs ",(string n`provides)," on ",(n`arg),": no role in the catalog provides ",(string n`provides),"; name a capability a role provides, or add the role that provides it"]]}[pv] each N;

  // 8. every setting a file reads has an @env, and every @env names a setting
  decl:distinct (raze {key x`defaults} each value .lint.M),`RA_SCALE`S_FLAG`RA_COMPONENTS;
  {[decl;f] p:.lint.parse f; if[not p`ok;:()];
    ev:first .needs.envOf p`header;
    {[f;s] .lint.err[f;"@env ",(string s)," names no setting: no .comp.defaults declares it; declare it, or drop the line"]}[f] each ev where not ev in decl;
    if[not any {0<count x ss "getenv"} each p`code;:()];
    rd:decl where .lint.mentions[p`code] each string decl;
    {[f;s] .lint.err[f;"reads the setting ",(string s)," but its header has no @env ",(string s),", so no container would get it; add // @env ",(string s)," <what it is>"]}[f] each rd where not rd in ev}[decl] each distinct files,every;

  // 5. the README's opening section
  // with no -components, also every component directory the contract leaves out (_template, deploy)
  rd:$[`components in key a;();{"$RA_HOME/",x} each (count .lint.home,"/")_/:-12_/:system "ls -d '",.lint.home,"'/components/*/component.q"];
  rd:distinct (value (conv where conv in key .lint.D)#.lint.D),rd;
  .lint.readme each rd;

  if[count .lint.errs; -2 each "doclint: ",/:distinct .lint.errs; exit 1];
  -1 "PASS doclint (",(string .qd.module),"): ",(string count files)," files of ",(", " sv string conv),", ",(string count every)," loaded by every process, ",(string count caps)," capabilities, ",(string count rd)," READMEs";
  exit 0};

// a component's README: its first ## heading is .lint.H, whose section holds the .lint.B bullets in order
.lint.H:"## In a stack";
.lint.B:("- **Purpose:**";"- **External capabilities:**";"- **Qualities:**");
.lint.readme:{[d] inRepo:d like "$RA_HOME/*"; d:ssr[d;"$RA_HOME";.lint.home]; f:d,"/README.md";
  r:.lint.rel f;
  if[()~key hsym `$f; if[inRepo; .lint.err[r;"missing: every component has a README.md opening with ",.lint.H]]; :()];
  L:read0 hsym `$f; h:where L like "## *";
  if[not count h; :.lint.err[r;"no ## heading: the README opens with the section ",.lint.H]];
  if[not .lint.H~L first h; :.lint.err[r;"the first ## heading is \"",(L first h),"\", not \"",.lint.H,"\""]];
  S:(1+first h)_$[1<count h;(h 1)#L;L];
  at:{[S;b] where {[b;s] b~(count b) sublist s}[b] each S}[S] each .lint.B;    // a prefix (like reads * as a wildcard)
  if[not all 1=count each at; :.lint.err[r;.lint.H," needs one each of the bullets ",", " sv .lint.B]];
  if[not (first each at)~asc first each at; :.lint.err[r;.lint.H,"'s bullets are out of order: ",", " sv .lint.B]];
  if[any {[S;b;i] 0=count trim (count b)_S i}[S]'[.lint.B;first each at]; .lint.err[r;.lint.H," has an empty bullet"]]};

// every q name a q file in the repo defines: name: at the start of a line, under its \d context
.lint.defs:{[]
  fs:system "find '",.lint.home,"/core' '",.lint.home,"/components' '",.lint.home,"/samples' '",.lint.home,"/tests/resolver' -name '*.q' -not -path '*/.venv/*' -not -path '*/out/*'";
  distinct raze {[f] L:@[read0;hsym `$f;()]; ctx:"";
    r:();
    i:0; while[i<count L; l:trim L i;
      if[l like "\\d *"; ctx:trim 2_l; if[ctx~enlist ".";ctx:""]];
      if[(0<count l)&(first l) in ".",.Q.a,.Q.A;
        n:(sum mins l in .Q.an,".")#l;
        if[(count[n]<count l)&":"=l count n; r,:enlist `$$["."=first n;n;0=count ctx;n;ctx,".",n]]];
      i+:1];
    r} each fs};

$[count getenv`LINT_DEBUG; .lint.main[]; @[.lint.main;::;{-2 "doclint: internal error: ",x; exit 1}]];
