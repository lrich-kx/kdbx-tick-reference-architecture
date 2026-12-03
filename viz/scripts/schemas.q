// viz/scripts/schemas.q — the tables a resolved stack carries, with the placement its deployment catalog gives
// them, for the Stack Visualizer's simulation (stack.json has neither).
//
//   q viz/scripts/schemas.q -in <dir with stack.json> -out <file.json>
//
// Reads SCHEMA_DIR (a colon-separated list of directories) and CATALOG_FILE from stack.json's env, loads the schema
// files and the catalog as a process of the stack does (core/utils/catalog.q), then each component's `.comp.catalog`
// files in stack order (the early extensions: intraday-writedown adds the `idb tier, dual-mode places content and
// vectors). Nothing else of main.q runs, and nothing is started or written but the output file.
//
// Writes one JSON document, deterministic for a stack:
//   tiers   the catalog's tiers after the extensions
//   tables  [{ name, file, columns:[{name,type}], tiers, streaming, partitioned, staging, cataloged }]
//           in schema-file order (files as main.q loads them, a file's tables by name). `type` is q's type name
//           ("float", "timespan", "symbol"), with [] for a list column, "string" for chars and "any" for a general
//           list; `file` is repo-relative; `staging` is an empty placement (rides the tickerplant only);
//           `cataloged` is false for a table in SCHEMA_DIR the catalog does not name (the stack's own processes
//           refuse such a stack).
// $RA_HOME is the environment's, else the repo this script is in.

.sc.home:$[count h:getenv`RA_HOME;h;[f:string .z.f; f:$[f like "/*";f;(first system"pwd"),"/",f]; "/" sv -3_"/" vs f]];
.sc.opt:.Q.opt .z.x;
.sc.arg:{[k] if[not k in key .sc.opt;-2 "usage: q viz/scripts/schemas.q -in <dir with stack.json> -out <file.json>";exit 1]; first .sc.opt k};
.sc.abs:{[p] p:ssr[p;"$RA_HOME";.sc.home]; $[p like "/*";p;.sc.home,"/",p]};
.sc.rel:{[p] $[p like (.sc.home,"/*");(1+count .sc.home)_p;p]};
.sc.warn:{[m] -2 "schemas: ",m;};

S:.j.k "\n" sv read0 hsym `$(.sc.arg`in),"/stack.json";
E:S`env;

// ---- the catalog's definitions, as core/utils/catalog.q makes them before the file loads --------------------------
.catalog.tiers:`rdb`hdb;
.catalog.roles:(`symbol$())!`symbol$();
.catalog.validators:()!();
.catalog.addTier:{[tier] .catalog.tiers:distinct .catalog.tiers,tier};
.catalog.staging:{[] key[.catalog.placement] where 0=count each value .catalog.placement};
.catalog.persisted:{[] .catalog.streaming inter .catalog.partitioned};

// ---- schema files ----------------------------------------------------------------------------------------------
.sc.files:();                                              // (table; repo-relative file) pairs, in load order
.sc.loadDir:{[d]
  p:hsym `$d; if[()~key p;.sc.warn "schema directory not found: ",d;:()];
  fs:f where (string f:key p) like "*.q";
  {[p;f] b:tables`.; system "l ",1_string .Q.dd[p;f]; r:.sc.rel 1_string .Q.dd[p;f]; .sc.files,:{(x;y)}[;r] each asc tables[`.] except b}[p] each fs;
 };
.sc.loadDir each .sc.abs each ":" vs $[`SCHEMA_DIR in key E;E`SCHEMA_DIR;""];
.sc.tabs:first each .sc.files;
.sc.fmap:.sc.tabs!last each .sc.files;

// ---- the catalog, then each component's early extensions -------------------------------------------------------------
.sc.try:{[f] @[system;"l ",f;{[f;e] .sc.warn f,": ",e}[f]]; 1b};
cf:$[`CATALOG_FILE in key E;.sc.abs E`CATALOG_FILE;.sc.home,"/config/catalog.q"];
$[()~key hsym `$cf; .sc.warn "catalog not found: ",cf; .sc.try cf];

// component.q is pure data: evaluate it with the .comp.* it assigns into declared, as the resolver does
.sc.compFile:{[c]
  c:string c; f:.sc.home,"/components/",c,"/component.q";
  if[not ()~key hsym `$f;:f];
  X:(),S`extras; x:X where X like "*",c; if[count x;f:.sc.abs[first x],"/component.q"; if[not ()~key hsym `$f;:f]];
  ""};
// the .comp.catalog statement of a component.q, read as text and evaluated alone (the file as a whole is the
// resolver's to evaluate); it may run over several lines
.sc.catalogFiles:{[c]
  f:.sc.compFile c; if[0=count f;:()];
  L:{$[0<count p:x ss "//";(first p)#x;x]} each read0 hsym `$f; i:first where L like ".comp.catalog:*";
  if[null i;:()];
  o:first where {x like "*;"} each trim each i _ L; if[null o;:()];
  v:trim (count ".comp.catalog:")_" " sv trim each L i+til 1+o; v:-1_v;
  r:@[value;v;{[f;e] .sc.warn f,": .comp.catalog: ",e; ()}[f]];
  $[10h=type r;enlist r;r]};
.sc.ext:raze .sc.catalogFiles each `$S`components;
{[f] f:.sc.abs f; if[()~key hsym `$f;.sc.warn "catalog file not found: ",f;:()]; .sc.try f} each .sc.ext;

// ---- out ---------------------------------------------------------------------------------------------------------
.sc.names:(" bgxhijefcspmdznuvt")!("any";"boolean";"guid";"byte";"short";"int";"long";"real";"float";"char";"symbol";"timestamp";"month";"date";"datetime";"timespan";"minute";"second";"time");
.sc.type:{[c] if[c=" ";:"any"]; if[c="C";:"string"]; n:.sc.names lower c; $[c in .Q.A;n,"[]";n]};
.sc.col:{[m;c] `name`type!(string c;.sc.type m[c;`t])};
.sc.syms:{[x] (),$[11h=abs type x;x;`symbol$()]};
.sc.table:{[t]
  m:meta t; cs:.sc.col[m] each (0!m)`c; pl:.catalog.placement; inCat:t in key pl;
  tiers:$[inCat;.sc.syms pl t;`symbol$()];
  `name`file`columns`tiers`streaming`partitioned`staging`cataloged!(string t;.sc.fmap t;
    $[1=count cs;enlist first cs;cs];string each tiers;t in .catalog.streaming;t in .catalog.partitioned;inCat and 0=count tiers;inCat)};
R:`tiers`tables!(string each .catalog.tiers;.sc.table each .sc.tabs);
(hsym `$.sc.arg`out) 0: enlist .j.j R;
-1 "schemas: ",(string count .sc.tabs)," tables, tiers ",(" " sv string .catalog.tiers)," -> ",.sc.arg`out;
exit 0;
