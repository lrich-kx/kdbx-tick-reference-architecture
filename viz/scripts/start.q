// viz/scripts/start.q — what the Stack Visualizer's start page lists (viz/README.md, Start page). A lister: it reads
// files as text and loads no component.q; what the resolver makes of a component shows when a composition opens.
//
//   q viz/scripts/start.q -roots <roots.tsv> -snapshots <dir> -out <file.json> [-config <dir>] [-private <dir>] [-static 1]
//
//   -roots      one line per root stack: name TAB components (comma separated) TAB its scale knobs (K=V, space separated),
//               as tests/resolver/stacks.sh has them (viz.sh and core/scripts/catalog.sh write the file)
//   -snapshots  the directory of the root stacks' snapshots: <dir>/<stack>/stack.json, or refusal.json for a stack the
//               resolver refuses (the repository's stacks/, which the catalog step commits)
//   -config     the per-user config directory: its viz.json names the registered add-on repositories, and its
//               *.stack.env files are listed as stack files
//   -private    a directory for two files the server reads and never serves: addons.tsv (repository TAB add-on TAB its
//               directory) and files.tsv (repository, empty for the config directory, TAB stack file TAB its path)
//   -static 1   the read-only model of the documentation site: root stacks and the repository's components, no path
//
// Writes one JSON document:
//   core        this core's version
//   readOnly    true with -static
//   roots       [{ name, components, scale, knobs, resolves, instances, exposed, refusal, command, vizCommand }]
//               from the snapshot: resolves is null when there is none; refusal is { kind, message }
//   components  [{ name, dir, purpose, copies }] the repository's attachable components
//   repos       [{ name, path, missing, addons:[{ name, dir, purpose, copies }], stackFiles }] one per registered
//               repository, searched for every component.q below its path (not in a hidden directory, node_modules
//               or a _template). An add-on is named as the resolver names it: by the `.comp.name` its component.q
//               sets, read as text (a line `.comp.name:` then a symbol or string literal), else by its directory.
//               That name is what the page shows, what a composition's URL carries (<repository>:<name>) and what
//               stack.json's `addons` holds. One found in several directories is listed once (the shallowest),
//               with `copies`
//   stackFiles  [{ name, repo, components, addons, scale }] the config directory's; `repo` is null there
//
// The purpose is the `- **Purpose:**` line of the component's CARD.md or README.md, else the README's first line of
// prose. A stack file is read as text (its three STACK_ lines, indented or not, with or without `export`), never
// sourced.

.st.home:$[count h:getenv`RA_HOME;h;[f:string .z.f; f:$[f like "/*";f;(first system"pwd"),"/",f]; "/" sv -3_"/" vs f]];
.st.opt:.Q.opt .z.x;
.st.get:{[k;d] $[k in key .st.opt;first .st.opt k;d]};
if[not all `roots`snapshots`out in key .st.opt; -2 "usage: q viz/scripts/start.q -roots <roots.tsv> -snapshots <dir> -out <file.json> [-config <dir>] [-private <dir>] [-static 1]"; exit 1];
.st.static:"1"~first .st.get[`static;"0"];

.st.isdir:{11h=type key hsym `$x};
.st.lines:{[f] $[0=count f;();-11h=type key h:hsym `$f;@[read0;h;{()}];()]};   // a file's lines; none when it is not a file
.st.list:{[s] x:" " vs ssr[s;",";" "]; x where 0<count each x};
.st.core:{x where not x in " \t"} raze .st.lines .st.home,"/core/VERSION";

// ---- a component or an add-on: its directory's name and its purpose ----------------------------------------------
.st.purpose:{[d]
  p:{[f] L:.st.lines f; L:L where L like "- [*][*]Purpose:[*][*]*"; $[count L;trim 14_first L;""]} each (d,"/CARD.md";d,"/README.md");
  if[count p:p where 0<count each p; :first p];
  L:trim each .st.lines d,"/README.md";
  L:L where (0<count each L)&not (L like "#*")|(L like "<!--*")|(L like "![[]*")|L like "[[]![[]*";
  $[count L;first L;""]};
.st.lstrip:{(count[x]&(x in " \t")?0b)_x};                                  // without its leading blanks and tabs
// the name a component.q gives itself, read as text and never loaded: the first line that starts `.comp.name:` and
// goes on with a symbol (`name, `$"name") or a string ("name"); the directory's name when there is none, or when the
// name is not one a URL and a command line can carry
.st.cname:{[d]
  L:.st.lstrip each .st.lines d,"/component.q"; L:L where L like ".comp.name:*";
  n:$[count L;{[s] s:.st.lstrip 11_s; s:$[s like "`$\"*";2_s;s];
      $["\""=first s;(count[s]&(1_s)?"\"")#1_s; "`"=first s;{(count[x]&(x in .Q.an)?0b)#x} 1_s; ""]} first L;""];
  $[.st.okname n;n;last "/" vs d]};
// d: its directory; shown: that directory as the page shows it
.st.fact:{[d;shown] `name`dir`purpose`copies!(.st.cname d;shown;.st.purpose d;1)};
.st.comps:{[]
  c:string key hsym `$.st.home,"/components";
  c:c where {(not "_"=first x)&(not x~"deploy")&-11h=type key hsym `$.st.home,"/components/",x,"/component.q"} each c;
  {.st.fact[.st.home,"/components/",x;"components/",x]} each c};

