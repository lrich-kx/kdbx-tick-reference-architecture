// core/scripts/generate.q — the catalog step's generator: each component's needs.q, then the cards.
//
//   q core/scripts/generate.q -contract <dir>/contract -what needs [-extras 1] [-check 1]
//   q core/scripts/generate.q -contract <dir>/contract -what snapshots -stacks <dir> -roots s,... [-check 1]
//   q core/scripts/generate.q -contract <dir>/contract -what cards -stacks <dir> [-roots s,...] [-extras 1] [-check 1]
//
// Reads the tables resolve.q -contract <dir> saves and parses the qdoc header of every role script and extension
// file with the parser core/scripts/qdoc.q chooses (the pure-q parser, else kx.ax). -what needs writes, beside each component's component.q, the
// needs.q the resolver loads (core/scripts/needs.q); a component whose files declare no @needs gets none, and an
// old one is removed. -what cards writes each component's CARD.md and, in the repo, stacks/<s>.md for each root
// stack and CATALOG.md (core/scripts/cards.q), from the stacks core/scripts/catalog.sh resolved into -stacks:
// root/<s>/stack.json, and own/<n>/ (a component on its own: target, its directory as the contract has it, and
// stack.json or error). It covers the in-repo components, or with -extras 1 the -extra directories (add-ons).
// -what snapshots writes, per root stack, stacks/<s>/stack.json (what the resolver wrote) or, for a stack it refuses,
// stacks/<s>/refusal.json, and removes the other: the files the Stack Visualizer's pages in the docs read (viz/README.md).
// -check 1 writes nothing and fails when a file differs. Run by core/scripts/catalog.sh, not by hand.
// Exits 0, or 1 after printing "generate: <problem>" for each problem. A problem in a component's sources names
// the file and the line: a script's or extension file's qdoc (an @needs or @env the grammar refuses, a header the
// parser cannot read), or the line of component.q that names a file that is not there.

