// viz/scripts/schemas-test.q — checks viz/scripts/schemas.q against the resolved core, iw and dm stacks.
//
//   Q=~/.kx-modules/bin/q viz/scripts/resolve-stacks.sh     writes viz/public/stacks/<stack>/stack.json
//   q viz/scripts/schemas-test.q [-in <stacks dir>]         (default: viz/public/stacks; RA_HOME or the cwd is the repo)
//
// Runs schemas.q on each stack into a temporary file, checks what the simulation relies on, and that two runs write the
// same bytes. Exits 1 on a failure.

.t.home:$[count h:getenv`RA_HOME;h;first system"pwd"];
.t.opt:.Q.opt .z.x;
.t.in:$[`in in key .t.opt;first .t.opt`in;.t.home,"/viz/public/stacks"];
.t.q:$[count e:getenv`Q;e;first .z.X];
.t.n:0; .t.f:0;
.t.check:{[nm;ok] .t.n+:1; if[not ok;.t.f+:1]; -1 $[ok;"ok   ";"FAIL "],nm;};
.t.run:{[s]
  d:.t.in,"/",s; if[()~key hsym `$d,"/stack.json";-2 "schemas-test: no stack.json in ",d,"; run viz/scripts/resolve-stacks.sh first";exit 1];
  o:first system "mktemp /private/tmp/schemas-test.XXXXXX";
  system .t.q," ",.t.home,"/viz/scripts/schemas.q -in ",d," -out ",o," -q < /dev/null > /dev/null";
  r:read0 hsym `$o; system "rm -f ",o; r};
.t.load:{[s] .j.k "\n" sv .t.run s};
.t.tab:{[J;n] first J[`tables] where {x[`name]~y}[;n] each J`tables};

.t.type:{[t;n] first (t[`columns][;`type]) where (`$t[`columns][;`name])=`$n};
C:.t.load "core"; I:.t.load "iw"; D:.t.load "dm";
.t.check["core: tiers are rdb and hdb";(C`tiers)~("rdb";"hdb")];
.t.check["core: the sample tables, in schema-file order";(`$C[`tables][;`name])~`energy`energyRaw`weather`weatherHeatIndex];
.t.check["core: the schema file is recorded";all {x[`file]~"samples/schemas/sample-schemas.q"} each C`tables];
e:.t.tab[C;"energy"]; r:.t.tab[C;"energyRaw"];
.t.check["core: energy streams, is partitioned, is not staging";(e`streaming)&(e`partitioned)&not e`staging];
.t.check["core: energyRaw is staging, on no tier";(r`staging)&(0=count r`tiers)&not r`streaming];
.t.check["core: columns carry q type names";(`$e[`columns][;`type])~`timespan`symbol`time`float];
.t.check["core: column names";(`$e[`columns][;`name])~`time`sym`timeWindow`consumption];
.t.check["iw: the catalog's extension adds the idb tier";(I`tiers)~("rdb";"hdb";"idb")];
.t.check["iw: energy is placed on idb too";"idb" in (.t.tab[I;"energy"])`tiers];
.t.check["iw: the staging table stays off idb";0=count (.t.tab[I;"energyRaw"])`tiers];
c:.t.tab[D;"content"]; v:.t.tab[D;"vectors"];
.t.check["dm: content and vectors are in the bundle";all 99h=type each (c;v)];
.t.check["dm: hdb only, partitioned, never streamed";all {(x[`tiers]~enlist "hdb")&(x`partitioned)&not x`streaming} each (c;v)];
.t.check["dm: their file is the component's";(c`file)like "components/dual-mode/schemas/*"];
.t.check["dm: a general-list column is any";("any";"symbol")~(.t.type[c;"content"];.t.type[c;"sourceType"])];
.t.check["dm: the sample tables are still there";all `energy`weather in `$D[`tables][;`name]];
.t.check["a stack's bundle is the same bytes twice";(.t.run "iw")~.t.run "iw"];
-1 string[.t.n-.t.f]," of ",string[.t.n]," passed";
exit .t.f>0;
