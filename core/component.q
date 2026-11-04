// core/component.q — the core's contract: six roles and what they need (ADDONS.md).
//
// Each need names WHAT it needs (the tickerplant, the rdb, every hdb-store), never which instance: the
// resolver fills it from whatever the stack provides, so a component never edits these rows.
.comp.name:`core;
.comp.core:"1.0.0";

// The core flags, derived from their settings as launch.sh's ra_env_compose does
.comp.derive:`TLS_FLAG`PERSIST_FLAG!(
  {[] m:.res.env`TLS_MODE; $[(0<count m)&not m~enlist "0";"-E ",m;""]};
  {[] $[(enlist "0")~.res.env`REALTIME_PERSIST;"-noPersist 1";""]});

// The GW serves REST itself unless something else in the stack provides the REST adapters.
.comp.roles:flip `name`script`port`args`provides`writes`expose!flip (
  (`TP;  "core/src/tick.q"; `TICK_PORT;
    ("-schemaDir";"$SCHEMA_DIR";"-tplogDir";"$TPLOG_DIR";"$PERSIST_FLAG");
    enlist `tickerplant; enlist `TPLOG_DIR; `internal);
  (`RDB; "core/src/rdb.q"; `RDB_PORT;
    ("-T";"$QUERY_TIMEOUT";"-tplogDir";"$TPLOG_DIR";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR";"-role";"leader";"$PERSIST_FLAG");
    enlist `rdb; enlist `HDB_DIR; `internal);
  (`HDB; "core/src/hdb.q"; `HDB_PORT;
    ("-T";"$QUERY_TIMEOUT";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR");
    `$("hdb";"hdb-store"); `symbol$(); `internal);
  (`FH;  "core/src/fh.q"; `FH_PORT;
    ("-fhDir";"$FH_ANALYTIC_DIR";"-fhTimer";"$FH_TIMER");
    `symbol$(); `symbol$(); `internal);
  (`RTE; "core/src/rte.q"; `RTE_PORT;
    ("-schemaDir";"$SCHEMA_DIR";.res.when[`RTE_ENRICH_FILE;("-enrichFile";"$RTE_ENRICH_FILE")]);
    `symbol$(); `symbol$(); `internal);
  (`GW;  "core/src/gw.q"; `GW_PORT;
    ("-analyticsDir";"$ANALYTIC_DIR";.res.when[{[i;s] (`$"rest-adapter") in raze s`provides};("-noRest";"1")]);
    enlist `gateway; `symbol$(); `public));

// The leader RDB owns the end-of-day save and reloads EVERY hdb-store after it (core HDB first, then any
// worker HDBs). It does not wait for them: the reload is a fire-and-forget signal at EOD.
.comp.needs:flip `role`arg`provides`many`wait!flip (
  (`RDB; "-tpPort";  `tickerplant;   0b; 1b);
  (`RDB; "-hdbPort"; `$"hdb-store";  1b; 0b);
  (`FH;  "-tpPort";  `tickerplant;   0b; 1b);
  (`RTE; "-tpPort";  `tickerplant;   0b; 1b);
  (`GW;  "-rdbPort"; `rdb;           0b; 1b);
  (`GW;  "-hdbPort"; `hdb;           0b; 1b));
