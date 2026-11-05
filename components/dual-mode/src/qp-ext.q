// @kind extension
// @name components/dual-mode/src/qp-ext.q
// @fileoverview Adds the search targets to the query worker: it runs searchVec and searchTokens on its
// own HDB, which holds the indexes (.hdb.search, .hdb.searchTokens).
// @see .qp.handlers

.qp.handlers[`searchVec]:   {[reqID;params] .qp.execSingle[reqID; (`.hdb.search; params); `hdb]};
.qp.handlers[`searchTokens]:{[reqID;params] .qp.execSingle[reqID; (`.hdb.searchTokens; params); `hdb]};
