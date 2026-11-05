// core/scripts/cards.q — the cards, written for agents: CARD.md beside each component's component.q, one card per
// root stack (stacks/<stack>.md) with its capability map, and CATALOG.md, their index.
//
// Loaded by core/scripts/generate.q after qdoc.q and needs.q, which sets .card.C (the contract), .card.home (the
// repo), .card.N (every component's needs, from the source), .card.S (the resolved stacks, by name, each the
// parsed stack.json or an `error string) and .card.roots (the root stacks, in order). A card says only what
// the sources say: the README's ## In a stack section, each role's script qdoc (@fileoverview, @param, @needs),
// its contract row, the command line it resolves to, each capability's @capability, and the settings with the
// comments component.q gives them.

.card.esc:{ssr[x;"|";"\\|"]};
.card.c:{"`",x,"`"};                                                      // a code span
.card.cs:{", " sv .card.c each x};                                        // strings -> code spans
.card.ss:{.card.cs string (),x};                                          // symbols -> code spans
.card.row:{"| ",(" | " sv .card.esc each x)," |"};
.card.table:{[h;rows] (.card.row h;.card.row (count h)#enlist "---"),.card.row each rows};
.card.rel:{[p] h:.card.home,"/"; $[h~(count h)#p;(count h)_p;p]};
.card.inRepo:{[c] (.card.C[`dirs] c) like "$RA_HOME*"};
// a path as a card shows it: from the repo root, or for an add-on's own file from its directory
.card.path:{[c;a] $[.card.inRepo c;.card.rel a;.needs.rec[.card.home;.card.C[`dirs] c;a]]};
.card.dir:{[c] .needs.expand[.card.home;.card.C[`dirs] c]};

// ---- the sources -------------------------------------------------------------------------------------------------
// a file's header -> `over (its @fileoverview) `params (flag; type; meaning; what it needs)
.card.F:(`symbol$())!();
.card.file:{[f] if[(`$f) in key .card.F;:.card.F`$f];
  h:.needs.header .needs.lines f;
  r:$[0=count h;`over`params!("";());
    [t:.qd.block "\n" sv h; ty:t`tagType; v:.needs.val each t`lines; nd:first .needs.fromTags t;
     `over`params!(" " sv trim each v where ty=`$"@fileoverview";.card.param[nd] each v where ty=`$"@param")]];
  .card.F[`$f]:r; r};
.card.param:{[nd;l] w:.needs.words l; ty:$[(1<count w)&"{"~first w 1;w 1;""];
  n:select from nd where arg~\:(first w) except "[]";
  (first w;-1_1_ty;" " sv (1+0<count ty)_w;$[count n;.card.need first n;""])};
.card.need:{[n] m:("optional";"every provider";"its own, by index (pair)";"no wait") where (n`optional;n`many;n`pair;not n`wait);
  (.card.c string n`provides),$[count m;" (",(", " sv m),")";""]};
.card.params:{[ps] $[count ps;.card.table[("Flag";"Type";"Meaning";"Needs")] {(.card.c x 0;x 1;x 2;x 3)} each ps;()]};
// a capability's meaning: the @capability in a file of a role that provides it
.card.meaning:{[k] R:.card.C`roles; X:.card.C`extend; nm:exec name from R where k in/: provides;
  fs:(.needs.abs[.card.home] each exec script from R where k in/: provides),
    raze {.needs.abs[.card.home] each x} each (X`load) where {[nm;r] $[10h=type r;0b;any ((),r) in nm]}[nm] each X`role;
  m:raze {[k;f] .needs.capability[k] .needs.header .needs.lines f}[k] each distinct fs where 0<count each fs; $[count m;first m;""]};
// the README's ## In a stack section, its lines
.card.inStack:{[c] L:.needs.lines (.card.dir c),"/README.md"; h:where L like "## *";
  i:first where L[h]~\:"## In a stack"; if[null i;:()];
  S:(1+h i)_$[i<count[h]-1;(h i+1)#L;L]; S where 0<count each trim each S};
.card.purpose:{[c] p:first (.card.inStack c) where (.card.inStack c) like "- [*][*]Purpose:[*][*]*"; $[count p;trim 14_p;""]};
// the settings, with the comments component.q gives them: a trailing comment, and the comment block above a run of
// .comp.defaults lines -> list of (group comment; (name; trailing comment) list)
.card.trail:{[l] p:l ss "//"; p:p where {[l;p] (p>0)&(" "=l p-1)&0=(sum "\""=p#l) mod 2}[l] each p; $[count p;trim 2_(first p)_l;""]};
.card.groups:{[c] L:.needs.lines (.card.dir c),"/component.q"; g:(); pend:(); run:0b; i:0;
  while[i<count L; l:L i; i+:1;
    $[(0<count l)&(first l) in " \t"; ::;                                 // a continuation line
      (l like "//*")&not l like "// ----*"; [pend,:enlist trim 2_l; run:0b];
      l like ".comp.defaults[[]`*"; [n:`$(count ".comp.defaults[`")_first "]" vs l;
        $[run&0=count pend; g[-1+count g;1],:enlist (n;.card.trail l); g,:enlist (" " sv pend;enlist (n;.card.trail l))];
        pend:(); run:1b];
      [pend:(); run:0b]]];
  g};
.card.default:{[v] $[0=count v;"(empty)";(v like "{*")&(type v)=10h;"(computed)";.card.c v]};

// ---- the resolved stacks -------------------------------------------------------------------------------------
.card.has:{[s;c] j:.card.S s; $[99h<>type j;0b;`instances in key j;(c=`core)|any (string c)~/:j`components;0b]};
.card.size:{[s] count (.card.S s)`instances};
// the stacks a component's command lines are taken from: the root stacks it is in, smallest first, then its own
.card.stacks:{[c] r:.card.roots where .card.has[;c] each .card.roots; r:r iasc .card.size each r;
  o:`$"own:",string c; r,$[o in key .card.S;enlist o;()]};
.card.sname:{[s] $[s like "own:*";"core, ",(5_string s)," and what it requires; no root stack has it";string s]};
// the first instance of role nm that component c declares, in the first stack that has one -> (stack; instance)
.card.inst:{[c;nm] {[c;nm;s] j:.card.S s; if[not 99h=type j;:()];
    k:where {[c;nm;x] ((`$x`role)=nm)&(string c)~first x`from}[c;nm] each j`instances;
    $[count k;(s;j[`instances] first k);()]}[c;nm] each .card.stacks c};

// ---- a component's card ----------------------------------------------------------------------------------------
.card.comp:{[c]
  m:.card.C[`man] c; R:select from .card.C[`roles] where comp=c; X:select from .card.C[`extend] where comp=c;
  l:("# ",string c;"";"Generated by `core/scripts/catalog.sh` from this component's `component.q`, its README's opening and its scripts' qdoc; do not edit. The terms are ADDONS.md's.";"");
  mf:{x where 0<count each x} (
    $[count m`requires;"Requires ",.card.ss m`requires;""];$[count m`modules;"KDB-X modules ",.card.ss m`modules;""];
    $[count m`catalog;"loads ",(.card.cs m`catalog)," in every process";""];$[count m`schemas;"adds the schemas in ",.card.cs m`schemas;""]);
  if[count mf;l,:(("; " sv mf),".";"")];
  rs:.card.roots where .card.has[;c] each .card.roots;
  l,:($[count rs;"In the root stacks ",(.card.cs string rs),".";"In no root stack."];"");
  if[count is:.card.inStack c; l,:("## In a stack";""),is,enlist ""];
  .card.seen:(`symbol$())!`symbol$();                                     // script -> the role of this card that showed it
  if[count R; l,:("## Roles";""),raze .card.role[c] each R];
  if[count X; l,:("## Extensions";"";"What it adds to roles it does not declare, in load order.";""),raze .card.ext[c] each X];
  ks:distinct raze R`provides;
  if[count ks; l,:("## Capabilities it provides";""),({"- ",(.card.c string x),": ",.card.meaning x} each ks),enlist ""];
  l,:.card.settings[c;m`defaults];
  .card.cmd[c] each -1_l};
.card.role:{[c;r]
  f:.needs.abs[.card.home;r`script]; p:$[count f;.card.file f;`over`params!("";())];
  sc:$[count f;.card.c .card.path[c;f];.card.c r`script];
  fs:{x where 0<count each x} (
    $[count r`provides;"Provides ",.card.ss r`provides;"Provides nothing"];
    $[r`replace;"replaces ",(string first exec comp from .card.C[`roles] where name=r`name, comp<>c),"'s ",.card.c string r`name;""];
    $[null r`scale;"";"runs ",(.card.c (-1_string r`name),"0"),", ",(.card.c (-1_string r`name),"1"),", ... as ",(.card.c string r`scale)," says"];
    $[`internal=r`expose;"";"exposed ",string r`expose];
    $[count r`writes;"writes ",.card.ss r`writes;""]);
  l:("### ",(.card.c string r`name),": ",sc;"";("; " sv fs),".";"");
  // a script is described once per card, and another component's script only by its flags
  ow:.card.owner f; k:`$f;
  $[k in key .card.seen;l,:(("Same script and flags as ",(.card.c string .card.seen k)," above.");"");
    [.card.seen[k]:r`name;
     if[count p`over; l,:$[(ow=c)|null ow;(p`over;"");(("The script is ",(string ow),"'s; its card describes it."),"";"")]];
     if[count p`params; l,:(.card.params p`params),enlist ""]]];
  i:first .card.inst[c;r`name] where 0<count each .card.inst[c;r`name];
  l,:$[count i;("In ",(.card.c string i 0),$[(string i 0) like "own:*";" (",(.card.sname i 0),")";""],", ",(.card.c (i 1)`name)," runs:";"";"```";" " sv (i 1)`cmd;"```";"");
    [e:.card.err c; $[count e;("It is in no root stack, and the stack of core, ",(string c)," and what it requires is refused: ",e;"");("It is in no resolved stack.";"")]]];
  l};
.card.tok:{$[99h=type x;"[",(" " sv x`tokens)," if ",(string x`cond),"]";10h=type x;x;-10h=type x;enlist x;string x]};   // an args item
// the component whose directory holds a file
.card.owner:{[f] D:.card.C`dirs; d:{(.needs.expand[.card.home;x]),"/"} each value D; k:where {[f;d] d~(count d)#f}[f] each d;
  $[count k;(key D) k last iasc count each d k;`]};
// a card's line, the same on every machine: the repo as $RA_HOME, an add-on's directory as <dir>
.card.cmd:{[c;l] l:$[.card.inRepo c;l;ssr[l;.card.dir c;"<dir>"]]; ssr[l;.card.home,"/";"$RA_HOME/"]};
.card.err:{[c] o:`$"own:",string c; $[(o in key .card.S)&10h=type .card.S o;.card.S o;""]};
.card.ext:{[c;x]
  tg:$[10h=type x`role;"the instances in ",.card.c x`role;.card.ss x`role];
  ad:{x where 0<count each x} (
    $[count x`args;"adds ",.card.c " " sv .card.tok each x`args;""];
    $[99h=type x`env;"sets ",.card.ss key x`env;""];
    $[null x`when;"";"only when ",(.card.c string x`when)," is set and not 0"];
    {$[count x;"sets the instance's ",", " sv x;""]} string `mounts`ready`expose`resources`placement`image where {not (x~`)|(x~"")|0=count x} each x`mounts`ready`expose`resources`placement`image);
  fs:.needs.abs[.card.home] each x`load;
  l:enlist "### ",tg,$[count fs;": ",.card.cs .card.path[c] each fs;""];
  l,:enlist "";
  if[10h=type x`role; st:first .card.stacks c;
    if[not null st; v:((.card.S st)`env) `$1_x`role; l,:(("In ",(.card.c string st),", ",(1_x`role)," is ",$[count v;.card.c v;"empty"],".");"")]];
  if[count ad; l,:(("; " sv ad),".";"")];
  l,:raze {[c;f] p:.card.file f; $[count p`params;$[count p`over;(p`over;"");()],(.card.params p`params),enlist "";count p`over;(p`over;"");()]}[c] each fs;
  l};
.card.settings:{[c;d] if[0=count d;:()];
  g:.card.groups c; seen:raze {x[;0]} each g[;1];
  l:("## Settings";"";"Each a default the environment overrides (`-show settings` prints where each value came from).";"");
  l,:raze {[d;x] $[count x 0;(x 0;"");()],({[d;y] "- ",(.card.c string y 0)," ",(.card.default d y 0),$[count y 1;": ",y 1;""]}[d] each x 1),enlist ""}[d] each g where {[d;x] any (x[1][;0]) in key d}[d] each g;
  rest:(key d) except seen;
  if[count rest; l,:({[d;n] "- ",(.card.c string n)," ",.card.default d n}[d] each rest),enlist ""];
  l};

// ---- a root stack's card ---------------------------------------------------------------------------------------
.card.stack:{[s;knobs]
  j:.card.S s; cs:j`components;
  sh:"q core/scripts/resolve.q -show capabilities",$[count cs;" -components ",("," sv cs);""];
  l:("# Stack ",.card.c string s;"";"Generated by `core/scripts/catalog.sh` from the resolved stack; do not edit. `",sh,"`",$[count knobs;", with ",(" " sv knobs),",";""]," prints its capability map.";"");
  l,:enlist "Components: ",(.card.cs (enlist "core"),cs),$[count knobs;". Settings: ",.card.cs knobs;""],".";
  l,:("";"## Instances";"";"In start order.";"");
  l,:.card.table[("Instance";"Role";"Port";"Exposure";"From")] {(.card.c x`name;.card.c x`role;$[null x`port;"";string `long$x`port];x`expose;", " sv x`from)} each j`instances;
  l,:("";"## Capability map";"";"Each capability the stack's instances provide or need: what it means, who provides it (external when an exposed instance does) and who needs it, by flag.";"");
  l,:.card.table[("Capability";"Provided by";"Needed by";"Meaning";"Note")]
    {(.card.c x`capability;(", " sv x`providers),$[x`external;" (external)";""];", " sv x`neededBy;x`meaning;x`note)} each j`capabilities;
  l};

// ---- the index ---------------------------------------------------------------------------------------------------
.card.index:{[cs;rs]
  l:("# Catalogue";"";"The index of the generated cards, written for agents: one per component (its README's opening, its roles with their flags, needs and command lines, its extensions, the capabilities it provides and its settings) and one per root stack (its instances and capability map). The terms are defined in [ADDONS.md](ADDONS.md), and `-show` prints any stack.";"";
     "Generated by `core/scripts/catalog.sh`; do not edit. `tests/resolver/catalog.sh` fails when any card is out of date.";"");
  l,:("## Components";""),.card.table[("Component";"Purpose";"Card")] {(.card.c string x;.card.purpose x;"[",(.card.rel .card.dir x),"/CARD.md](",(.card.rel .card.dir x),"/CARD.md)")} each cs;
  l,:("";"## Root stacks";""),.card.table[("Stack";"Components";"Instances";"Card")] {j:.card.S x; (.card.c string x;", " sv (enlist "core"),j`components;string count j`instances;"[stacks/",(string x),".md](stacks/",(string x),".md)")} each rs;
  R:.card.C`roles; N:.card.N;
  ks:asc distinct (raze R`provides),N`provides;
  l,:("";"## Capabilities";"";"Every capability a role provides or a need requires, with the roles on each side. Reuse one before inventing another.";"");
  l,:.card.table[("Capability";"Meaning";"Provided by";"Needed by")] {[R;N;k]
    (.card.c string k;.card.meaning k;", " sv {(string x`name)," (",(string x`comp),")"} each R where k in/: R`provides;
     ", " sv distinct {(string x`role)," (",(string x`comp),")"} each N where k=N`provides)}[R;N] each ks;
  l};
