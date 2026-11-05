// @kind extension
// @name components/gpu/src/qr-ext.q
// @fileoverview Adds the searchVecGpu target to the router: it goes only to workers whose HDB reports
// both vectorCapable and cuvsCapable, the HNSW indexes and the resident CAGRA graph. The designation,
// not the index name, decides who serves it, so the GPU holds one copy of the graph per serving HDB.
// @see .qr.targetRequires

.qr.targetRequires[`searchVecGpu]:`vectorCapable`cuvsCapable;
