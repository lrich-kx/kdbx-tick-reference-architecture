// core/scripts/needs.q — a component's needs, read from the @needs in its scripts' and extension files' qdoc.
//
// Plain q with no parser of its own: the functions that read comments take one, `header`, a function from a
// file's path to its header's tag table (`lines`tagType, one row per tag, in order; () for none), as
// core/scripts/qdoc.q's .qd.header returns with either parser. Loaded by:
//   - core/scripts/generate.q, at catalog time, with the parser core/scripts/qdoc.q chooses: .needs.build, then
//     .needs.render, writes each component's generated needs.q;
//   - core/scripts/doclint.q, the same way, to lint the @needs;
//   - core/scripts/resolve.q, which never parses: it loads a component's needs.q and checks it is current
//     (.needs.stale), reading each file's header only to hash it.
// The grammar (ADDONS.md, Script qdoc): `@needs <capability> [pair] [nowait]` directly below the @param of
// the flag it fills; `[-flag]` on the @param makes the need optional, a `{type[]}` takes every provider.

.needs.isComment:{[l] l:trim l; (0<count l)&"/"=first l};
// the header: the comment lines a file starts with (qdoc drops a block that no definition follows, so it is
// read by position, as the lint reads it)
.needs.header:{[L] L til sum mins .needs.isComment each L};
.needs.lines:{[f] $[()~key hsym `$f;();read0 hsym `$f]};
.needs.hash:{[h] raze string md5 $[count h;"\n" sv h;""]};               // a header's hash: needs come only from it
.needs.mentions:{[h] any h like "*@needs*"};                              // a header with any @needs at all

// ---- one header ------------------------------------------------------------------------------------------------
.needs.words:{x where 0<count each x:" " vs trim x};
.needs.val:{" " sv trim each $[10h=type x;enlist x;x]};                    // a tag's lines, joined
.needs.MOD:("pair";"nowait");
// row i of a header's tags, an @needs -> (a need, or ::; an error, or "")
.needs.one:{[ty;v;i]
  w:.needs.words v i; at:"@needs ",trim v i;
  if[(i=0)|not ty[i-1]=`$"@param"; :(::;at,": no @param directly above it, so it fills no flag; put it right below the flag's @param")];
  p:.needs.words v i-1; fl:first p;
  if[not "-"=first fl except "[";:(::;at,": the @param above it (",fl,") is not a flag")];
  if[0=count w;:(::;"@needs under @param ",fl,": it names no capability; write @needs <capability> [pair] [nowait]")];
  if[count b:(1_w) except .needs.MOD;:(::;at,": unknown word ",(first b),"; after the capability come only pair and nowait")];
  many:$[1<count p;"[]}"~-3#p 1;0b];
  (`arg`provides`many`optional`pair`wait!(fl except "[]";`$first w;many;"["=first fl;any (1_w)~\:"pair";not any (1_w)~\:"nowait");"")};
// a header's tag table -> (needs: arg provides many optional pair wait; errors)
.needs.fromTags:{[t]
  if[not 98h=type t;:(.needs.empty;())];
  ty:t`tagType; v:.needs.val each t`lines;
  r:.needs.one[ty;v] each where ty=`$"@needs";
  ((.needs.empty),$[count k:where not (::)~/:r[;0];r[k;0];()];r[where 0<count each r[;1];1])};
.needs.empty:([] arg:(); provides:`symbol$(); many:`boolean$(); optional:`boolean$(); pair:`boolean$(); wait:`boolean$());
// one file -> `needs`errors`hash`mentions; the parser runs only on a file whose header mentions @needs
.needs.ofFile:{[header;f]
  h:.needs.header .needs.lines f; m:.needs.mentions h;
  t:$[m;header f;()];
  r:$[not m;(.needs.empty;());98h=type t;.needs.fromTags t;
    (.needs.empty;enlist "its leading comment declares @needs, but the parser reads no header there: a block directly above a definition documents that definition, so put a blank line after the header")];
  `needs`errors`hash`mentions!(r 0;r 1;.needs.hash h;m)};

