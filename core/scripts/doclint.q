// core/scripts/doclint.q — checks the qdoc of converted components' scripts against their contract.
//
//   q core/scripts/doclint.q -contract <dir>/contract [-components c,...]
//
// Runs at catalog time only (tests/resolver/catalog.sh), on the tables resolve.q -catalog -out <dir> saves; the
// resolver never loads it, so only this script needs kx.ax. It reads comments with kx.ax's qdoc parser, as aimeta
// does, with @capability registered in its tagmap. It checks structure, not prose, for the roles and extension
// rows of the converted components (-components, default .lint.converted):
//   0. each of their scripts and extension files has a header: a leading comment block with @kind script or
//      @kind extension, and an @name that is its path in the repo;
//   1. every flag their rows pass to a role, through its args, its needs (a -xPort need passes -xHost too) or an
//      extension row, has an @param in the role's script or one of its extension files;
//   2. every @param flag in a header is read by that file;
//   3. every @see names a file in the repo or a q name some q file defines;
//   4. every capability in their provides has an @capability in a script or extension file of a role that
//      provides it.
// One-letter flags are q's own options (-p, -T, -s, -E) and -procName is the resolver's, read by core/utils/main.q,
// so neither needs an @param. Exits 0, or 1 after printing "doclint: <file>: <problem>" for each problem.

// The components whose scripts carry qdoc. Ticket 44 adds the rest.
.lint.converted:enlist `core;

qdoc:use `kx.ax.qdoc;
QD:qdoc`qd;
.lint.tags:enlist `$"@capability";
.lint.S:QD[`i;`addTagmap] `write`docprivate`docempty`doctodo`recursive`checkParams`resolve`preprocessors`tagmap!
  (0b;1b;1b;1b;1b;1b;`table;`DATATYPE`FILE`FUNCTION`INJECT`README;.lint.tags!.lint.tags);

.lint.errs:();
.lint.err:{[f;m] .lint.errs,:enlist f,": ",m};

// ---- reading a file ------------------------------------------------------------------------------------------------
.lint.isComment:{[l] l:trim l; (0<count l)&"/"=first l};
.lint.blocks:{[c] first QD[`lib;`genTagBlocks][.lint.S; c]};                 // contents -> one tag table each
// a tag's values, one string per occurrence, its lines joined
.lint.vals:{[t;tag] if[not 98h=type t;:()]; k:`$"@",tag; {" " sv trim each $[10h=type x;enlist x;x]} each exec lines from t where tagType=k};
.lint.has:{[l;s] any l~\:s};                                                // string s is an item of list l
.lint.isHeader:{[t] any .lint.has[.lint.first each .lint.vals[t;"kind"]] each ("script";"extension")};
.lint.first:{[s] first " " vs trim s};                                       // a tag value's first word
// the header: the comment lines the file starts with, parsed on their own. qdoc attaches a block to the next
// definition, and drops it when the next statement defines nothing, so the header is read by position.
.lint.header:{[L] h:L til sum mins .lint.isComment each L; $[count h;first .lint.blocks enlist "\n" sv h;()]};
// every other documented item: qdoc's artifacts, each with its tag table (header-like blocks left out)
.lint.items:{[f;L]
  files:([] name:enlist `$last "/" vs f; kind:enlist `file; content:enlist "\n" sv L);
  e:@[{QD[`pre;`file;`toArtifacts] QD[`lib;`build;`artifacts] x};files;{[f;e] .lint.err[f;"qdoc could not parse it: ",e]; ()}[f]];
  if[0=count e;:()];
  t:.lint.blocks e`content;
  t where {not .lint.isHeader x} each t};
.lint.code:{[L] L where not .lint.isComment each L};
.lint.readsArgs:{[C] any {any (x ss "CLI_ARGS"),(x ss ".cli."),x ss ".Q.opt"} each C};
.lint.mentions:{[C;n] s:"`",n; any {[s;l] any {[s;l;i] j:i+count s; (j>=count l)|not l[j] in .Q.an}[s;l] each l ss s}[s] each C};

.lint.F:(`symbol$())!();                                                   // path -> parsed file
.lint.parse:{[f]
  if[(`$f) in key .lint.F;:.lint.F`$f];
  p:.lint.abs f;
  r:$[()~key hsym `$p;`ok`header`items`code!(0b;();();());
    [L:read0 hsym `$p; `ok`header`items`code!(1b;.lint.header L;.lint.items[f;L];.lint.code L)]];
  .lint.F[`$f]:r; r};
.lint.abs:{[f] $["/"=first f;f;.lint.home,"/",f]};
.lint.rel:{[f] f:ssr[f;"$RA_HOME/";""]; h:.lint.home,"/"; $[h~(count h)#f;(count h)_f;f]};
// a header's @param flags, without - and brackets
.lint.params:{[h] if[()~h;:()]; n:.lint.first each .lint.vals[h;"param"]; n:n where (n like "-*")|n like "[[]-*"; {1_x except "[]"} each n};

// ---- the contract ----------------------------------------------------------------------------------------------------
.lint.flagsOf:{[a] t:raze {$[99h=type x;x`tokens;10h=type x;enlist x;()~x;();{$[10h=type x;x;string x]} each x]} each $[(type a) in 10 99h;enlist a;a];
  t:t where {(2<count x)&("-"=first x)&x[1] in .Q.a,.Q.A} each t; distinct (1_) each t};
.lint.paths:{$[10h=type x;enlist x;0h=type x;x where 10h=type each x;()]};   // a load cell -> its file paths
.lint.hits:{[cell;nm] $[10h=type cell;0b;nm in (),cell]};                    // a "$SETTING" role names no role here
.lint.roleFiles:{[nm]                                                         // a role's scripts, then its extension files
  s:.lint.rel each exec script from .lint.R where name=nm;
  x:.lint.rel each raze .lint.paths each exec load from .lint.X where .lint.hits[;nm] each role;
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
  .lint.R:c`roles; .lint.N:c`needs; .lint.X:c`extend;
  conv:$[`components in key a;`$"," vs first a`components;.lint.converted];
  R:select from .lint.R where comp in conv; N:select from .lint.N where comp in conv; X:select from .lint.X where comp in conv;
  files:distinct (.lint.rel each R`script),.lint.rel each raze .lint.paths each X`load;

  // 0. a header on each converted file
  {[f] p:.lint.parse f;
    if[not p`ok; :.lint.err[f;"file not found"]];
    h:p`header;
    if[()~h; :.lint.err[f;"no qdoc header: start the file with a comment block holding @kind script (or extension) and @name"]];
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
    {[f;C;fl] if[not .lint.mentions[C;fl]; .lint.err[f;"@param -",fl," is documented, but the file never reads it"]]}[f;p`code] each .lint.params p`header} each files;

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

  if[count .lint.errs; -2 each "doclint: ",/:distinct .lint.errs; exit 1];
  -1 "PASS doclint: ",(string count files)," files of ",(", " sv string conv),", ",(string count caps)," capabilities";
  exit 0};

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
