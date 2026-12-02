// viz/scripts/sources.q — the q files every instance of a resolved stack loads, with their source and parsed qdoc,
// for the Stack Visualizer (stack.json has neither).
//
//   q viz/scripts/sources.q -in <dir with stack.json> -out <file.json>
//
// Writes one JSON document:
//   files      repo-relative path -> `source` (the file's text) and `qdoc` (below), for every file any instance loads
//   instances  instance name -> its files, in this order:
//                1. the role's script (the first .q token of its cmd)
//                2. its extension files (stack.json's `load`: what RA_EXT_<NAME> hands .ra.extend)
//                3. the core files the script and those extension files load themselves, by a literal
//                   .ra.corePath"<file>" (tick.q loads src/u.q, gw.q loads utils/rest.q)
//                4. the catalog files (RA_EXT_ALL, which core/utils/main.q loads in every process after catalog.q)
//                5. the common files (.comp.common in core/component.q: main.q and the files it loads)
//              The order a process runs them in is 1, then 5 and 4 (main.q is the script's first load), then 2 at
//              .ra.extend; the list is in reading order, not execution order.
// qdoc is { fileoverview; params; env; capability; functions }:
//   params     [{ flag, type, optional, doc, needs }]  needs is { capability, pair, nowait, flow } or null
//   env        [{ setting, meaning }]                  the @env lines
//   capability [{ name, meaning }]                     the @capability lines
//   functions  [{ name, doc, line }]                   each definition a doc block sits directly above; line is 1-based
// The comments are read by core/scripts/qdoc.q's parser (whichever it chooses on this machine) and the @needs words
// by core/scripts/needs.q, as the catalog step does. A path outside the repo stays absolute.
// $RA_HOME in stack.json is stripped; RA_HOME is the environment's, else the repo this script is in.

.vs.home:$[count h:getenv`RA_HOME;h;[f:string .z.f; f:$[f like "/*";f;(first system"pwd"),"/",f]; "/" sv -3_"/" vs f]];
system "l ",.vs.home,"/core/scripts/needs.q";
system "l ",.vs.home,"/core/scripts/qdoc.q";
.vs.opt:.Q.opt .z.x;
.vs.arg:{[k] if[not k in key .vs.opt;-2 "usage: q viz/scripts/sources.q -in <dir with stack.json> -out <file.json>";exit 1]; first .vs.opt k};

// ---- paths -----------------------------------------------------------------------------------------------------
.vs.rel:{[p] $[p like "$RA_HOME/*";(count "$RA_HOME/")_p;p]};              // as stack.json writes it -> repo-relative
.vs.abs:{[p] $[p like "/*";p;.vs.home,"/",p]};
.vs.hs:{[p] hsym `$.vs.abs p};
.vs.words:{x where 0<count each x:" " vs x};

