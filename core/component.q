// core/component.q — the core's contract: six roles and what they need (ADDONS.md).
//
// Each need names WHAT it needs (the tickerplant, the rdb), never which instance: the
// resolver fills it from whatever the stack provides, so a component never edits these rows. A peer that can
// join while the stack runs registers itself instead of being a need (RESOLVER.md): every HDB registers with
// the tickerplant, so no command line names an HDB, and whichever RDB owns the end-of-day save reloads them all.
.comp.name:`core;
.comp.core:"2.0.0";

// ---- settings: the environment overrides any of them -----------------------------------------------------------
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
// Runtime state (each process creates what it writes). Every shared directory defaults under DATA_DIR: the repo's
// app/ on one host, /data in containers (.comp.serviceDefaults, below), where each one is its own volume.
.comp.defaults[`DATA_DIR]:"$RA_HOME/app";
.comp.defaults[`TPLOG_DIR]:"$DATA_DIR/tplogs";
.comp.defaults[`TPLOG_NAME]:"tpLog";
.comp.defaults[`HDB_DIR]:"$DATA_DIR/hdb";
.comp.defaults[`PROCESS_LOG_DIR]:"$DATA_DIR/proclogs";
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
// Reconnect and end-of-day timing
.comp.defaults[`TP_RECONNECT_MS]:"2000";                                    // retry cadence while the TP is lost (RDB, RTE, sub.q)
.comp.defaults[`GW_RECONNECT_MS]:"5000";                                    // retry cadence while a GW tier is down
.comp.defaults[`RDB_EOD_PRIORITY]:"";                                       // an RDB's end-of-day priority ("": its role's; -eodPriority per role)
.comp.defaults[`RDB_EOD_ACK_TIMEOUT_MS]:"300000";                           // how long a held end of day waits quietly for the leader
// Transport and observability (opt-in). q and core/utils/tls.q read the TLS files from the environment; they are
// settings, and tls.q's @env names them, so that every process gets them on Compose and Helm too, where a
// container gets only the settings its files name (core/scripts/makeCerts.sh writes a set; on Compose the paths
// must be ones the containers see).
.comp.defaults[`TLS_MODE]:"0";                                              // 0 plaintext, 1 mixed, 2 TLS-only (-E); core/utils/tls.q
.comp.defaults[`TLS_HOST]:"";                                               // pins every tcps:// target to one name (tls.q)
.comp.defaults[`SSL_CERT_FILE]:"";                                          // this process's certificate, when it listens with TLS
.comp.defaults[`SSL_KEY_FILE]:"";
.comp.defaults[`SSL_CA_CERT_FILE]:"";                                       // the CA every TLS client verifies a server against
.comp.defaults[`SSL_VERIFY_SERVER]:"";                                      // NO skips that check (q's default is YES)
.comp.defaults[`METRICS_ENABLED]:"0";                                       // 1 serves /metrics /health /ready on every port
.comp.defaults[`METRICS_PREFIX]:"kdb_tick_";                                // prefix of the role metrics (prom's own names have none)
// On (1) when REALTIME_PERSIST is 0: the TP and RDBs then take -noPersist 1. (TLS_MODE, when not 0, is -E on
// every process; the resolver adds it.)
.comp.defaults[`NO_PERSIST]:{[] $[(enlist "0")~.res.env`REALTIME_PERSIST;"1";""]};
// In containers (resolve.q -hostMode service, for Compose and Helm) these replace the defaults above: state in the
// volumes under /data, and logs to stdout only, which `docker compose logs` and `kubectl logs` keep; a container's
// log files would be lost with it. The environment still overrides either.
.comp.serviceDefaults:`DATA_DIR`LOG_STDOUT`LOG_FILE!("/data";"1";"0");

// The files core/utils/main.q loads into every process, which every role's script loads first. Their @env lines
// name the settings every instance reads (core/scripts/needs.q); only core lists common files.
.comp.common:("core/utils/main.q";"core/utils/timer.q";"core/utils/hooks.q";"core/utils/logging.q";
  "core/utils/tls.q";"core/utils/metrics.q";"core/utils/sub.q";"core/utils/catalog.q");

// The GW serves REST itself; query-scaling, which brings REST adapters, extends it with -noRest 1. The shared
// directories: the TP writes its log, which every RDB replays (reads); the RDB writes the HDB root, the HDB reads it.
.comp.roles:flip `name`script`port`args`provides`writes`reads`expose!flip (
  (`TP;  "core/src/tick.q"; `TICK_PORT;
    ("-schemaDir";"$SCHEMA_DIR";"-tplogDir";"$TPLOG_DIR";.res.when[`NO_PERSIST;("-noPersist";"1")]);
    enlist `tickerplant; enlist `TPLOG_DIR; `symbol$(); `internal);
  (`RDB; "core/src/rdb.q"; `RDB_PORT;
    ("-T";"$QUERY_TIMEOUT";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR";"-role";"leader";.res.when[`NO_PERSIST;("-noPersist";"1")]);
    enlist `rdb; enlist `HDB_DIR; enlist `TPLOG_DIR; `internal);
  (`HDB; "core/src/hdb.q"; `HDB_PORT;
    ("-T";"$QUERY_TIMEOUT";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR");
    enlist `hdb; `symbol$(); enlist `HDB_DIR; `internal);
  (`FH;  "core/src/fh.q"; `FH_PORT;
    ("-fhDir";"$FH_ANALYTIC_DIR";"-fhTimer";"$FH_TIMER");
    `symbol$(); `symbol$(); `symbol$(); `internal);
  (`RTE; "core/src/rte.q"; `RTE_PORT;
    ("-schemaDir";"$SCHEMA_DIR";.res.when[`RTE_ENRICH_FILE;("-enrichFile";"$RTE_ENRICH_FILE")]);
    `symbol$(); `symbol$(); `symbol$(); `internal);
  (`GW;  "core/src/gw.q"; `GW_PORT;
    ("-analyticsDir";"$ANALYTIC_DIR");
    enlist `gateway; `symbol$(); `symbol$(); `public));

// Needs are not written here: each script declares the capability a flag needs, as an @needs below the flag's
// @param, and core/scripts/catalog.sh generates needs.q beside this file from them. The leader RDB owns the
// end-of-day save, and then reloads every HDB registered with the TP (.u.hdbs), as any RDB the TP elects leader
// does. An HDB starts after the TP, so it registers at once; it registers again by itself if the TP restarts.
