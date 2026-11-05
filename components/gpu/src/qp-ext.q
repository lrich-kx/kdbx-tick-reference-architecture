// @kind extension
// @name components/gpu/src/qp-ext.q
// @fileoverview Adds the searchVecGpu target to the query worker: it runs .hdb.search on its own HDB,
// which picks the CAGRA backend by index name (.hdb.searchBackends).
// @see .qp.handlers

.qp.handlers[`searchVecGpu]:{[reqID;params] .qp.execSingle[reqID; (`.hdb.search; params); `hdb]};
