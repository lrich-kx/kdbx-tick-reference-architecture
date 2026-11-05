// @kind extension
// @name components/dual-mode/src/qr-ext.q
// @fileoverview Adds the search targets to the router: searchVec and searchTokens go only to workers
// whose HDB reports vectorCapable, a resident index.
// @see .qr.targetRequires

.qr.targetRequires[`searchVec]:   enlist `vectorCapable;
.qr.targetRequires[`searchTokens]:enlist `vectorCapable;
