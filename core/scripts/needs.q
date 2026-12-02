// core/scripts/needs.q — a component's needs and the settings its files read, from the @needs and @env in its
// scripts', extension files', catalog files' and common files' qdoc.
//
// Plain q with no parser of its own: the functions that read comments take one, `header`, a function from a
// file's path to its header's tag table (`lines`tagType, one row per tag, in order; () for none), as
// core/scripts/qdoc.q's .qd.header returns with either parser. Loaded by:
//   - core/scripts/generate.q, at catalog time, with the parser core/scripts/qdoc.q chooses: .needs.build, then
//     .needs.render, writes each component's generated needs.q;
//   - core/scripts/doclint.q, the same way, to lint the @needs and @env;
//   - core/scripts/resolve.q, which never parses: it loads a component's needs.q and checks it is current
//     (.needs.stale), reading each file's header only to hash it.
// The grammar (ADDONS.md, Script qdoc): `@needs <capability> [pair] [nowait] [pull|push|both|register]` directly
// below the @param of the flag it fills; `[-flag]` on the @param makes the need optional, a `{type[]}` takes
// every provider. The flow word says which way data moves along the need: pull (the default when there is
// none), from the provider to the needer; push, from the needer to the provider; both; register, a control
// edge that carries no data.
// `@env <SETTING> <meaning>` names a setting the file reads from the environment (or that something it loads
// reads, such as q itself or a Python library); an instance's environment is the settings its files name.

.needs.isComment:{[l] l:trim l; (0<count l)&"/"=first l};
// the header: the comment lines a file starts with (qdoc drops a block that no definition follows, so it is
// read by position, as the lint reads it)
.needs.header:{[L] L til sum mins .needs.isComment each L};
.needs.lines:{[f] $[()~key hsym `$f;();read0 hsym `$f]};
.needs.hash:{[h] raze string md5 $[count h;"\n" sv h;""]};               // a header's hash: needs.q comes only from it
.needs.mentions:{[h] any h like "*@needs*"};                              // a header with any @needs at all
.needs.declares:{[h] any (h like "*@needs*")|h like "*@env *"};           // a header needs.q must record: @needs or @env