// ---- what every process loads ----------------------------------------------------------------------------------
// .comp.common, read from core/component.q as the resolver reads it (the statement may run over several lines)
.vs.common:{
  L:read0 .vs.hs "core/component.q"; i:first where L like ".comp.common:*";
  if[null i;:()];
  t:(i+first where {x like "*);*"} each i _ L)-i; B:(t+1)#i _ L;
  B:{$[0<count p:x ss "//";(first p)#x;x]} each B;                           // drop trailing comments
  v:trim (count ".comp.common:")_" " sv B; value $[";"=last v;-1_v;v]};
.vs.COMMON:.vs.common[];

// the core files a file loads itself: a literal .ra.corePath"<file>" on a line that is not a comment
.vs.direct:{[f]
  L:read0 .vs.hs f; L:L where not .vs.isC each L;
  raze {[l] p:l ss ".ra.corePath\""; if[0=count p;:()]; s:(count ".ra.corePath\"")+first p; r:s _ l; enlist "core/",(r?"\"")#r} each L};

// ---- an instance's files ---------------------------------------------------------------------------------------
.vs.script:{[cmd] c:cmd where cmd like "*.q"; $[count c;.vs.rel first c;""]};
.vs.strs:{$[10h=type x;enlist x;x]};
.vs.instFiles:{[i]
  s:.vs.script i`cmd; ld:.vs.rel each .vs.strs i`load;
  ea:.vs.rel each .vs.words $[`RA_EXT_ALL in key i`env;i[`env]`RA_EXT_ALL;""];
  own:$[count s;enlist s;()],ld;
  dr:raze .vs.direct each own where not own like "*.py";
  distinct own,dr,ea,.vs.COMMON};

// ---- one file's qdoc -------------------------------------------------------------------------------------------
.vs.t:{[ty;t] $[98h=type t;.needs.val each (t`lines) where (t`tagType)=`$ty;()]};     // the lines of each tag of a type
.vs.over:{[t] " " sv .vs.words " " sv raze {[t;ty] .vs.t[ty;t]}[t] each ("@fileoverview";"@overview";"@desc";"@description")};
.vs.param:{[nd;l]
  w:.vs.words l; fl:first w; ty:$[(1<count w)&"{"~first w 1;w 1;""];
  a:fl except "[]"; n:select from nd where arg~\:a;
  nn:$[count n;[x:first n; `capability`pair`nowait`flow!(string x`provides;x`pair;not x`wait;string x`flow)];(::)];
  `flag`type`optional`doc`needs!(a;-1_1_ty;"["=first fl;" " sv (1+0<count ty)_w;nn)};
.vs.envs:{[t] {w:.vs.words x; `setting`meaning!(first w;" " sv 1_w)} each .vs.t["@env";t]};
.vs.caps:{[t] {w:.vs.words x; `name`meaning!(first w;" " sv 1_w)} each .vs.t["@capability";t]};

// the documented definitions: a doc block (// lines, one a tag) directly above a line that defines a name
.vs.defName:{[l] if[(0=count l)|first[l] in " \t/";:""]; i:first where not l in .Q.an,"._"; $[(not null i)&i>0;$[":"=l i;i#l;""];""]};
.vs.isC:{[l] l:trim l; (0<count l)&"/"=first l};
.vs.cands:{[L]
  r:(); i:1;
  while[i<count L;
    n:.vs.defName L i;
    if[(0<count n)&.vs.isC L i-1;
      j:i-1; while[(j>0)&.vs.isC L j-1;j-:1];
      B:L j+til i-j;
      if[(j>0)&any {(.vs.isC x)&0<count (trim x) ss "@"} each B; r,:enlist `name`line`block!(n;i+1;B)]];
    i+:1];
  r};
// a doc block's text, read from the comment lines: what follows @desc (or @description, @overview, @fileoverview) up
// to the next tag, else the plain comment lines above the first tag
.vs.raw:{[B] B:trim each 2_/:trim each B where .vs.isC each B; s:where B like "@*";
  d:s where {first[.vs.words x] in ("@desc";"@description";"@overview";"@fileoverview")} each B s;
  $[count d;[e:first s where s>first d; e:$[null e;count B;e]; " " sv .vs.words " " sv (1_.vs.words B first d),(1+first d)_(e)#B];
    " " sv .vs.words " " sv (first s)#B]};
// The parser's per-item output is used only where it names the item (the pure-q parser's @name); kx.ax's artifacts
// carry no name and are not one per definition, so there the block is read as above.
.vs.named:{[it] if[not 98h=type first it;:(()!())]; n:{first .vs.t["@name";x]} each it; k:where 0<count each n;
  (`$n k)!.vs.over each it k};
.vs.funcs:{[f]
  L:read0 .vs.hs f; c:.vs.cands L; if[0=count c;:()];
  nm:.vs.named .qd.items .vs.abs f;
  {[nm;x] `name`doc`line!(x`name;$[(`$x`name) in key nm;nm `$x`name;.vs.raw x`block];x`line)}[nm] each c};

.vs.qdoc:{[f]
  t:.qd.header .vs.abs f; nd:first .needs.fromTags t;
  `fileoverview`params`env`capability`functions!(.vs.over t;.vs.param[nd] each .vs.t["@param";t];.vs.envs t;.vs.caps t;.vs.funcs f)};

// ---- the document ----------------------------------------------------------------------------------------------
.vs.main:{
  d:.vs.arg`in; o:.vs.arg`out;
  j:.j.k "\n" sv read0 hsym `$d,"/stack.json";
  I:j`instances; I:$[99h=type I;enlist I;I];
  n:{x`name} each I; F:.vs.instFiles each I;
  fs:distinct raze F; fs:fs where {not ()~key .vs.hs x} each fs;
  miss:(distinct raze F) except fs;
  if[count miss;-2 "sources: not found, left out: ",", " sv miss];
  F:{[fs;x] x where x in fs}[fs] each F;
  files:(`$fs)!{`source`qdoc!("\n" sv read0 .vs.hs x;.vs.qdoc x)} each fs;
  doc:`files`instances!(files;(`$n)!F);
  (hsym `$o) 0: enlist .j.j doc;
  -1 "sources: ",(string count fs)," files, ",(string count n)," instances -> ",o};

if[not (enlist "1")~getenv`SOURCES_NO_MAIN; .vs.main[]; exit 0];
