// @kind script
// @name core/src/rdb.q
// @fileoverview The realtime database. It subscribes to the tickerplant for every streaming table in
// the catalog, replays the day's TP log, holds today's data in memory and serves queries on it. At each
// end of day (.u.end) it runs .rdb.eod, then the .rdb.hooks.eod hooks. If the tickerplant is unreachable
// at start-up, it loads the schemas itself, serves empty tables and reconnects on its timer. Extension
// files load after the definitions and before the first connect to the tickerplant.
// @param -tpPort {long} the tickerplant's port
// @needs tickerplant
// @param [-tpHost] {string} the tickerplant's host; localhost when absent
// @param -hdbDir {string} the HDB root, which the end-of-day save writes
// @param [-schemaDir] {string} the schema directories, read only when the tickerplant is unreachable;
// SCHEMA_DIR when absent
// @param [-role] {symbol} leader (the default) saves the day and reloads the HDBs; follower clears its
// memory at end of day unless the tickerplant promotes it; any other value is a component's, whose
// extension file reassigns .rdb.eod
// @param [-noPersist] {long} 1: no end-of-day save
// @env RA_HOME the repo root, where the script finds core/utils/main.q
// @env RA_CORE the core's directory, when it is not $RA_HOME/core
// @env SCHEMA_DIR the schema directories, when -schemaDir is absent
// @capability rdb serves queries on today's data, held in memory, for every streaming table
// @capability rdb-replica serves queries on today's data as rdb does, a copy for one query worker; as a
// follower it saves nothing at end of day unless the tickerplant promotes it
// @see .rdb.eod
// @see core/README.md

if[not "w"=first string .z.o;system "sleep 1"];

.ra.i.core:$[count c:getenv`RA_CORE; c; $[count h:getenv`RA_HOME; h; first system"pwd"],"/core"];
system"l ",.ra.i.core,"/utils/main.q";

.log.info["Initializing RDB"];

// @desc Role and the live leader flag (MAIN_FLAG may be flipped remotely by a failover hook)
.rdb.role:`$$[`role in key CLI_ARGS; first CLI_ARGS[`role]; "leader"];
MAIN_FLAG:.rdb.role=`leader;
.log.info[("RDB role [%s]"; string .rdb.role)];

// @desc Ephemeral realtime toggle (-noPersist 1): skip the end-of-day writedown
NO_PERSIST:(`noPersist in key CLI_ARGS) and 1=first "J"$CLI_ARGS[`noPersist];
if[NO_PERSIST; .log.warn["-noPersist set: RDB will NOT write down at EOD (ephemeral realtime)"]];

// @desc Peer addressing — a bare port from the CLI; the host defaults to localhost
.rdb.tpHost:.cli.host`tpHost;
.u.x:enlist first CLI_ARGS[`tpPort];
.rdb.hdbDir:first CLI_ARGS[`hdbDir];

// @desc Standard kdb-tick subscriber upd hook — append rows into the matching root table.
// Only catalog streaming tables are kept (staging tables are the RTE's business); a bad record
// is logged and skipped so one malformed row cannot kill a tplog replay.
//
// @param t       {symbol}    Target table name
// @param x       {table|*}   Rows to insert
upd:{[t;x]
    .log.debug[("[FLOW RDB] upd received | table=%s rows=%d"; string t; $[98h=type x;count x;count first x])];
    if[t in .catalog.streaming;
        @[t insert; x; {[t;e] .log.warn[("Insert failed for [%s]: %s"; string t; e)]}[t]]];
    };

// @desc Does a partition dir already exist on disk for this table/date?
.rdb.i.partExists:{[dt;t]
    p:hsym `$ .rdb.hdbDir,"/",(string dt),"/",string t;
    0<count @[key; p; {()}]
 };

