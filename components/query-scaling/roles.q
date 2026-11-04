// components/query-scaling/roles.q — contracts for query scaling (tests/resolver/FORMAT.md).
//
// Transcribed from scripts/hooks.sh. A QR the GW dials, RA_SCALE worker triplets (RDB_i follower,
// HDB_i, QP_i) on consecutive ports, and REST_GW_COUNT REST adapters. Peers are found by
// capability, never by name; the widened leader -hdbPort list needs nothing here because the core
// RDB already needs every hdb-store.

.res.role `name`script`port`provides!(
  `QR; "components/query-scaling/src/qr.q"; `QR_PORT; enlist `router);

// Worker port i: PARALLEL_PORT_RANGE_START + 3*index (+1 hdb, +2 qp). Expansion order RDB_i HDB_i QP_i.
.res.group `name`count`roles!(`worker; `RA_SCALE; (
  // Follower RDB. Nick starts RDB_i before HDB_i, so the EOD-reload peer is not waited for.
  `name`role`script`port`args`needs`provides!(
    "RDB_"; `RDB_N; "core/src/rdb.q";
    {[i] .res.envj[`PARALLEL_PORT_RANGE_START] + 3*i`index};
    ("-T";"$QUERY_TIMEOUT";"-tplogDir";"$TPLOG_DIR";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR";
     "-role";"follower";"$PERSIST_FLAG");
    (`arg`provides!("-tpPort";`tickerplant);
     `arg`provides`group`wait!("-hdbPort";`$"hdb-replica";`same;0b));
    enlist `$"rdb-replica");
  // Worker HDB: maps the shared HDB root (so the leader RDB reloads it at EOD) and serves its own QP.
  `name`role`script`port`args`provides!(
    "HDB_"; `HDB_N; "core/src/hdb.q";
    {[i] 1 + .res.envj[`PARALLEL_PORT_RANGE_START] + 3*i`index};
    ("-T";"$QUERY_TIMEOUT";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR");
    `$("hdb-store";"hdb-replica"));
  // Query processor: peers = router, gateway, its own triplet, and the idb tier when one exists
  // (qp.q derives one peer per -<tier>Port in .catalog.tiers).
  `name`role`script`port`args`needs!(
    "QP_"; `QP_N; "components/query-scaling/src/qp.q";
    {[i] 2 + .res.envj[`PARALLEL_PORT_RANGE_START] + 3*i`index};
    ("-T";"$QUERY_TIMEOUT");
    (`arg`provides!("-qrPort";`router);
     `arg`provides!("-gwPort";`gateway);
     `arg`provides`group!("-rdbPort";`$"rdb-replica";`same);
     `arg`provides`group!("-hdbPort";`$"hdb-replica";`same);
     `arg`tier`required!("-idbPort";`idb;0b)))));

// REST adapters share one port (SO_REUSEPORT); the core GW drops its own listener (-noRest 1) because
// a rest-adapter is provided. They are the stack's REST front door, so they are public.
.res.group `name`count`roles!(`rest; `REST_GW_COUNT; enlist
  `name`role`script`port`portToken`args`needs`provides`expose!(
    "REST_GW_"; `REST_GW_N; "components/query-scaling/src/rest-gw.q"; `REST_PORT; "rp,$REST_PORT";
    ("-analyticsDir";"$ANALYTIC_DIR");
    enlist `arg`provides!("-gwPort";`gateway);
    enlist `$"rest-adapter"; `public));

// Extensions. The GW dials the QR at load, so -qrPort is a waited need of the extension.
.res.ext `select`files`needs`args!(enlist[`name]!enlist `GW; enlist "components/query-scaling/src/gw-ext.q";
  enlist `arg`provides!("-qrPort";`router);
  ("-reqTimeout";"$REQ_TIMEOUT"));
.res.ext `select`files!(enlist[`name]!enlist `TP; enlist "components/query-scaling/src/tp-ext.q");
