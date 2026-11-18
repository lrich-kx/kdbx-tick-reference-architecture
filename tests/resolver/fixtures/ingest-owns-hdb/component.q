// tests/resolver/fixtures/ingest-owns-hdb — test-only: steps around a known gap (RESOLVER.md), doc-ingest's INGEST
// and the RDB both writing HDB_DIR, so a doc-ingest stack resolves and renders. It replaces core's RDB with the
// same row, less its `writes` (its needs, rdb.q's, come with the script). Not a deployment: nothing stops the two writers colliding.
.comp.name:`$"ingest-owns-hdb"; .comp.core:"2.0.0";
.comp.roles:flip `name`script`port`args`provides`replace!flip enlist
  (`RDB; "core/src/rdb.q"; `RDB_PORT;
    ("-T";"$QUERY_TIMEOUT";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR";"-role";"leader";.res.when[`NO_PERSIST;("-noPersist";"1")]);
    enlist `rdb; 1b);