.gen.home:{[] f:string .z.f; if[not "/"=first f;f:(first system "pwd"),"/",f]; {(last where x="/")#x}/[3;f]}[];
system "l ",.gen.home,"/core/scripts/qdoc.q";
system "l ",.gen.home,"/core/scripts/needs.q";
system "l ",.gen.home,"/core/scripts/cards.q";

.gen.errs:(); .gen.n:0;
.gen.rel:{[home;p] h:home,"/"; $[h~(count h)#p;(count h)_p;p]};
// one generated file: write it (or, with nothing to write, remove it), or with -check report it stale
.gen.put:{[ck;f;want;fix] have:.needs.lines f;
  if[have~want; .gen.n+:1; :()];
  if[ck; .gen.errs,:enlist (.gen.rel[.gen.home;f]),": stale; run core/scripts/catalog.sh",fix; :()];
  $[count want;(hsym `$f) 0: want;hdel hsym `$f]; .gen.n+:1;
  -1 "generate: ",$[count want;"wrote ";"removed "],.gen.rel[.gen.home;f]};
.gen.fix:{[dir] $[dir like "$RA_HOME*";"";" ",dir]};

// ---- problems, with their file and line -------------------------------------------------------------------------
.gen.has:{[f] not ()~key hsym `$f};
.gen.in:{[p;l] n:count p; $[n>count l;0b;any p~/:l (til 1+count[l]-n)+\:til n]};   // p is in l, read literally
.gen.bare:{[l] l:trim l; trim (sum mins l="/")_l};                                 // a comment line without its slashes
// the line of f's header that problem m (one of .needs.build's) is about: the tag the message quotes, else the
// header's first @needs or @env; the line after the header when the parser read none
.gen.at:{[f;m] h:.needs.header .needs.lines f; t:{" " sv .needs.words .gen.bare x} each h;
  if[m like "its leading comment*"; :1+count h];
  tg:where (t like "@needs*")|t like "@env*";
  c:tg where {[m;x] (x~(count x)#m)&(m count x) in ": "}[m,":"] each t tg;
  if[count c; :1+c first idesc count each t c];
  if[m like "@needs under*"; if[count c:tg where t[tg]~\:"@needs"; :1+first c]];
  $[count tg;1+first tg;1]};
.gen.perr:(enlist `)!enlist "";                                            // file -> what the parser signalled on it
// the parser, trapped: a header it cannot read is a problem in that file, not an internal error
.gen.header:{[f] r:@[.qd.header;f;{(`gen.perr;x)}];
  if[(0h=type r)&`gen.perr~first r; .gen.perr[`$f]:r 1; :()]; r};
// one of .needs.build's problems (file; message) -> "file:line: message"
.gen.err:{[home;e] f:e 0; m:e 1; pe:(`$f) in key .gen.perr;
  if[pe; m:"the qdoc parser (",(string .qd.module),") failed on its header: ",.gen.perr `$f];
  (.gen.rel[home;f]),":",(string $[pe;1;.gen.at[f;m]]),": ",m};
// the files a component's component.q names: (cell; what it is; the table that names it)
.gen.cells:{[R;X;m;cmp]
  r:{(x`script;"role ",(string x`name),"'s script";".comp.roles")} each select from R where comp=cmp;
  x:raze {[x] w:"an extension file of ",$[10h=type x`role;x`role;", " sv string (),x`role];
    {[w;f] (f;w;".comp.extend")}[w] each $[10h=type x`load;enlist x`load;x`load]} each select from X where comp=cmp;
  r,x,({(x;"a catalog file";".comp.catalog")} each m`catalog),{(x;"a common file";".comp.common")} each m`common};
// those that are not files, each "component.q:line: ..." with the line that names it. A relative path is
// relative to the repository, so a component written for components/<name> and kept outside the repository
// names files that are not there: the message says how an add-on names its own
.gen.missing:{[home;R;X;D;M;cmp]
  dir:D cmp; d:.needs.expand[home;dir]; cq:d,"/component.q"; L:.needs.lines cq;
  c:.gen.cells[R;X;M cmp;cmp]; c:c where {[home;x] a:.needs.abs[home;x 0]; (0<count a)&not .gen.has a}[home] each c;
  c:c (c[;0])?distinct c[;0];                                              // a file several rows name, once
  {[home;dir;d;cmp;cq;L;x] p:x 0; a:.needs.abs[home;p];
    k:$[(d,"/")~(1+count d)#p;(count d)_p;p];                              // the text component.q has: a path, or what follows .comp.dir
    i:first where .gen.in[k] each L; if[null i; i:first where .gen.in[x 2] each L]; if[null i; i:0];
    own:"components/",(string cmp),"/"; o:$[own~(count own)#p;(count own)_p;"<its path in the add-on>"];
    (.gen.rel[home;cq]),":",(string 1+i),": ",(x 1)," ",p," is not a file",
      $[(not dir like "$RA_HOME*")&not (first p) in "$/";
        ": a path in component.q is relative to the repository (",a,"), so an add-on outside it names its own files from .comp.dir: .comp.dir,\"/",o,"\"";
        $[a~p;"";" (",a,")"]]}[home;dir;d;cmp;cq;L] each c};

// a component's needs and settings, from the source -> (needs with comp; .needs.build's result). A file that is
// not there declares nothing here; .gen.missing reports it
.gen.build:{[home;R;X;D;M;cmp]
  m:M cmp; S:.needs.srcs[home;select from R where comp=cmp;select from X where comp=cmp];
  S:S,.needs.every[home;m`catalog;m`common]; S:S where .gen.has each S`file;
  b:.needs.build[.gen.header;home;D cmp;S];
  (update comp:cmp from b`needs;b)};

.gen.main:{[]
  a:.Q.opt .z.x;
  if[not (`contract in key a)&`what in key a; -2 "usage: q core/scripts/generate.q -contract <dir>/contract -what needs|cards [-stacks <dir>] [-roots s,...] [-extras 1] [-check 1]"; exit 1];
  ck:(enlist "1")~first a`check; what:`$first a`what;
  c:get hsym `$first a`contract; home:c`home; D:c`dirs; R:c`roles; X:c`extend;
  inRepo:{x like "$RA_HOME*"} each value D;
  ex:(enlist "1")~first a`extras;
  cs:(key D) where $[ex;not inRepo;inRepo];
  B:.gen.build[home;R;X;D;c`man] each key D;
  if[what=`needs;
    {[ck;home;c;B;cmp] D:c`dirs; b:(B (key D)?cmp) 1; dir:D cmp; d:.needs.expand[home;dir];
      if[count e:.gen.missing[home;c`roles;c`extend;D;c`man;cmp],.gen.err[home] each b`errors; .gen.errs,:e; :()];
      .gen.put[ck;d,"/needs.q";$[count[b`needs]|count b`env;.needs.render[cmp;dir;{delete file from x} b`needs;b`env;b`from];()];.gen.fix dir]}[ck;home;c;B] each cs];
  if[what=`snapshots;
    if[not (`stacks in key a)&`roots in key a; -2 "generate: -what snapshots needs -stacks and -roots"; exit 1];
    sd:first a`stacks;
    {[ck;sd;s] p:sd,"/root/",(string s),"/"; ok:count .needs.lines p,"stack.json"; d:.gen.home,"/stacks/",(string s),"/";
      .gen.put[ck;d,"stack.json";$[ok;.needs.lines p,"stack.json";()];""];
      .gen.put[ck;d,"refusal.json";$[ok;();.needs.lines p,"refusal.json"];""]}[ck;sd] each `$"," vs first a`roots];
  if[what=`cards;
    if[not `stacks in key a; -2 "generate: -what cards needs -stacks <dir>"; exit 1];
    sd:first a`stacks;
    .card.C:c; .card.home:home; .card.N:raze B[;0];
    .card.roots:`$$[`roots in key a;"," vs first a`roots;()];
    .card.S:(enlist `)!enlist (::);                                        // general, so a stack's dict and a refusal both fit
    {[sd;s] .card.S[s]:.j.k raze .needs.lines sd,"/root/",(string s),"/stack.json"}[sd] each .card.roots;
    od:$[()~key hsym `$sd,"/own";`symbol$();key hsym `$sd,"/own"];
    {[sd;D;o] p:sd,"/own/",(string o),"/"; t:first .needs.lines p,"target"; n:first where (value D)~\:t; if[null n;:()];
      j:$[count .needs.lines p,"stack.json";.j.k raze .needs.lines p,"stack.json";" " sv trim each .needs.lines p,"error"];
      .card.S[`$"own:",string (key D) n]:j}[sd;D] each od;
    knobs:{[sd;s] .needs.lines sd,"/root/",(string s),"/knobs"}[sd] each .card.roots;
    {[ck;D;cmp] .gen.put[ck;(.needs.expand[.card.home;D cmp]),"/CARD.md";.card.comp cmp;.gen.fix D cmp]}[ck;D] each cs;
    if[not ex;
      {[ck;s;k] .gen.put[ck;.gen.home,"/stacks/",(string s),".md";.card.stack[s;k];""]}[ck]'[.card.roots;knobs];
      .gen.put[ck;.gen.home,"/CATALOG.md";.card.index[cs;.card.roots];""]]];
  if[count .gen.errs; -2 each "generate: ",/:.gen.errs; exit 1];
  -1 "generate: ",(string what)," ",$[ck;"current";"up to date"]," (",(string .gen.n)," files)";
  exit 0};

$[count getenv`GEN_DEBUG; .gen.main[]; @[.gen.main;::;{-2 "generate: internal error: ",x; exit 1}]];
