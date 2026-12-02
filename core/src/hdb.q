// @kind script
// @name core/src/hdb.q
// @fileoverview The historical database. It mounts the partitioned database under -hdbDir, creating
// an empty root on a fresh install, and serves queries on it, with every catalog table present before
// its first partition exists. .hdb.reload and .hdb.refresh remap the disk without a restart, and
// .hdb.tmo.disarm and .hdb.tmo.restore lift the query timeout around a long operation. Extension files
// load after the database is mounted and before the timer starts.
// @param -hdbDir {string} the HDB root
// @param [-schemaDir] {string} the schema directories; SCHEMA_DIR when absent
// @param [-tpPort] {long} the tickerplant to register with for end-of-day reloads; the HDB registers
// again when that connection drops
// @needs tickerplant register
// @param [-tpHost] {string} the tickerplant's host; localhost when absent
// @env RA_HOME the repo root, where the script finds core/utils/main.q
// @env RA_CORE the core's directory, when it is not $RA_HOME/core
// @env SCHEMA_DIR the schema directories, when -schemaDir is absent
// @capability hdb serves queries on the partitioned history, and reloads it on .hdb.reload or
// .hdb.refresh
// @capability hdb-replica serves queries on the partitioned history as hdb does, a copy of the same
// root for one query worker
// @see .hdb.reload
// @see core/README.md

// Capture the launch dir up front: `\l $HDB_DIR` cd's into the HDB directory, so any later
// relative load must resolve against this absolute base (main.q's .ra.home is absolute).
HDBQ_HOME:first system"pwd";

.ra.i.core:$[count c:getenv`RA_CORE; c; $[count h:getenv`RA_HOME; h; first system"pwd"],"/core"];
system"l ",.ra.i.core,"/utils/main.q";

.log.info["Initializing HDB"];

// Load table schemas so the HDB answers meta / queries before its first partition exists.
// Loaded BEFORE mounting the db so real partitions override these empty in-memory tables.
.main.loadDir["Schema"; $[`schemaDir in key CLI_ARGS; first CLI_ARGS[`schemaDir]; getenv`SCHEMA_DIR]];
.catalog.checkSchemas[tables`.];
// Staging tables ride the tickerplant only — they are never on disk, so drop them here
![`.; (); 0b; .catalog.staging[] inter tables`.];

