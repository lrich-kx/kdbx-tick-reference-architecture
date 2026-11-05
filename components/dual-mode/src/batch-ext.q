// @kind extension
// @name components/dual-mode/src/batch-ext.q
// @fileoverview Adds cell parsers to the bulk loader for the vectors table's nested columns, which
// arrive from a CSV as strings: space-separated floats for the dense vector, "id:count id:count ..."
// for the sparse token bag.
// @see components/batch-ingest/src/batch.q

.batch.cellParsers[.catalog.roles`vectors]:`denseVector`tokens!(.batch.parse.floats; .batch.parse.tokens);
