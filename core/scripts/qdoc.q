// core/scripts/qdoc.q — kx.ax's qdoc parser, set up as aimeta sets it up, for the catalog-time scripts.
//
// Loaded by core/scripts/doclint.q and core/scripts/generate.q, never by the resolver. The RA's own tags are
// registered in the tagmap, since an unregistered tag comes back with an empty tagType. .qd.blocks is the one
// parser the catalog step uses: core/scripts/needs.q takes it as an argument, so another parser (ticket 47's,
// plain q) replaces it by being passed instead.

qdoc:use `kx.ax.qdoc;
QD:qdoc`qd;
.qd.tags:`$("@capability";"@needs");
.qd.S:QD[`i;`addTagmap] `write`docprivate`docempty`doctodo`recursive`checkParams`resolve`preprocessors`tagmap!
  (0b;1b;1b;1b;1b;1b;`table;`DATATYPE`FILE`FUNCTION`INJECT`README;.qd.tags!.qd.tags);
.qd.blocks:{[c] first QD[`lib;`genTagBlocks][.qd.S; c]};                    // contents -> one tag table each
.qd.block:{[s] first .qd.blocks enlist s};                                 // one comment block -> its tag table