// Present the `date` partition column up front on catalog-partitioned tables so meta and
// date-filtered queries match the post-EOD partitioned shape on a cold start.
{[tn] t:value tn; if[not `date in cols t; t:update date:`date$() from t]; tn set `date xcols t;} each .catalog.partitioned inter tables`.;
@[;`sym;`g#] each tables`.;

// Mount the on-disk historical database (partitioned tables override the empty in-mem schema). On a fresh
// install the RDB has not saved a day yet, so the HDB creates the (empty) root itself.
system "mkdir -p '",(first CLI_ARGS`hdbDir),"'";
system"l ",first CLI_ARGS[`hdbDir];

// ── Capabilities and index discovery ─────────────────────────────────────
// @kind data
// @name .hdb.capabilities
// @category extension-point
// @fileoverview The capabilities this HDB announces at run time, name -> {[] boolean}: a component
// registers a niladic predicate (`vectorCapable, say), and routers ask through .hdb.capability and
// .hdb.capabilityFlags.
.hdb.capabilities:()!();
.hdb.capability:{[n] $[n in key .hdb.capabilities; 1b~@[.hdb.capabilities n; ::; 0b]; 0b]};
.hdb.capabilityFlags:{[] k:key .hdb.capabilities; k!.hdb.capability each k};

// @kind function
// @name .hdb.indexList
// @category extension-point
// @fileoverview The indexes resident on this HDB: empty on the core, and an index component
// reassigns it.
// @returns {table} one row per index: table, index, kind, column, dims, metric
.hdb.indexList:{[] ([] table:`$(); index:`$(); kind:`$(); column:`$(); dims:`long$(); metric:`$())};

// ── Reload / refresh ─────────────────────────────────────────────────────
// @kind data
// @name .hdb.hooks.afterLoad
// @category extension-point
// @fileoverview Hooks run after every reload or refresh, name -> {[mode] ...}, where mode is `full
// (.hdb.reload) or `incr (.hdb.refresh).
.hdb.hooks.afterLoad:()!();
.hdb.lastRefresh:0Np;                 / .z.p of the last successful refresh, null until one completes
.hdb.lastRefreshSecs:0Nf;             / wall-clock duration of the last refresh, seconds

.hdb.i.doRefresh:{[mode]
    .log.info[("Reloading HDB from disk (mode=%s)"; string mode)];
    t0:.z.p;
    system "l .";
    .hooks.run[`hdb.afterLoad; .hdb.hooks.afterLoad; mode];
    .Q.gc[];
    .hdb.lastRefresh:.z.p;
    .hdb.lastRefreshSecs:`float$(.hdb.lastRefresh - t0) % 1000000000;
    .log.info[("HDB reloaded (mode=%s). Tables [%s] from [%s]"; string mode; `#tables[]; first system"pwd")];
    `ok
 };

// @desc Full reload — picks up data added outside the normal tick EOD path. Returns `ok.
.hdb.reload:{[] .hdb.i.doRefresh[`full]};
// @desc Incremental refresh — same disk remap; components may append to indexes instead of rebuilding
.hdb.refresh:{[] .hdb.i.doRefresh[`incr]};

// ── Query-timeout (-T) disarm / restore ──────────────────────────────────
// q arms -T per message at receipt and it cannot be cleared from inside the handler, so a
// caller running a long maintenance operation disarms it with a PRIOR message, runs the work,
// then restores. The state lives here so .z.pc can restore it if that caller disappears.
.hdb.tmo.saved:0Ni;                    / saved -T while disarmed (0Ni = armed)
.hdb.tmo.owner:0Ni;                    / handle that requested the disarm

.hdb.tmo.disarm:{[]
    if[not null .hdb.tmo.saved;
        .log.warn[("Query timeout already disarmed by handle %d — taking over"; .hdb.tmo.owner)]];
    .hdb.tmo.saved:system"T";
    .hdb.tmo.owner:.z.w;
    system"T 0";
    .log.info[("Query timeout disarmed (was %d s) at the request of handle %d"; .hdb.tmo.saved; .hdb.tmo.owner)];
    .hdb.tmo.saved
 };

.hdb.tmo.restore:{[]
    if[null .hdb.tmo.saved; :0b];
    system"T ",string .hdb.tmo.saved;
    .log.info[("Query timeout restored to %d s"; .hdb.tmo.saved)];
    .hdb.tmo.saved:0Ni;
    .hdb.tmo.owner:0Ni;
    1b
 };

.hooks.pc[`hdbTmo]:{[h]
    if[(not null .hdb.tmo.owner) and h=.hdb.tmo.owner;
        .log.warn["Connection that disarmed the query timeout closed without restoring it — restoring now"];
        .hdb.tmo.restore[]];
 };

// @desc Async query executor used by scatter-gather callers (see rdb.q)
.db.execAsync:{[reqID;src;query]
    res:@[value; query; {`error`msg!("Query failed";x)}];
    neg[.z.w] (`.qp.collectResult; reqID; src; res); neg[.z.w][];
 };

// @desc Evaluate incoming async messages
.z.ps:{value x};

// @desc Return freed heap to the OS each tick
.timer.funcs[`gc]:{[] .Q.gc[]};

// ── Extension point ──────────────────────────────────────────────────────
.ra.extend[];

// 5-second housekeeping timer unless an extension set its own: short enough that the HDB is
// registered again within seconds of the TP restarting (below)
if[not system"t"; system"t 5000"];

// ── Registration with the TP (-tpPort) ───────────────────────────────────
// An elastic peer registers itself: the TP keeps the one list of HDBs (.u.hdbs), and the RDB
// that owns the end-of-day save, whichever it is, reloads every HDB on it. At start-up the TP is
// listening already (the HDB waits for it); a few quick retries cover a target that only orders
// by start, and after that the housekeeping timer retries, which is also how the HDB registers
// again after the TP restarts. The dial times out in 500 ms, so an unreachable TP never holds
// up queries for long.
.hdb.reg.h:0Ni;
.hdb.reg.register:{[]
    if[not null .hdb.reg.h; :1b];
    h:@[hopen; (.tls.dial[.cli.host`tpHost; first CLI_ARGS`tpPort]; 500); {0Ni}];
    if[null h; :0b];
    neg[h] (`.u.registerHdb; `procName`host`port!(`$.ra.procName; .cli.selfHost[]; `long$system"p")); neg[h][];
    .hdb.reg.h:h;
    .log.info[("Registered with the TP on port [%s] for end-of-day reloads as %s"; first CLI_ARGS`tpPort; .cli.selfHost[])];
    1b
 };
if[`tpPort in key CLI_ARGS;
    .hooks.pc[`hdbReg]:{[h] if[h=.hdb.reg.h; .log.warn["Lost the TP; registering again on the timer"]; .hdb.reg.h:0Ni]};
    .timer.funcs[`hdbReg]:{[] .hdb.reg.register[]};
    {[] i:0; while[(i<6) and not .hdb.reg.register[]; system"sleep ",string 0.1*2 xexp i; i+:1]}[];
    if[null .hdb.reg.h; .log.warn["TP not reachable yet; registering on the housekeeping timer"]]];

.log.info[("HDB successfully initialized. Loaded tables [%s] from [%s]";`#tables[];first system"pwd")];

// ── Metrics ──────────────────────────────────────────────────────────────
.metrics.collectors[`hdb]:{[]
    parts:$[`pv in key `.Q; count .Q.pv; 0];
    caps:.hdb.capabilityFlags[];
    raze (
        .metrics.g[`hdb_partitions; "Date partitions loaded (count .Q.pv); 0 for a non-partitioned/empty HDB.";parts];
        .metrics.g[`hdb_last_refresh_time_seconds;
            "Unix epoch seconds of the last successful .hdb.reload/.hdb.refresh; null until one completes.";
            $[null .hdb.lastRefresh; 0Nf; `float$(.hdb.lastRefresh - 1970.01.01D00:00:00.000000000) % 1000000000]];
        .metrics.g[`hdb_registered; "1 while registered with the TP (-tpPort) for end-of-day reloads.";not null .hdb.reg.h];
        .metrics.g[`hdb_refresh_seconds; "Wall-clock duration of the last reload/refresh; null until one completes.";.hdb.lastRefreshSecs];
        $[0=count caps; 0#.metrics.i.schema;
            raze .metrics.gl[`hdb_capability;"Dynamic capability flags registered by components."]'[
                {enlist[`capability]!enlist string x} each key caps; value caps]]
    )
 };
