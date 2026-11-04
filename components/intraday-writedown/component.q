// components/intraday-writedown/component.q — manifest (pure data, one definition per line)
//
// Intraday writedown: the RDB flushes int-partitions to disk every FLUSH_INTV_MIN minutes
// (writedown role), a chained RDB serves the un-flushed tail on the `rdb tier, and an IDB
// serves the flushed partitions on a new `idb tier. End of day merges the int-partitions into
// the HDB date partition.
.comp.name:`$"intraday-writedown";
.comp.requires:`symbol$();
.comp.processes:`IDB`CHAINED_RDB;
.comp.overrides:`RDB;
.comp.extends:`TP`GW;
.comp.env:`IDB_DIR`IDB_PORT`CHAINED_RDB_PORT`FLUSH_INTV_MIN;
.comp.tiers:enlist `idb;
.comp.version:"0.1.0";
.comp.core:"1.0.0";
.comp.modules:`symbol$();

// ---- contract (ADDONS.md) ----------------------------------------------------------------------------
// The core RDB becomes the writedown RDB (a replacement); an IDB serves the flushed int-partitions; a
// CHAINED_RDB takes over providing `rdb, so the GW's -rdbPort finds it with no rewiring. Nothing here names
// another component's instance: the IDB, the TP and the HDBs are found by what they provide.

// Settings (component.env keeps a copy for launch.sh). IDB_DIR holds the int-partitions
// (<IDB_DIR>/today/<i>/<table>/) and the flush watermark; FLUSH_INTV_MIN is the flush cadence in minutes, and
// so the writedown RDB's maximum data-loss window.
.comp.defaults[`IDB_DIR]:"$RA_HOME/app/idb";
.comp.defaults[`IDB_PORT]:"5015";                    // the intraday database (the `idb tier)
.comp.defaults[`CHAINED_RDB_PORT]:"5017";            // the query-role RDB (the `rdb tier)
.comp.defaults[`FLUSH_INTV_MIN]:"5";

.comp.roles:flip `name`script`port`args`provides`writes`replace!flip (
  (`IDB; "components/intraday-writedown/src/idb.q"; `IDB_PORT;
    ("-T";"$QUERY_TIMEOUT";"-hdbDir";"$HDB_DIR";"-idbDir";"$IDB_DIR";"-schemaDir";"$SCHEMA_DIR");
    enlist `idb; `symbol$(); 0b);
  // The same contract plus the flush arguments. It no longer serves queries (provides nothing) and is the
  // one writer of both the HDB (EOD save) and the IDB staging directory.
  (`RDB; "core/src/rdb.q"; `RDB_PORT;
    ("-T";"$QUERY_TIMEOUT";"-tplogDir";"$TPLOG_DIR";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR";
     "-role";"writedown";"$PERSIST_FLAG";"-idbDir";"$IDB_DIR";"-flushIntvMin";"$FLUSH_INTV_MIN");
    `symbol$(); `HDB_DIR`IDB_DIR; 1b);
  // Serves `rdb from the TP stream and the IDB watermark. It reloads only the core HDB (`hdb).
  (`CHAINED_RDB; "core/src/rdb.q"; `CHAINED_RDB_PORT;
    ("-T";"$QUERY_TIMEOUT";"-tplogDir";"$TPLOG_DIR";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR";
     "-idbDir";"$IDB_DIR";"-role";"chained";"$PERSIST_FLAG");
    enlist `rdb; `symbol$(); 0b));

// The IDB must be live before the first flush signal, so the writedown RDB waits for it. gw-ext.q reads
// -idbPort, so the GW needs the IDB too.
.comp.needs:flip `role`arg`provides`many`wait!flip (
  (`RDB;         "-tpPort";  `tickerplant;  0b; 1b);
  (`RDB;         "-hdbPort"; `$"hdb-store"; 1b; 0b);
  (`RDB;         "-idbPort"; `idb;          0b; 1b);
  (`CHAINED_RDB; "-tpPort";  `tickerplant;  0b; 1b);
  (`CHAINED_RDB; "-hdbPort"; `hdb;          0b; 1b);
  (`GW;          "-idbPort"; `idb;          0b; 1b));

.comp.extend:flip `role`load!flip (
  (`TP;          enlist "components/intraday-writedown/src/tp-ext.q");
  (`RDB;         enlist "components/intraday-writedown/src/rdb-writedown.q");
  (`GW;          enlist "components/intraday-writedown/src/gw-ext.q");
  (`CHAINED_RDB; enlist "components/intraday-writedown/src/rdb-chained.q"));

.comp.catalog:enlist "components/intraday-writedown/src/catalog-ext.q";

.res.prepare `op`args!(`mkdir; enlist "$IDB_DIR");