// @desc Which tables the EOD writedown may touch: catalog persisted tables (streaming AND
// partitioned) that hold rows, or whose partition does not exist yet. An empty table is
// never written over a partition another writer (batch, document ingest) already created —
// that silently truncated it. Genuinely-empty realtime partitions are still created, as
// kdb-tick expects, so queries don't hit a missing table dir.
.rdb.i.eodTables:{[dt]
    cand:.catalog.persisted[] inter tables`.;
    keep:cand where {[dt;t] (0<count value t) or not .rdb.i.partExists[dt;t]}[dt] each cand;
    skipped:cand except keep;
    if[count skipped;
        .log.warn[("EOD: not writing %d empty table(s) over existing partitions: %s";
            count skipped; "," sv string skipped)]];
    keep
 };

// @desc .Q.hdpf restricted to an explicit table list (largest first, dpft then clear). The
// HDBs reload afterwards, through .rdb.reloadHdbs.
.rdb.i.hdpf:{[dir;pt;fld;tabs]
    tabs:tabs idesc count each value each tabs;
    {[dir;pt;fld;t] .Q.dpft[dir;pt;fld;t]; @[`.;t;0#]}[dir;pt;fld] each tabs;
 };

// ── HDB reloads ──────────────────────────────────────────────────────────
// @kind function
// @name .rdb.reloadHdbs
// @category extension-point
// @fileoverview Reload every HDB on the tickerplant's list (.u.hdbList), so that the RDB that owns
// the end-of-day save reaches every one, whether it is the leader or a follower the tickerplant
// promoted. Each is dialled (2 s) and reloaded in turn; a failure is logged, not raised. A
// replacement .rdb.eod calls it after its save.
// @returns {long} the number of HDBs reloaded
.rdb.reloadHdbs:{[]
    l:@[TP_H; (`.u.hdbList;::); {.log.warn["EOD: could not read the registered HDBs from the TP: ",x]; ([] procName:`$(); host:(); port:`long$())}];
    ok:{[n;host;p]
        h:@[hopen; (.tls.dial[host; string p]; 2000); {0Ni}];
        if[null h; .log.warn[("HDB %s at %s:%d unreachable; not reloaded"; string n; host; p)]; :0b];
        r:@[{x "system \"l .\""; 1b}; h; {[n;e] .log.warn[("HDB %s reload failed: %s"; string n; e)]; 0b}[n]];
        @[hclose; h; ::]; r}'[l`procName; l`host; l`port];
    .log.info[("Reloaded %d of %d registered HDB(s): %s"; sum ok; count l; " " sv string l`procName)];
    sum ok
 };

// @kind function
// @name .rdb.eod
// @category extension-point
// @fileoverview The end-of-day action, run by .u.end before the .rdb.hooks.eod hooks. Default: the
// leader saves `.rdb.i.eodTables` under the date partition, re-applies `g#sym`, and reloads every
// HDB (.rdb.reloadHdbs); followers and ephemeral RDBs clear memory only. A component reassigns it
// to replace the save (intraday writedown flushes and merges).
// @param x {date} the partition date to write under
.rdb.eod:{[x]
    t:tables`.; t@:where `g=attr each t@\:`sym;
    $[MAIN_FLAG and not NO_PERSIST;
        [.log.info["Running EOD save"];
         .rdb.i.hdpf[`:.; x; `sym; .rdb.i.eodTables x];
         @[;`sym;`g#] each t;
         .rdb.reloadHdbs[]];
        @[`.;t;@[;`sym;`g#]0#]];
 };

// @kind data
// @name .rdb.hooks.eod
// @category extension-point
// @fileoverview End-of-day hooks, name -> {[date] ...}, run by .u.end after .rdb.eod.
.rdb.hooks.eod:()!();

// @kind data
// @name .rdb.hooks.afterReplay
// @category extension-point
// @fileoverview Hooks run after every successful connect to the tickerplant and replay,
// name -> {[] ...}.
.rdb.hooks.afterReplay:()!();

// @desc EOD entry point called by the TP — runs the role's action, then the hooks
.u.end:{[x]
    .log.info[("Running .u.end for %s"; string x)];
    .rdb.eod x;
    .hooks.run[`rdb.eod; .rdb.hooks.eod; x];
    };

// @desc Replay the TP log into root tables, then `cd` into the HDB dir for save-down.
// Replay is trapped: a missing or unreadable tplog logs a warning and the RDB still
// subscribes for live updates (today's earlier rows are lost, the process stays alive).
.u.rep:{
    (.[;();:;].)each x;
    if[null first y;:()];
    @[-11!;y;{.log.warn["tplog replay skipped: ",x]}];
    system "cd ",.rdb.hdbDir
 };

// @desc Tickerplant handle — null until `.rdb.connectTP[]` succeeds; cleared on disconnect
TP_H:0N;

// @desc Connect to TP, register as leader/follower, subscribe to the streaming tables, replay
// the log, then run .rdb.hooks.afterReplay.
//
// @returns        {boolean}   1b on success, 0b if the TP was unreachable
.rdb.connectTP:{[]
    h:@[hopen; .tls.dial[.rdb.tpHost; .u.x 0]; {.log.warn["Failed to connect to TP: ",x]; 0N}];
    if[null h; :0b];
    TP_H::h;
    .u.rep . h ({[pn;ldr]
        .u.regRDB[pn;ldr];
        ((.u.sub[;`] each .u.t inter .catalog.streaming); `.u `i`L)}; .ra.procName; MAIN_FLAG);
    .hooks.run[`rdb.afterReplay; .rdb.hooks.afterReplay; ::];
    .log.info[("Connected to TP at port [%s]"; .u.x 0)];
    1b
    };

// @desc Open a TP connection with exponential backoff + jitter
.rdb.connectTPWithRetry:{[maxRetries]
    i:0;
    connected:0b;
    while[(i < maxRetries) and not connected;
        connected:.rdb.connectTP[];
        if[not connected;
            delay:(0.1 * 2 xexp i) + 0.1 * first 1?1f;
            .log.warn[("TP connect attempt %d/%d failed, retrying in %s ms";i+1;maxRetries;string`long$1000*delay)];
            system"sleep ",string delay;
        ];
        i+:1;
    ];
    connected
    };

// @desc Reconnection timer — re-establishes the TP subscription when `TP_H` is null
.timer.funcs[`rdbReconnectTP]:{[] if[null TP_H; .rdb.connectTP[]]};

// @desc Clear `TP_H` when the tracked TP handle closes
.hooks.pc[`rdbTp]:{[h] if[h~TP_H; .log.warn["Lost connection to TP"]; TP_H::0N]};

// @desc Async query executor used by scatter-gather callers: evaluates `query` and sends the
// result back to the caller asynchronously as (`.qp.collectResult; reqID; src; result).
.db.execAsync:{[reqID;src;query]
    res:@[value; query; {`error`msg!("Query failed";x)}];
    neg[.z.w] (`.qp.collectResult; reqID; src; res); neg[.z.w][];
 };

// @desc Evaluate incoming async messages — required for receiving TP upd calls
.z.ps:{value x};

// ── Extension point ──────────────────────────────────────────────────────
.ra.extend[];

// Initial TP connect — if unreachable after retries, load schemas from -schemaDir so the
// process stays alive with empty tables and the reconnect timer can catch up later.
if[not .rdb.connectTPWithRetry[10];
    .log.warn["TP not available — loading schemas from files"];
    .main.loadDir["Schema"; $[`schemaDir in key CLI_ARGS; first CLI_ARGS[`schemaDir]; getenv`SCHEMA_DIR]];
    .catalog.checkSchemas[tables`.];
    @[;`sym;`g#] each tables`.;
    system "cd ",.rdb.hdbDir
    ];

// 60s housekeeping timer (reconnect, log rollover, etc.) unless an extension set its own
if[not system"t"; system"t 60000"];

.log.info[("RDB successfully initialized on port [%s] HDB location [%s]";`long$first system"p";first system"pwd")];

// ── Metrics ──────────────────────────────────────────────────────────────
.metrics.collectors[`rdb]:{[]
    ts:tables[`.];
    raze (
        .metrics.g[`rdb_tp_connected; "1 if TP_H is a live handle.";not null TP_H];
        .metrics.g[`rdb_leader;       "1 if this RDB owns the end-of-day save (MAIN_FLAG).";MAIN_FLAG];
        .metrics.g[`rdb_persist_enabled; "1 unless launched with -noPersist 1.";not NO_PERSIST];
        $[0=count ts; 0#.metrics.i.schema;
            raze .metrics.gl[`rdb_rows;"Row count of each in-memory table."]'[
                {enlist[`table]!enlist string x} each ts; count each value each ts]]
    )
 };
