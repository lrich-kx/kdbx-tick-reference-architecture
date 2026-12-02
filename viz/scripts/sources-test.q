// viz/scripts/sources-test.q — checks viz/scripts/sources.q against the iw stack.
//
//   Q=~/.kx-modules/bin/q viz/scripts/resolve-stacks.sh     writes viz/public/stacks/iw/stack.json
//   q viz/scripts/sources-test.q [-in <dir with stack.json>]    (default: viz/public/stacks/iw; RA_HOME or the cwd is the repo)
//
// Runs sources.q on the stack into a temporary file and checks what the visualizer relies on. Exits 1 on a failure.

.t.home:$[count h:getenv`RA_HOME;h;first system"pwd"];
.t.opt:.Q.opt .z.x;
.t.in:$[`in in key .t.opt;first .t.opt`in;.t.home,"/viz/public/stacks/iw"];
.t.q:$[count e:getenv`Q;e;1_string first .z.X];
.t.out:first system "mktemp /private/tmp/sources-test.XXXXXX";
if[()~key hsym `$.t.in,"/stack.json";-2 "sources-test: no stack.json in ",.t.in,"; run viz/scripts/resolve-stacks.sh first";exit 1];
system .t.q," ",.t.home,"/viz/scripts/sources.q -in ",.t.in," -out ",.t.out," -q < /dev/null";
J:.j.k "\n" sv read0 hsym `$.t.out;
system "rm -f ",.t.out;
F:J`files; I:J`instances; S:.j.k "\n" sv read0 hsym `$.t.in,"/stack.json";
.t.n:0; .t.f:0;
.t.check:{[nm;ok] .t.n+:1; if[not ok;.t.f+:1]; -1 $[ok;"ok   ";"FAIL "],nm;};
.t.param:{[f;flag] first (F[`$f][`qdoc][`params]) where {x[`flag]~y}[;flag] each F[`$f][`qdoc][`params]};

SI:S`instances; names:`$({x`name} each SI);
.t.script:{c:x`cmd; f:first c where c like "*.q"; $[f like "$RA_HOME/*";(count "$RA_HOME/")_f;f]};
.t.check["every stack.json instance is in instances";(asc names)~asc key I];
.t.check["every instance's list starts with its script";all {[I;i] (first I `$i`name)~.t.script i}[I] each SI];
.t.check["every listed file is in files";all {[F;I;n] all (`$I n) in key F}[F;I] each key I];
.t.check["every file has source and qdoc";all {all `source`qdoc in key x} each F];
.t.check["core/src/tick.q has a fileoverview";0<count F[`$"core/src/tick.q"][`qdoc][`fileoverview]];
p:.t.param["core/src/rdb.q";"-tpPort"];
.t.check["rdb.q -tpPort needs tickerplant";"tickerplant"~p[`needs][`capability]];
.t.check["rdb.q -tpPort flow is pull";"pull"~p[`needs][`flow]];
.t.check["fh.q -tpPort flow is push";"push"~(.t.param["core/src/fh.q";"-tpPort"])[`needs][`flow]];
.t.check["rdb.q -tpHost has no need";not 99h=type (.t.param["core/src/rdb.q";"-tpHost"])`needs];
.t.check["tick.q provides the tickerplant capability";"tickerplant" in {x`name} each F[`$"core/src/tick.q"][`qdoc][`capability]];
fn:F[`$"core/src/tick.q"][`qdoc][`functions];
.t.check["tick.q functions carry the 1-based line of their definition";0<count fn];
.t.check["each function line starts with its name";all {[L;f] (f`name)~(count f`name)#L -1+`long$f`line}[ "\n" vs F[`$"core/src/tick.q"][`source]] each fn];
.t.check["env settings parsed";0<count F[`$"core/src/rdb.q"][`qdoc][`env]];
-1 string[.t.n-.t.f]," of ",string[.t.n]," passed";
exit .t.f>0;
