// core/component.q — the core's contract: six roles and what they need (ADDONS.md).
//
// Each need names WHAT it needs (the tickerplant, the rdb, every hdb-store), never which instance: the
// resolver fills it from whatever the stack provides, so a component never edits these rows.
.comp.name:`core;
.comp.core:"1.0.0";

// ---- settings: the environment overrides any of them (samples/env/core.env keeps a copy for launch.sh) ----
// Paths hang off $RA_HOME (the repo, placed by the runner or renderer) and are absolute, because the q
// processes cd into the HDB root once connected.
.comp.defaults[`RA_HOME]:"$RA_HOME";
.comp.defaults[`RA_CORE]:"$RA_HOME/core";
.comp.defaults[`ROOT_DIR]:"$RA_HOME";                                      // alias kept for older docs
// Deployment inputs
.comp.defaults[`SCHEMA_DIR]:"$RA_HOME/samples/schemas";                     // one or more .q files defining the tables
.comp.defaults[`CATALOG_FILE]:"$RA_HOME/config/catalog.q";                  // the deployment catalog (core/utils/catalog.q)
.comp.defaults[`SAMPLE_DATA]:"$RA_HOME/samples/data";                       // read by the CSV feed publishers
.comp.defaults[`FH_ANALYTIC_DIR]:"$RA_HOME/samples/data/fh-analytics";      // .fh.upsert.* publishers loaded by the FH
.comp.defaults[`ANALYTIC_DIR]:"$RA_HOME/samples/analytics";                 // REST endpoint analytics loaded by the GW
.comp.defaults[`RTE_ENRICH_FILE]:"$RA_HOME/samples/enrichments/enrich-sample.q";  // loaded by the RTE ("" to disable)
// Runtime state (each process creates what it writes)
.comp.defaults[`TPLOG_DIR]:"$RA_HOME/app/tplogs";
.comp.defaults[`TPLOG_NAME]:"tpLog";
.comp.defaults[`HDB_DIR]:"$RA_HOME/app/hdb";
.comp.defaults[`PROCESS_LOG_DIR]:"$RA_HOME/app/proclogs";
// Logging: trace|debug|info|warn|error|fatal; LOG_STDOUT=1 keeps console sinks beside the file; LOG_FILE=0 is console-only
.comp.defaults[`LOG_LEVEL]:"info";
.comp.defaults[`LOG_STDOUT]:"0";
.comp.defaults[`LOG_FILE]:"1";
// Process ports
.comp.defaults[`TICK_PORT]:"5010";
.comp.defaults[`RDB_PORT]:"5011";
.comp.defaults[`HDB_PORT]:"5012";
.comp.defaults[`GW_PORT]:"5013";                                            // q-IPC and REST
.comp.defaults[`FH_PORT]:"5014";
.comp.defaults[`RTE_PORT]:"5016";
// Feed and query behaviour
.comp.defaults[`FH_TIMER]:"60000";                                          // publish interval, ms
.comp.defaults[`QUERY_TIMEOUT]:"60";                                        // -T on RDB and HDB, seconds
.comp.defaults[`REALTIME_PERSIST]:"1";                                      // 0 = ephemeral: no tplog, no end-of-day save
// Transport and observability (opt-in). TLS_HOST and SSL_*_FILE are read from the environment when set.
.comp.defaults[`TLS_MODE]:"0";                                              // 0 plaintext, 1 mixed, 2 TLS-only (-E); core/utils/tls.q
.comp.defaults[`METRICS_ENABLED]:"0";                                       // 1 serves /metrics /health /ready on every port
// The core flags every role passes, computed from the settings above
.comp.defaults[`TLS_FLAG]:{[] m:.res.env`TLS_MODE; $[(0<count m)&not m~enlist "0";"-E ",m;""]};
.comp.defaults[`PERSIST_FLAG]:{[] $[(enlist "0")~.res.env`REALTIME_PERSIST;"-noPersist 1";""]};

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