// ---- one header ------------------------------------------------------------------------------------------------
.needs.words:{x where 0<count each x:" " vs trim x};
.needs.val:{" " sv trim each $[10h=type x;enlist x;x]};                    // a tag's lines, joined
.needs.MOD:("pair";"nowait");
.needs.FLOW:("pull";"push";"both";"register");                           // a need's flow; pull when none is written
// row i of a header's tags, an @needs -> (a need, or ::; an error, or "")
.needs.one:{[ty;v;i]
  w:.needs.words v i; at:"@needs ",trim v i;
  if[(i=0)|not ty[i-1]=`$"@param"; :(::;at,": no @param directly above it, so it fills no flag; put it right below the flag's @param")];
  p:.needs.words v i-1; fl:first p;
  if[not "-"=first fl except "[";:(::;at,": the @param above it (",fl,") is not a flag")];
  if[0=count w;:(::;"@needs under @param ",fl,": it names no capability; write @needs <capability> [pair] [nowait] [pull|push|both|register]")];
  if[count b:(1_w) except .needs.MOD,.needs.FLOW;:(::;at,": unknown word ",(first b),"; after the capability come only pair, nowait and one of pull, push, both, register")];
  if[1<count f:(1_w) inter .needs.FLOW;:(::;at,": two flows (",(" and " sv f),"); a need has one of pull, push, both, register (none is pull)")];
  many:$[1<count p;"[]}"~-3#p 1;0b];
  (`arg`provides`many`optional`pair`wait`flow!(fl except "[]";`$first w;many;"["=first fl;any (1_w)~\:"pair";not any (1_w)~\:"nowait";$[count f;`$first f;`pull]);"")};
// a header's tag table -> (needs: arg provides many optional pair wait flow; errors)
.needs.fromTags:{[t]
  if[not 98h=type t;:(.needs.empty;())];
  ty:t`tagType; v:.needs.val each t`lines;
  r:.needs.one[ty;v] each where ty=`$"@needs";
  ((.needs.empty),$[count k:where not (::)~/:r[;0];r[k;0];()];r[where 0<count each r[;1];1])};
.needs.empty:([] arg:(); provides:`symbol$(); many:`boolean$(); optional:`boolean$(); pair:`boolean$(); wait:`boolean$(); flow:`symbol$());
// a header's tag table -> (the settings its @env lines name, in order; errors)
.needs.envOf:{[t]
  if[not 98h=type t;:(`symbol$();())];
  v:.needs.val each (t`lines) where (t`tagType)=`$"@env";
  w:.needs.words each v; ok:{(0<count x)&all (first x) in .Q.A,.Q.n,"_"} each w;
  ((`$first each w where ok);{"@env ",x,": it names no setting; write @env <SETTING> <meaning>, the name in capitals"} each v where not ok)};
// one file -> `needs`env`errors`hash`mentions`declares; the parser runs only on a file whose header mentions
// @needs or @env
.needs.ofFile:{[header;f]
  h:.needs.header .needs.lines f; m:.needs.mentions h; d:.needs.declares h;
  t:$[d;header f;()];
  r:$[not d;(.needs.empty;());98h=type t;.needs.fromTags t;
    (.needs.empty;enlist "its leading comment declares @needs or @env, but the parser reads no header there: a block directly above a definition documents that definition, so put a blank line after the header")];
  e:.needs.envOf t;
  `needs`env`errors`hash`mentions`declares!(r 0;distinct e 0;(r 1),e 1;.needs.hash h;m;d)};

// ---- one component ---------------------------------------------------------------------------------------------
// Paths. A cell is relative to the repo, "$RA_HOME/...", absolute, or "$SETTING" (no file to read). A generated
// file records each path relative to the component's directory ("./probe.q"), or to the repo, so an add-on can move.
.needs.expand:{[home;p] $[p like "$RA_HOME*";home,8_p;p]};
.needs.abs:{[home;p] $[p like "$RA_HOME*";home,8_p;"$"=first p;"";"/"=first p;p;home,"/",p]};
.needs.rec:{[home;dir;a] d:(.needs.expand[home;dir]),"/"; h:home,"/";
  $[d~(count d)#a;"./",(count d)_a;h~(count h)#a;(count h)_a;a]};
.needs.unrec:{[home;dir;r] $["./"~2#r;(.needs.expand[home;dir]),1_r;"/"=first r;r;home,"/",r]};
// a file in the component's own directory. Its @env is the component's to record: a file's settings are the same
// whichever role loads it, so they are recorded once, by the component that owns it (a borrowed script's @needs are
// still the borrower's, since a need belongs to the role)
.needs.own:{[home;dir;a] d:(.needs.expand[home;dir]),"/"; d~(count d)#a};
// a component's files, in order: each role row's script, then each extension row's load files, one row per role
// it extends. ok is 0b for an extension row whose needs could not apply (a `when, or a "$SETTING" role): the
// needs table has no condition, so such a file may not declare @needs.
.needs.srcs:{[home;R;X]
  r:{[home;x] `role`file`ok`why!(x`name;.needs.abs[home;x`script];1b;"")}[home] each R;
  x:raze {[home;x] fs:.needs.abs[home] each $[10h=type x`load;enlist x`load;x`load];
    rs:$[10h=type x`role;enlist `;(),x`role];
    why:$[10h=type x`role;"its extension row's role is the setting ",x`role;not null x`when;"its extension row applies only when ",string x`when;""];
    raze {[fs;why;r] {[why;r;f] `role`file`ok`why!(r;f;0=count why;why)}[why;r] each fs}[fs;why] each rs}[home] each X;
  s:r,x; if[0=count s;:([] role:`symbol$(); file:(); ok:`boolean$(); why:())]; s where 0<count each s`file};
// a component's files that every process loads (its .comp.catalog and, for core, .comp.common): they name settings
// with @env, but belong to no role, so they may not declare @needs
.needs.every:{[home;cat;com]
  f:{[home;w;p] `role`file`ok`why!(`;.needs.abs[home;p];0b;w)}[home];
  s:(f["it is a catalog file, loaded by every process"] each cat),f["it is a common file, loaded by every process"] each com;
  $[count s;s;([] role:`symbol$(); file:(); ok:`boolean$(); why:())]};
// what a component's files declare -> `needs (role arg provides many optional pair wait flow file), `env (file
// settings: each file that names settings with @env), `from (file hash: each file needs.q records, with its
// header's hash) and `errors (each a file's path and a problem)
.needs.build:{[header;home;dir;S]
  fs:distinct S`file; P:fs!.needs.ofFile[header] each fs;
  rc:.needs.rec[home;dir];
  e:raze {[f;p] {[f;m] (f;m)}[f] each p`errors}'[fs;value P];
  n:raze {[P;rc;s] p:P s`file; $[s[`ok]&count p`needs;update role:s`role, file:(count p`needs)#enlist rc s`file from p`needs;()]}[P;rc] each S;
  bad:distinct exec file from S where not ok, file in fs where {x`mentions} each value P;
  // (a file that is also some role's own script or extension file is that role's, so its @needs stand)
  bad:bad where not bad in exec file from S where ok;
  e,:{[S;f] (f;"it declares @needs, but ",(first exec why from S where file~\:f, not ok),"; give the role its own script, or an extension row with neither")}[S] each bad;
  n:$[count n;`role`arg`provides`many`optional`pair`wait`flow`file#n;([] role:`symbol$(); arg:(); provides:`symbol$(); many:`boolean$(); optional:`boolean$(); pair:`boolean$(); wait:`boolean$(); flow:`symbol$(); file:())];
  own:.needs.own[home;dir] each fs;
  ef:fs where own&0<count each (value P)@\:`env;
  ev:([] file:rc each ef; settings:{[P;f] P[f]`env}[P] each ef);
  src:rc each fs where (0<count each (value P)@\:`needs)|own&{x`declares} each value P;
  `needs`env`from`errors!(n;ev;([] file:src; hash:{[P;home;dir;r] P[.needs.unrec[home;dir;r]]`hash}[P;home;dir] each src);e)};

// ---- the generated file ----------------------------------------------------------------------------------------
.needs.sym:{s:string x; $[all s in .Q.an;"`",s;"`$\"",s,"\""]};
.needs.str:{"\"",ssr[x;"\"";"\\\""],"\""};
.needs.bool:{$[x;"1b";"0b"]};
.needs.tab:{[nm;cs;rows] if[0=count rows;:enlist nm,":();"];
  h:nm,":flip ",(raze "`",'string cs),"!flip ",$[1=count rows;"enlist";"("];
  b:("  ",/:-1_rows),\:";";
  (enlist h),b,enlist "  ",(last rows),$[1=count rows;";";");"]};
.needs.syms:{$[1=count x;"enlist ",.needs.sym first x;raze .needs.sym each x]};
// a component's needs.q, as lines
.needs.render:{[c;dir;N;E;F]
  hd:("// ",(string c),"'s needs.q: generated by core/scripts/catalog.sh from the @needs and @env in the qdoc headers below.";
      "// Do not edit: edit an @needs or @env, then run core/scripts/catalog.sh",$[dir like "$RA_HOME*";"";" <its directory>"],". The resolver refuses a stale one.");
  fr:{"(",(.needs.str x`file),";",(.needs.str x`hash),")"} each F;
  nr:{"(",(";" sv (.needs.sym x`role;.needs.str x`arg;.needs.sym x`provides;.needs.bool x`many;.needs.bool x`optional;.needs.bool x`pair;.needs.bool x`wait;.needs.sym x`flow)),")"} each N;
  er:{"(",(.needs.str x`file),";",(.needs.syms x`settings),")"} each E;
  hd,.needs.tab[".comp.needsFrom";`file`hash;fr],.needs.tab[".comp.needs";`role`arg`provides`many`optional`pair`wait`flow;nr],
    $[count er;.needs.tab[".comp.env";`file`settings;er];()]};

// ---- the resolver's check ----------------------------------------------------------------------------------------
// the first way a component's needs.q (F: its .comp.needsFrom, () when it has none) is out of date, or ""
.needs.stale:{[home;dir;S;F]
  if[not 98h=type F;F:([] file:(); hash:())];
  fs:distinct S`file; rc:.needs.rec[home;dir];
  ab:.needs.unrec[home;dir] each F`file;
  if[count b:where not ab in fs;:(F[`file] first b),": needs.q records it, but it is no longer one of the component's files"];
  if[count b:where not (F`hash)~'{.needs.hash .needs.header .needs.lines x} each ab;:(F[`file] first b),": its qdoc header has changed since needs.q was generated"];
  u:fs where not fs in ab;
  if[count b:where {[home;dir;f] h:.needs.header .needs.lines f; $[.needs.own[home;dir;f];.needs.declares h;.needs.mentions h]}[home;dir] each u;
    :(rc u first b),": it declares @needs or @env that ",$[count F;"needs.q does not record";"no needs.q records (there is none)"]];
  ""};

// ---- capabilities ------------------------------------------------------------------------------------------------
// the meaning an @capability <k> in a header gives k, as qdoc reads a tag: its text runs to the next tag
.needs.capability:{[k;h]
  t:{trim 2_trim x} each h; s:where t like "@*";
  b:s where {[k;l] (2#.needs.words l)~("@capability";string k)}[k] each t s;
  {[t;s;i] e:first s where s>i; e:$[null e;count t;e]; " " sv (2_.needs.words t i),trim each (i+1)_e#t}[t;s] each b};
