// core/scripts/qdoc.q — the qdoc parser the catalog-time scripts read comments with, chosen here and only here.
//
//   q core/scripts/qdoc.q -which        prints the parser this machine would use (qdocparser or ax), or fails
//
// Loaded by core/scripts/doclint.q and core/scripts/generate.q (and so core/scripts/cards.q), never by the
// resolver. The choice: RA_QDOC=qdocparser or RA_QDOC=ax forces one; unset or empty, kx.qdocparser when it is on
// the module path (.Q.m.SP, which QPATH sets), else kx.ax's qdoc. core/scripts/catalog.sh makes the choice once,
// prints it and exports RA_QDOC, so every q process of one run uses the same parser. The scripts see only:
//   .qd.parser       `qdocparser or `ax
//   .qd.header[f]    file f's header, the comment block it starts with, as a tag table (`lines`tagType, one row
//                    per tag, in order); () when it has none
//   .qd.items[f]     every other documented item in f, a tag table each
// kx.qdocparser: the header is files[]'s header column, the items items[]'s tags, and there is no tagmap, so
// every tag keeps its name. A block directly above a definition documents that definition, so a header is
// followed by a blank line (or a statement that defines nothing).
// kx.ax (1.1.2), the fallback: the header is read by position (the comment lines a file starts with), since qdoc
// attaches a block to the next definition and drops it when the next statement defines nothing, and parsed with
// qdoc's own tag-block parser; @capability, @needs and @env are registered in the tagmap, since an unregistered tag
// comes back with an empty tagType; the items are qdoc's artifacts.

.qd.sp:{[] $[10h=type .Q.m.SP;enlist .Q.m.SP;.Q.m.SP]};                      // the module path, a list of directories
.qd.found:{[m] p:"/" sv "." vs string m;                                   // a module's files, as `use` looks for them
  sp:.qd.sp[];
  any {[d;p] any {not ()~key hsym `$x} each (d,"/",p),/:(".q";".q_";".k";".k_";"/init.q";"/init.q_";"/init.k";"/init.k_")}[;p] each sp};
.qd.choose:{[] e:getenv`RA_QDOC;
  if[0=count e; :$[.qd.found`kx.qdocparser;`qdocparser;.qd.found`kx.ax.qdoc;`ax;'"neither kx.qdocparser nor kx.ax is on the module path (",(";" sv .qd.sp[]),")"]];
  if[not (`$e) in `qdocparser`ax; '"RA_QDOC is ",e,"; set it to qdocparser or ax, or leave it unset"];
  if[(`qdocparser=`$e)&not .qd.found`kx.qdocparser; '"RA_QDOC is qdocparser, but kx.qdocparser is not on the module path (",(";" sv .qd.sp[]),"); add its directory to QPATH"];
  `$e};
.qd.parser:@[.qd.choose;::;{-2 "qdoc: ",x; exit 1}];
// -which answers before loading anything (kx.ax's qdoc runs its own command line in a script named qdoc.q)
if[(.z.f like "*qdoc.q")&(enlist "-which")~1#.z.x; -1 string .qd.parser; exit 0];

.qd.isComment:{[l] l:trim l; (0<count l)&"/"=first l};
.qd.lines:{[f] read0 hsym `$f};
.qd.none:{[t] $[98h=type t;$[count t;t;()];()]};                           // an empty tag table -> ()

$[.qd.parser=`qdocparser;
  [.qd.P:use`kx.qdocparser;
   .qd.header0:{[f] .qd.none first exec header from .qd.P[`files][()!();hsym `$f]};
   .qd.items:{[f] exec tags from .qd.P[`items][()!();hsym `$f]}];
  [QD:(use `kx.ax.qdoc)`qd;
   .qd.tags:`$("@capability";"@needs";"@env");
   .qd.S:QD[`i;`addTagmap] `write`docprivate`docempty`doctodo`recursive`checkParams`resolve`preprocessors`tagmap!
     (0b;1b;1b;1b;1b;1b;`table;`DATATYPE`FILE`FUNCTION`INJECT`README;.qd.tags!.qd.tags);
   .qd.blocks:{[c] first QD[`lib;`genTagBlocks][.qd.S; c]};               // contents -> one tag table each
   .qd.header0:{[f] L:.qd.lines f; h:L til sum mins .qd.isComment each L; $[count h;.qd.none first .qd.blocks enlist "\n" sv h;()]};
   .qd.items:{[f] t:([] name:enlist `$last "/" vs f; kind:enlist `file; content:enlist "\n" sv .qd.lines f);
     e:QD[`pre;`file;`toArtifacts] QD[`lib;`build;`artifacts] t; $[count e;.qd.blocks e`content;()]}]];

.qd.H:(`symbol$())!();                                                     // path -> its header, parsed once
.qd.header:{[f] k:`$f; $[k in key .qd.H;first .qd.H k;[r:$[()~key hsym k;();.qd.header0 f]; .qd.H[k]:enlist r; r]]};

