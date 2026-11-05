// components/query-scaling/component.q — manifest (pure data, one definition per line)
//
// Query scaling: a query router (QR), N query-worker triplets (QP_i with its own read-replica
// RDB_i and HDB_i), a deferred-sync gateway (the core GW with its dispatch replaced by the
// router path) and a pool of REST adapters sharing one HTTP port. Adds concurrency and read
// isolation to the query path without changing the streaming path.
.comp.name:`$"query-scaling";
.comp.requires:`symbol$();
.comp.version:"0.1.0";
.comp.core:"1.0.0";
.comp.modules:enlist `kx.rest;

// ---- contract (ADDONS.md) ----------------------------------------------------------------------------
// A QR the GW dials, RA_SCALE worker triplets (RDB_i follower, HDB_i, QP_i) on consecutive ports from
// PARALLEL_PORT_RANGE_START, and REST_GW_COUNT REST adapters. Peers are found by what they provide, and a
// worker's own partner by `pair`. Each worker HDB registers with the TP (-tpPort), as the QP does with the QR,
// so whichever RDB owns the EOD save (the leader, or the follower tp-ext.q promotes) reloads every HDB however
// many workers there are, and adding a worker changes no running instance's command line.
// The REST adapters share one port (SO_REUSEPORT) and are the stack's REST front door, so they are public;
// the core GW drops its own listener (-noRest 1) when there are any (REST_GW_COUNT not 0).

// Settings. The worker count is RA_SCALE (-scale).
.comp.defaults[`QR_PORT]:"5018";                     // the query router
.comp.defaults[`REST_PORT]:"5019";                   // HTTP port every REST adapter shares (SO_REUSEPORT, -p rp,PORT)
.comp.defaults[`REST_GW_COUNT]:"1";                  // REST adapters, scaled independently of the workers
.comp.defaults[`PARALLEL_PORT_RANGE_START]:"5040";   // worker i: base+3i (RDB_i), base+3i+1 (HDB_i), base+3i+2 (QP_i)
.comp.defaults[`REQ_TIMEOUT]:"90";                   // gateway request timeout, seconds (keep above QUERY_TIMEOUT)
.comp.defaults[`MAX_QUEUE_DEPTH]:"100";              // requests the router queues when every worker is busy

.comp.roles:flip `name`script`port`args`provides`expose`scale`ready!flip (
  // The QR is ready once it listens: gating it on its workers would deadlock on Kubernetes, where the QPs reach
  // it through its Service (core/utils/metrics.q). Each QP reports its own readiness instead: registered.
  (`QR; "components/query-scaling/src/qr.q"; `QR_PORT; (); enlist `router; `internal; `; ());
  (`RDB_N; "core/src/rdb.q"; (`PARALLEL_PORT_RANGE_START;3;0);
    ("-T";"$QUERY_TIMEOUT";"-tplogDir";"$TPLOG_DIR";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR";"-role";"follower";.res.when[`NO_PERSIST;("-noPersist";"1")]);
    enlist `$"rdb-replica"; `internal; `RA_SCALE; ());
  // Maps the shared HDB root (registering with the TP, so the EOD owner reloads it) and serves its own QP.
  (`HDB_N; "core/src/hdb.q"; (`PARALLEL_PORT_RANGE_START;3;1);
    ("-T";"$QUERY_TIMEOUT";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR");
    `$("hdb-store";"hdb-replica"); `internal; `RA_SCALE; ());
  // qp.q derives one peer per -<tier>Port in .catalog.tiers.
  (`QP_N; "components/query-scaling/src/qp.q"; (`PARALLEL_PORT_RANGE_START;3;2); ("-T";"$QUERY_TIMEOUT");
    `symbol$(); `internal; `RA_SCALE; (`q;".qp.registered"));
  (`REST_GW_N; "components/query-scaling/src/rest-gw.q"; "rp,$REST_PORT"; ("-analyticsDir";"$ANALYTIC_DIR");
    enlist `$"rest-adapter"; `public; `REST_GW_COUNT; ()));

// HDB_i starts after the TP it registers with. The GW dials the QR at load, so it waits for it.
.comp.needs:flip `role`arg`provides`optional`pair`wait!flip (
  (`RDB_N;     "-tpPort";  `tickerplant;    0b; 0b; 1b);
  (`HDB_N;     "-tpPort";  `tickerplant;    0b; 0b; 1b);
  (`QP_N;      "-qrPort";  `router;         0b; 0b; 1b);
  (`QP_N;      "-gwPort";  `gateway;        0b; 0b; 1b);
  (`QP_N;      "-rdbPort"; `$"rdb-replica"; 0b; 1b; 1b);
  (`QP_N;      "-hdbPort"; `$"hdb-replica"; 0b; 1b; 1b);
  (`QP_N;      "-idbPort"; `idb;            1b; 0b; 1b);
  (`REST_GW_N; "-gwPort";  `gateway;        0b; 0b; 1b);
  (`GW;        "-qrPort";  `router;         0b; 0b; 1b));

.comp.extend:flip `role`load`args`when!flip (
  (`GW; enlist "components/query-scaling/src/gw-ext.q"; ("-reqTimeout";"$REQ_TIMEOUT"); `);
  (`GW; ();                                             ("-noRest";"1");               `REST_GW_COUNT);
  (`TP; enlist "components/query-scaling/src/tp-ext.q"; ();                            `));
