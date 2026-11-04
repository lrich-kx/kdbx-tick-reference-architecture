// components/doc-ingest/roles.q — contract for the document ingest listener (tests/resolver/FORMAT.md).
//
// Transcribed from start_one INGEST. It refreshes every HDB that maps the shared root (core HDB plus
// any worker HDBs) and searches through the gateway. It splays content and vectors into HDB_DIR itself
// (.hdbw.savePart), so it declares that write: the single-writer check will flag it against the RDB.

.res.role `name`script`port`args`needs`writes!(
  `INGEST; "components/doc-ingest/src/ingest.q"; `INGEST_PORT;
  ("-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR");
  (`arg`provides`many!("-hdbPort";`$"hdb-store";1b);
   `arg`provides!("-gwPort";`gateway));
  enlist `HDB_DIR);
