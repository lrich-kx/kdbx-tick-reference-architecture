// core/scripts/catalog.q — the contract the catalog step reads: every component's tables, as written.
//
// Loaded by resolve.q -contract <dir> once it has loaded every component.q (run by core/scripts/catalog.sh). It
// saves the unioned tables (.res.R, .res.N, .res.X, before replacements) and the manifests (.res.man, with each
// .comp.defaults as written) to <dir>/contract, never this run's environment, so the output is the same on every
// machine. core/scripts/generate.q (the needs.q files and the cards) and core/scripts/doclint.q read it.

// (each component's manifest too, a function default as its source, for the cards)
.cat.contract:{[d] m:{@[x;`defaults;{{$[.res.isfn x;string x;x]} each x}]} each .res.man;
  (hsym `$d,"/contract") set `home`roles`needs`extend`dirs`man!(.res.home;.res.R;.res.N;.res.X;(key .res.man)!.res.man[;`dir] each key .res.man;m);
  -1 "contract: ",d,"/contract"};
