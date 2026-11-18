// components/intraday-writedown/component.q — manifest (pure data, one definition per line)
//
// Intraday writedown: the RDB flushes int-partitions to disk every FLUSH_INTV_MIN minutes
// (writedown role), a chained RDB serves the un-flushed tail on the `rdb tier, and an IDB
// serves the flushed partitions on a new `idb tier. End of day merges the int-partitions into
// the HDB date partition.
.comp.name:`$"intraday-writedown";
.comp.requires:`symbol$();
.comp.version:"0.3.0";
.comp.core:"2.0.0";
.comp.modules:`symbol$();

// ---- contract (ADDONS.md) ----------------------------------------------------------------------------
// The core RDB becomes the writedown RDB (a replacement); an IDB serves the flushed int-partitions; a
// CHAINED_RDB takes over providing `rdb, so the GW's -rdbPort finds it with no rewiring. Nothing here names
// another component's instance: the IDB and the TP are found by what they provide, and the HDBs register with
// the TP, so this RDB's EOD reloads them (.rdb.reloadHdbs) as core's does.

// Settings. IDB_DIR holds the int-partitions
// (<IDB_DIR>/today/<i>/<table>/) and the flush watermark; FLUSH_INTV_MIN is the flush cadence in minutes, and
// so the writedown RDB's maximum data-loss window.
.comp.defaults[`IDB_DIR]:"$DATA_DIR/idb";
.comp.defaults[`IDB_PORT]:"5015";                    // the intraday database (the `idb tier)
.comp.defaults[`CHAINED_RDB_PORT]:"5017";            // the query-role RDB (the `rdb tier)
.comp.defaults[`FLUSH_INTV_MIN]:"5";

.comp.roles:flip `name`script`port`args`provides`writes`reads`replace!flip (
  (`IDB; "components/intraday-writedown/src/idb.q"; `IDB_PORT;
    ("-T";"$QUERY_TIMEOUT";"-hdbDir";"$HDB_DIR";"-idbDir";"$IDB_DIR";"-schemaDir";"$SCHEMA_DIR");
    enlist `idb; `symbol$(); `HDB_DIR`IDB_DIR; 0b);
  // The same contract plus the flush arguments, and the TP log directory, from which the tail of a day it was down
  // for is recovered. It no longer serves queries (provides nothing, so the GW's -rdbPort finds CHAINED_RDB) and is
  // the only writer of both the HDB (EOD save) and the IDB staging directory: the stack's only saver.
  (`RDB; "core/src/rdb.q"; `RDB_PORT;
    ("-T";"$QUERY_TIMEOUT";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR";
     "-role";"writedown";.res.when[`NO_PERSIST;("-noPersist";"1")];"-idbDir";"$IDB_DIR";"-flushIntvMin";"$FLUSH_INTV_MIN";
     "-tplogDir";"$TPLOG_DIR");
    `symbol$(); `HDB_DIR`IDB_DIR; enlist `TPLOG_DIR; 1b);
  // Serves `rdb from the TP stream and the IDB watermark. It reloads nothing: the writedown RDB owns EOD.
  (`CHAINED_RDB; "core/src/rdb.q"; `CHAINED_RDB_PORT;
    ("-T";"$QUERY_TIMEOUT";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR";
     "-idbDir";"$IDB_DIR";"-role";"chained";.res.when[`NO_PERSIST;("-noPersist";"1")]);
    enlist `rdb; `symbol$(); `TPLOG_DIR`IDB_DIR`HDB_DIR; 0b));

// Needs come from the @needs in the scripts and extension files (needs.q, generated): rdb-writedown.q's
// -idbPort makes the writedown RDB wait for the IDB, which must be live before the first flush signal, and
// gw-ext.q's makes the GW need it too.
// A replica RDB (query-scaling's RDB_N, when it is in the stack) runs rdb-chained.q, as CHAINED_RDB does: it sheds
// to the watermark, so the query workers' rdb tier never overlaps the idb tier, and it never saves a day.
.comp.extend:flip `role`load`args`writes!flip (
  (`TP;          enlist "components/intraday-writedown/src/tp-ext.q";      ();                                                 `symbol$());
  (`RDB;         enlist "components/intraday-writedown/src/rdb-writedown.q"; ();                                               `symbol$());
  (`RDB_N;       enlist "components/intraday-writedown/src/rdb-chained.q"; ("-idbDir";"$IDB_DIR");                          `symbol$());
  (`GW;          enlist "components/intraday-writedown/src/gw-ext.q";      ();                                                 `symbol$());
  (`CHAINED_RDB; enlist "components/intraday-writedown/src/rdb-chained.q"; ();                                                 `symbol$()));

.comp.catalog:enlist "components/intraday-writedown/src/catalog-ext.q";
