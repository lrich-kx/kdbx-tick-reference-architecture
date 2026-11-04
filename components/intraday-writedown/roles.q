// components/intraday-writedown/roles.q — contracts for intraday writedown (tests/resolver/FORMAT.md).
//
// Transcribed from scripts/hooks.sh. The core RDB becomes the writedown RDB (replacement); an IDB
// serves the flushed int-partitions; a CHAINED_RDB takes over the `rdb tier. Nothing here names
// another component: the IDB is found by tier, the TP and HDBs by capability.

// The IDB must be live before the first flush signal, so the writedown RDB needs it (wait 1b).
.res.role `name`script`port`args`tiers!(
  `IDB; "components/intraday-writedown/src/idb.q"; `IDB_PORT;
  ("-T";"$QUERY_TIMEOUT";"-hdbDir";"$HDB_DIR";"-idbDir";"$IDB_DIR";"-schemaDir";"$SCHEMA_DIR");
  enlist `idb);

// Replacement for the core RDB: same contract plus the flush arguments. It no longer serves queries
// (no `rdb tier) and is the one writer of both the HDB (EOD save) and the IDB staging directory.
.res.role `name`replace`script`port`args`needs`writes!(
  `RDB; 1b; "core/src/rdb.q"; `RDB_PORT;
  ("-T";"$QUERY_TIMEOUT";"-tplogDir";"$TPLOG_DIR";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR";
   "-role";"writedown";"$PERSIST_FLAG";
   "-idbDir";"$IDB_DIR";"-flushIntvMin";"$FLUSH_INTV_MIN");
  (`arg`provides!("-tpPort";`tickerplant);
   `arg`provides`many`wait!("-hdbPort";`$"hdb-store";1b;0b);
   `arg`tier`wait!("-idbPort";`idb;1b));
  `HDB_DIR`IDB_DIR);

// The query-role RDB: serves the `rdb tier from the TP stream and the IDB watermark. It reloads only
// the core HDB (-hdbPort is the single `hdb tier, never the worker HDBs).
.res.role `name`script`port`args`needs`tiers!(
  `CHAINED_RDB; "core/src/rdb.q"; `CHAINED_RDB_PORT;
  ("-T";"$QUERY_TIMEOUT";"-tplogDir";"$TPLOG_DIR";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR";
   "-idbDir";"$IDB_DIR";"-role";"chained";"$PERSIST_FLAG");
  (`arg`provides!("-tpPort";`tickerplant);
   `arg`tier!("-hdbPort";`hdb));
  enlist `rdb);

// Extension files, in Nick's ra_add_ext order (each lands in its own RA_EXT_<NAME>).
.res.ext `stage`files!(`all; enlist "components/intraday-writedown/src/catalog-ext.q");
.res.ext `select`files!(enlist[`name]!enlist `TP; enlist "components/intraday-writedown/src/tp-ext.q");
.res.ext `select`files!(enlist[`name]!enlist `RDB; enlist "components/intraday-writedown/src/rdb-writedown.q");
// gw-ext.q reads -idbPort (CLI_ARGS`idbPort), so the argument belongs to this extension.
.res.ext `select`files`needs!(enlist[`name]!enlist `GW; enlist "components/intraday-writedown/src/gw-ext.q";
  enlist `arg`tier!("-idbPort";`idb));
.res.ext `select`files!(enlist[`name]!enlist `CHAINED_RDB; enlist "components/intraday-writedown/src/rdb-chained.q");

.res.prepare `op`when`args!(`mkdir; {[s] 1b}; enlist "$IDB_DIR");
