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
// Exits 0, or 1 after printing "generate: <problem>" for each problem.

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

// a component's needs and settings, from the source -> (needs with comp; .needs.build's result)
.gen.build:{[home;R;X;D;M;cmp]
  m:M cmp; S:.needs.srcs[home;select from R where comp=cmp;select from X where comp=cmp];
  b:.needs.build[.qd.header;home;D cmp;S,.needs.every[home;m`catalog;m`common]];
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
    {[ck;home;D;B;cmp] b:(B (key D)?cmp) 1; dir:D cmp; d:.needs.expand[home;dir];
      if[count b`errors; .gen.errs,:{[home;e] (.gen.rel[home;e 0]),": ",e 1}[home] each b`errors; :()];
      .gen.put[ck;d,"/needs.q";$[count[b`needs]|count b`env;.needs.render[cmp;dir;{delete file from x} b`needs;b`env;b`from];()];.gen.fix dir]}[ck;home;D;B] each cs];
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
