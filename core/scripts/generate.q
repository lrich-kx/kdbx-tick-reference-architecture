// core/scripts/generate.q — the catalog step's generator: each component's needs.q, from its scripts' @needs.
//
//   q core/scripts/generate.q -contract <dir>/contract [-extras 1] [-check 1]
//
// Reads the tables resolve.q -contract <dir> saves, parses the qdoc header of every role script and extension
// file with kx.ax's parser (core/scripts/qdoc.q) and writes, beside each component's component.q, the needs.q
// the resolver loads (core/scripts/needs.q). A component whose files declare no @needs gets none, and an old
// one is removed. It covers the in-repo components, or with -extras 1 the -extra directories (add-ons).
// -check 1 writes nothing and fails when a file differs. Run by core/scripts/catalog.sh, not by hand.
// Exits 0, or 1 after printing "generate: <problem>" for each problem.

.gen.home:{[] f:string .z.f; if[not "/"=first f;f:(first system "pwd"),"/",f]; {(last where x="/")#x}/[3;f]}[];
system "l ",.gen.home,"/core/scripts/qdoc.q";
system "l ",.gen.home,"/core/scripts/needs.q";

.gen.errs:();
.gen.rel:{[home;p] h:home,"/"; $[h~(count h)#p;(count h)_p;p]};
.gen.main:{[]
  a:.Q.opt .z.x;
  if[not `contract in key a; -2 "usage: q core/scripts/generate.q -contract <dir>/contract [-extras 1] [-check 1]"; exit 1];
  ck:(enlist "1")~first a`check;
  c:get hsym `$first a`contract; home:c`home; D:c`dirs;
  inRepo:{x like "$RA_HOME*"} each value D;
  cs:(key D) where $[(enlist "1")~first a`extras;not inRepo;inRepo];
  R:c`roles; X:c`extend; n:0;
  {[ck;home;R;X;D;cmp]
    dir:D cmp; d:.needs.expand[home;dir];
    S:.needs.srcs[home;select from R where comp=cmp;select from X where comp=cmp];
    b:.needs.build[.qd.block;home;dir;S];
    if[count b`errors; .gen.errs,:{[home;e] (.gen.rel[home;e 0]),": ",e 1}[home] each b`errors; :()];
    f:d,"/needs.q"; have:.needs.lines f;
    want:$[count b`needs;.needs.render[cmp;dir;{delete file from x} b`needs;b`from];()];
    if[have~want; :()];
    if[ck; .gen.errs,:enlist (.gen.rel[home;f]),": stale; run core/scripts/catalog.sh",$[dir like "$RA_HOME*";"";" ",dir]; :()];
    $[count want;(hsym `$f) 0: want;hdel hsym `$f];
    -1 "generate: ",$[count want;"wrote ";"removed "],.gen.rel[home;f]}[ck;home;R;X;D] each cs;
  if[count .gen.errs; -2 each "generate: ",/:.gen.errs; exit 1];
  -1 "generate: needs.q ",$[ck;"current";"up to date"]," for ",(string count cs)," components";
  exit 0};

$[count getenv`GEN_DEBUG; .gen.main[]; @[.gen.main;::;{-2 "generate: internal error: ",x; exit 1}]];