// ---- root stacks, from their snapshots --------------------------------------------------------------------------
.st.root:{[snap;l]
  p:3#("\t" vs l),("";""); nm:p 0; cs:.st.list p 1; kn:.st.list p 2;
  kd:(`$first each "=" vs/: kn)!last each "=" vs/: kn;
  sc:$[`RA_SCALE in key kd;"J"$kd`RA_SCALE;0N]; kd:(key[kd] except `RA_SCALE)#kd;
  pre:raze {(string x),"=",y," "}'[key kd;value kd];
  args:$[count cs;" -c ",","sv cs;""],$[null sc;"";" -m ",string sc];
  r:`name`components`scale`knobs`resolves`instances`exposed`refusal`command`vizCommand!
    (nm;cs;sc;kd;(::);(::);();(::);pre,"core/scripts/stack.sh up",args;pre,"viz/viz.sh",$[count cs;"";" -c ''"],args);
  d:snap,"/",nm,"/";
  S:(); if[count sj:.st.lines d,"stack.json"; S:.j.k raze sj; r[`resolves]:1b];
  if[count rj:.st.lines d,"refusal.json"; R:.j.k raze rj; S:R`stack; r[`resolves]:0b; r[`refusal]:`kind`message!(R`kind;R`message)];
  if[99h=type S;
    r[`instances]:count S`instances;
    r[`exposed]:{x`capability} each (S`capabilities) where {1b~x`external} each S`capabilities];
  r};

// ---- add-on repositories ----------------------------------------------------------------------------------------
// every directory at or below root that holds a component.q, shallowest first; hidden directories and node_modules
// are not entered (the root itself may be inside one), nor anything deeper than eight levels
.st.find:{[root]
  r:(); todo:enlist (root;0); n:0;
  while[(count todo)&n<20000;
    d:first todo; todo:1_todo; n+:1;
    k:key hsym `$d 0;
    if[11h=type k;
      if[`component.q in k; r,:enlist d 0];
      if[d[1]<8;
        s:string k; s:s where not (s like ".*")|(s like "node_modules")|s like "_*";
        s:(d[0],"/"),/:s; s:s where .st.isdir each s;
        todo,:{(x;y)}[;1+d 1] each s]]];
  r};
.st.okname:{(0<count x)&all x in .Q.an,"-"};                               // a name a URL and a command line can carry
.st.addons:();                                                             // (repository; add-on; directory), for the server
.st.repo:{[r]
  nm:r`name; p:r`path;
  if[not .st.isdir p; :`name`path`missing`addons`stackFiles!(nm;p;1b;();())];
  ds:.st.find p;
  fs:{[p;d] .st.fact[d;$[d~p;".";(1+count p)_d]]}[p] each ds;
  nms:{x`name} each fs;
  i:where {.st.okname[x]&not x~"core"} each nms; ds:ds i; fs:fs i; nms:nms i;
  g:group nms; i:first each value g;                                       // one per name: the shallowest directory
  fs:{[f;n] f[`copies]:n; f}'[fs i;count each value g];
  .st.addons,:{[nm;n;d] (nm;n;d)}[nm]'[nms i;ds i];
  `name`path`missing`addons`stackFiles!(nm;p;0b;fs;.st.sfiles[p;nm])};

// ---- stack files: <name>.stack.env at the top of a directory, read as text --------------------------------------
.st.files:();                                                              // (repository or ""; name; path), for the server
.st.sfval:{[L;k]
  L:{x:.st.lstrip x; $[(x like "export *")|x like "export\t*";.st.lstrip 6_x;x]} each L;   // as the shell reads it: any indent, `export` at any spacing
  l:L where L like k,"=*"; if[0=count l; :""];
  s:(1+first where "="=last l)_last l;
  s:$[count i:(ss[s;" #"]),ss[s;"\t#"];(min i)#s;s];
  trim s except "\"'"};
.st.sfiles:{[d;repo]
  if[not .st.isdir d; :()];
  k:string key hsym `$d; k:k where k like "?*.stack.env"; n:-10_/:k;
  n:n where {(all x in .Q.an,"-_.")&not "."=first x} each n;
  {[d;repo;n] f:d,"/",n,".stack.env"; L:.st.lines f;
    .st.files,:enlist ($[repo~(::);"";repo];n;f);
    `name`repo`components`addons`scale!(n;repo;.st.list .st.sfval[L;"STACK_COMPONENTS"];.st.list .st.sfval[L;"STACK_ADDONS"];"J"$.st.sfval[L;"STACK_SCALE"])}[d;repo] each n};

// ---- the document -----------------------------------------------------------------------------------------------
.st.arr:{[x] "[",$[count x;"\n",(",\n" sv .j.j each x),"\n";""],"]"};
.st.main:{[]
  roots:.st.root[.st.get[`snapshots;""]] each {x where 0<count each x} read0 hsym `$.st.get[`roots;""];
  comps:.st.comps[];
  repos:(); files:();
  cfg:.st.get[`config;""];
  if[(not .st.static)&count cfg;
    vj:.st.lines cfg,"/viz.json";
    if[count vj; J:.j.k raze vj; rs:$[99h=type J;J`repositories;()];
      repos:.st.repo each rs where {$[99h=type x;(10h=type x`name)&10h=type x`path;0b]} each rs];
    files:.st.sfiles[cfg;(::)]];
  out:"{\"core\":",(.j.j .st.core),",\"readOnly\":",$[.st.static;"true";"false"],
    ",\n\"roots\":",.st.arr[roots],",\n\"components\":",.st.arr[comps],
    ",\n\"repos\":",.st.arr[repos],",\n\"stackFiles\":",.st.arr[files],"}";
  (hsym `$.st.get[`out;""]) 0: enlist out;
  if[count pd:.st.get[`private;""];
    {[f;x] (hsym `$f) 0: $[count x;"\t" sv/: x;enlist ""]}'[pd,/:("/addons.tsv";"/files.tsv");(.st.addons;.st.files)]];
  };
@[.st.main;(::);{-2 "start: ",x; exit 1}];
exit 0;