// ---- one component ---------------------------------------------------------------------------------------------
// Paths. A cell is relative to the repo, "$RA_HOME/...", absolute, or "$SETTING" (no file to read). A generated
// file records each path relative to the component's directory ("./probe.q"), or to the repo, so an add-on can move.
.needs.expand:{[home;p] $[p like "$RA_HOME*";home,8_p;p]};
.needs.abs:{[home;p] $[p like "$RA_HOME*";home,8_p;"$"=first p;"";"/"=first p;p;home,"/",p]};
.needs.rec:{[home;dir;a] d:(.needs.expand[home;dir]),"/"; h:home,"/";
  $[d~(count d)#a;"./",(count d)_a;h~(count h)#a;(count h)_a;a]};
.needs.unrec:{[home;dir;r] $["./"~2#r;(.needs.expand[home;dir]),1_r;"/"=first r;r;home,"/",r]};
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
// the needs a component's files declare -> `needs (role arg provides many optional pair wait file), `from
// (file hash: each file a need came from, with its header's hash) and `errors (each a file's path and a problem)
.needs.build:{[header;home;dir;S]
  fs:distinct S`file; P:fs!.needs.ofFile[header] each fs;
  rc:.needs.rec[home;dir];
  e:raze {[f;p] {[f;m] (f;m)}[f] each p`errors}'[fs;value P];
  n:raze {[P;rc;s] p:P s`file; $[s[`ok]&count p`needs;update role:s`role, file:(count p`needs)#enlist rc s`file from p`needs;()]}[P;rc] each S;
  bad:distinct exec file from S where not ok, file in fs where {x`mentions} each value P;
  e,:{[S;f] (f;"it declares @needs, but ",(first exec why from S where file~\:f, not ok),"; give the role its own script, or an extension row with neither")}[S] each bad;
  n:$[count n;`role`arg`provides`many`optional`pair`wait`file#n;([] role:`symbol$(); arg:(); provides:`symbol$(); many:`boolean$(); optional:`boolean$(); pair:`boolean$(); wait:`boolean$(); file:())];
  src:distinct n`file;
  `needs`from`errors!(n;([] file:src; hash:{[P;home;dir;r] P[.needs.unrec[home;dir;r]]`hash}[P;home;dir] each src);e)};

// ---- the generated file ----------------------------------------------------------------------------------------
.needs.sym:{s:string x; $[all s in .Q.an;"`",s;"`$\"",s,"\""]};
.needs.str:{"\"",ssr[x;"\"";"\\\""],"\""};
.needs.bool:{$[x;"1b";"0b"]};
.needs.tab:{[nm;cs;rows] if[0=count rows;:enlist nm,":();"];
  h:nm,":flip ",(raze "`",'string cs),"!flip ",$[1=count rows;"enlist";"("];
  b:("  ",/:-1_rows),\:";";
  (enlist h),b,enlist "  ",(last rows),$[1=count rows;";";");"]};
// a component's needs.q, as lines
.needs.render:{[c;dir;N;F]
  hd:("// ",(string c),"'s needs.q: generated by core/scripts/catalog.sh from the @needs in the qdoc headers below.";
      "// Do not edit: edit an @needs, then run core/scripts/catalog.sh",$[dir like "$RA_HOME*";"";" <its directory>"],". The resolver refuses a stale one.");
  fr:{"(",(.needs.str x`file),";",(.needs.str x`hash),")"} each F;
  nr:{"(",(";" sv (.needs.sym x`role;.needs.str x`arg;.needs.sym x`provides;.needs.bool x`many;.needs.bool x`optional;.needs.bool x`pair;.needs.bool x`wait)),")"} each N;
  hd,.needs.tab[".comp.needsFrom";`file`hash;fr],.needs.tab[".comp.needs";`role`arg`provides`many`optional`pair`wait;nr]};

// ---- the resolver's check ----------------------------------------------------------------------------------------
// the first way a component's needs.q (F: its .comp.needsFrom, () when it has none) is out of date, or ""
.needs.stale:{[home;dir;S;F]
  if[not 98h=type F;F:([] file:(); hash:())];
  fs:distinct S`file; rc:.needs.rec[home;dir];
  ab:.needs.unrec[home;dir] each F`file;
  if[count b:where not ab in fs;:(F[`file] first b),": needs.q records it, but it is no longer one of the component's files"];
  if[count b:where not (F`hash)~'{.needs.hash .needs.header .needs.lines x} each ab;:(F[`file] first b),": its qdoc header has changed since needs.q was generated"];
  u:fs where not fs in ab;
  if[count b:where {.needs.mentions .needs.header .needs.lines x} each u;:(rc u first b),": it declares @needs that ",$[count F;"needs.q does not record";"no needs.q records (there is none)"]];
  ""};

// ---- capabilities ------------------------------------------------------------------------------------------------
// the meaning an @capability <k> in a header gives k, as qdoc reads a tag: its text runs to the next tag
.needs.capability:{[k;h]
  t:{trim 2_trim x} each h; s:where t like "@*";
  b:s where {[k;l] (2#.needs.words l)~("@capability";string k)}[k] each t s;
  {[t;s;i] e:first s where s>i; e:$[null e;count t;e]; " " sv (2_.needs.words t i),trim each (i+1)_e#t}[t;s] each b};
