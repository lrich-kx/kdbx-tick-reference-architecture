// @kind script
// @name core/src/rdb.q
// @fileoverview The realtime database. It subscribes to the tickerplant for every streaming table in
// the catalog, replays the day's TP log, holds today's data in memory and serves queries on it. If the
// tickerplant is unreachable at start-up, it loads the schemas itself, serves empty tables and
// reconnects every TP_RECONNECT_MS. Extension files load after the definitions and before the first
// connect to the tickerplant.
// Leadership: the tickerplant's registry (.u.RDB_CONNECTIONS) is authoritative. The connect handshake
// sends the role and the end-of-day priority (lower wins, null never leads) and takes MAIN_FLAG from the
// flag the tickerplant recorded. A core tickerplant records the flag asked for; query-scaling's
// tp-ext.q elects among the RDBs that announced readiness (.u.rdbReady, sent once the replay
// succeeded) and flips MAIN_FLAG remotely.
// End of day: a core tickerplant sends .u.end[date]; the leader saves (.rdb.eod), fills every
// partition with every table (.rdb.fillPartitions) and reloads every HDB registered with the
// tickerplant (.rdb.reloadHdbs); everyone else clears (.rdb.eodClear). A fencing tickerplant
// (tp-ext.q) sends .u.endAs[date;isLeader]: the leader saves and confirms with .u.eodAck, and the
// others hold the closing day (.rdb.held) until the tickerplant relays .u.eodConfirmed[date]. If the
// leader fails before confirming, the next leader saves from its held copy. A hold is never dropped:
// RDB_EOD_ACK_TIMEOUT_MS only bounds how long the wait is quiet. The .rdb.hooks.eod hooks run after
// the role's action.
// @param -tpPort {long} the tickerplant's port
// @needs tickerplant
// @param [-tpHost] {string} the tickerplant's host; localhost when absent
// @param -hdbDir {string} the HDB root, which the end-of-day save writes
// @param [-schemaDir] {string} the schema directories, read only when the tickerplant is unreachable;
// SCHEMA_DIR when absent
// @param [-role] {symbol} leader (the default) asks to save the day, with priority 0; follower clears
// or holds the day at end of day, with priority 100, unless the tickerplant makes it the leader; any
// other value is a component's, whose extension file reassigns .rdb.eod, with no priority
// @param [-eodPriority] {long} the end-of-day priority this RDB announces, in place of its role's
// @param [-noPersist] {long} 1: no end-of-day save
// @env RA_HOME the repo root, where the script finds core/utils/main.q
// @env RA_CORE the core's directory, when it is not $RA_HOME/core
// @env SCHEMA_DIR the schema directories, when -schemaDir is absent
// @env TP_RECONNECT_MS the reconnect cadence while the tickerplant is lost, in milliseconds
// @env RDB_EOD_PRIORITY the end-of-day priority, when -eodPriority is absent
// @env RDB_EOD_ACK_TIMEOUT_MS how long a held end of day waits quietly for the leader, in milliseconds
// @capability rdb serves queries on today's data, held in memory, for every streaming table
// @capability rdb-replica serves queries on today's data as rdb does, a copy for one query worker; as a
// follower it saves nothing at end of day unless the tickerplant makes it the leader
// @see .rdb.eod
// @see core/README.md

if[not "w"=first string .z.o;system "sleep 1"];

.ra.i.core:$[count c:getenv`RA_CORE; c; $[count h:getenv`RA_HOME; h; first system"pwd"],"/core"];
system"l ",.ra.i.core,"/utils/main.q";

.log.info["Initializing RDB"];

// @desc Role and the live leader flag (MAIN_FLAG may be flipped remotely by the TP's election)
.rdb.role:`$$[`role in key CLI_ARGS; first CLI_ARGS[`role]; "leader"];
MAIN_FLAG:.rdb.role=`leader;
.log.info[("RDB role [%s]"; string .rdb.role)];

// @desc End-of-day priority announced to the TP (lower number wins; 0N = never elected).
// -eodPriority n, else env RDB_EOD_PRIORITY_<procName>, else env RDB_EOD_PRIORITY, else the
// role default (leader 0, follower 100, anything else null — a component extension may set
// its own when .rdb.i.priorityPinned is 0b, as intraday-writedown's does).
.rdb.i.priorityPinned:0b;
.rdb.eodPriority:{[role]
    v:$[`eodPriority in key CLI_ARGS; "J"$first CLI_ARGS`eodPriority; 0Nj];
    if[null v; v:"J"$getenv `$"RDB_EOD_PRIORITY_",.ra.procName];
    if[null v; v:"J"$getenv`RDB_EOD_PRIORITY];
    .rdb.i.priorityPinned::not null v;
    $[not null v; v; role=`leader; 0j; role=`follower; 100j; 0Nj]
    }[.rdb.role];
.log.info[("RDB end-of-day priority [%s]%s"; $[null .rdb.eodPriority; "ineligible"; string .rdb.eodPriority]; $[.rdb.i.priorityPinned; " (pinned)"; ""])];

// @desc The TP's current date, from the connect handshake and advanced by one at every end of
// day; null until the first connect. Extensions that stage data by day read it.
.rdb.tpDate:0Nd;

// @desc 1b once the tplog replay of the current connection succeeded (set by .u.rep; 0b after
// a failed or skipped replay). Readiness is announced to the TP only when it is 1b, so an RDB
// that lost the morning is never elected to save the day.
.rdb.replayOk:0b;

// @desc How long (ms) a held end of day waits quietly for the leader's confirmation before the
// wait is reported as an error (RDB_EOD_ACK_TIMEOUT_MS, default 300000). The hold is never
// dropped by the timeout.
.rdb.eodAckTimeoutMs:{v:"J"$getenv`RDB_EOD_ACK_TIMEOUT_MS; $[null v; 300000; 0|v]}[];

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

// @desc Give every date partition under `root` every catalog-partitioned table that any
// partition already holds, writing an empty splay where one is missing — the catalog-aware form
// of .Q.chk. The HDB takes its table list from the LAST partition, so a date written by one
// writer only (a batch load of one table, a document-ingest date, an EOD that skipped an empty
// table) breaks every query on the missing tables with "./<date>/<table>. OS reports: No such
// file" as soon as another partition carries them. Existing table dirs are never touched (the
// intent of .rdb.i.eodTables: never truncate another writer's partition); a stub's schema is
// the latest partition's copy of that table. Table dirs the catalog does not list are left
// alone and reported. The sym file is not touched (stubs are empty, already-enumerated columns).
// Called by every EOD path after its own writes and before the HDBs are told to reload; one
// `key` per partition, so it is cheap at any partition count. Returns the (part; tab) pairs
// written. A segmented root (par.txt) is delegated to .Q.chk.
//
// @param root    {symbol|string}  HDB root (hsym or path)
.rdb.fillPartitions:{[root]
    root:$[-11h=type root; root; hsym `$root];
    none:([] part:`symbol$(); tab:`symbol$());
    ents:(),@[key; root; {`symbol$()}];
    if[`par.txt in ents; .log.warn["fillPartitions: segmented root (par.txt), delegating to .Q.chk"]; .Q.chk root; :none];
    dates:ents where not null "D"$string ents;
    dates:dates where 11h=type each key each ` sv/: root,/:dates;        / directories only
    if[0=count dates; :none];
    have:dates!{[root;d] (),key ` sv root,d}[root] each dates;
    seen:distinct raze value have;
    if[count stray:seen except .catalog.partitioned;
        .log.warn[("fillPartitions: %d non-catalog table dir(s) in partitions, not propagated: %s"; count stray; "," sv string stray)]];
    want:.catalog.partitioned inter seen;
    pairs:raze {[have;want;d] m:want except have d; flip `part`tab!(count[m]#d; m)}[have;want] each dates;
    if[0=count pairs; .log.debug["fillPartitions: every partition carries every partitioned table"]; :none];
    latest:desc dates;
    src:want!{[root;have;latest;t] d:first latest where t in/: have latest; 0!select from 0#get ` sv root,d,t,`}[root;have;latest] each want;
    {[root;src;p] (` sv root,p[`part],p[`tab],`) set src p`tab}[root;src] each pairs;
    .log.info[("fillPartitions: wrote %d empty table dir(s) across %d partition(s): %s"; count pairs;
        count distinct pairs`part; ", " sv {string[x`part],"/",string x`tab} each pairs)];
    pairs
 };

// @desc .Q.hdpf restricted to an explicit table list (largest first, dpft then clear), then fill
// the partitions the HDBs will see. The HDBs reload afterwards, through .rdb.reloadHdbs.
.rdb.i.hdpf:{[dir;pt;fld;tabs]
    tabs:tabs idesc count each value each tabs;
    {[dir;pt;fld;t] .Q.dpft[dir;pt;fld;t]; @[`.;t;0#]}[dir;pt;fld] each tabs;
    @[{.rdb.fillPartitions x}; dir; {.log.error["EOD: partition fill failed (HDB queries on this date may error until .Q.chk runs): ",x]}];
 };

// ── HDB reloads ──────────────────────────────────────────────────────────
// @kind function
// @name .rdb.reloadHdbs
// @category extension-point
// @fileoverview Reload every HDB on the tickerplant's list (.u.hdbList), so that whichever RDB leads
// the end-of-day save reaches every one, however many there are and whenever they started. Each is
// dialled (2 s) and reloaded in turn; a failure is logged, not raised. A replacement .rdb.eod calls it
// after its save.
// @returns {long} the number of HDBs reloaded
.rdb.reloadHdbs:{[]
    l:@[TP_H; (`.u.hdbList;::); {.log.warn["EOD: could not read the registered HDBs from the TP: ",x]; ([] procName:`$(); host:(); port:`long$())}];
    ok:{[n;host;p]
        h:@[hopen; (.tls.dial[host; string p]; 2000); {0Ni}];
        if[null h; .log.warn[("HDB %s at %s:%d unreachable; not reloaded"; string n; host; p)]; :0b];
        r:@[{x "system \"l .\""; 1b}; h; {[n;e] .log.warn[("HDB %s reload failed: %s"; string n; e)]; 0b}[n]];
        @[hclose; h; ::]; r}'[l`procName; l`host; l`port];
    n:`long$sum `boolean$ok;
    .log.info[("Reloaded %d of %d registered HDB(s): %s"; n; count l; " " sv string l`procName)];
    n
 };

// @desc Async send to the TP (message as a list for `value`), flushed; 0b when disconnected.
// The one seam through which this file talks to the TP outside the handshake, so a unit suite
// records the messages instead of needing a handle.
.rdb.i.tpSend:{[msg] if[null TP_H; :0b]; neg[TP_H] msg; neg[TP_H][]; 1b};

// @desc The TP functions the connect handshake found (`rdbReady`eodAck inter key `.u):
// what this TP can consume. Empty until the first connect.
.rdb.i.tpCaps:`symbol$();

// @desc The root tables that carry `g#sym (the ones the RDB ingests into)
.rdb.i.gTables:{[] t:tables`.; t where `g=attr each t@\:`sym};

// @kind function
// @name .rdb.eod
// @category extension-point
// @fileoverview The leader's end-of-day action. Default: save `.rdb.i.eodTables` under the date
// partition, fill every partition, re-apply `g#sym`, and reload every HDB (.rdb.reloadHdbs). Called
// only when this RDB owns the save (MAIN_FLAG, not -noPersist); followers run .rdb.eodClear instead.
// A component reassigns it to replace the save (intraday writedown flushes and merges); a replacement
// must leave the tables empty.
// @param x {date} the partition date to write under
.rdb.eod:{[x]
    t:.rdb.i.gTables[];
    .log.info["Running EOD save"];
    .rdb.i.hdpf[`:.; x; `sym; .rdb.i.eodTables x];
    @[;`sym;`g#] each t;
    .rdb.reloadHdbs[];
 };

// @kind function
// @name .rdb.eodClear
// @category extension-point
// @fileoverview The follower's end-of-day action: empty every ingest table, keep `g#sym.
.rdb.eodClear:{[] t:.rdb.i.gTables[]; @[`.;t;@[;`sym;`g#]0#];};

// @kind data
// @name .rdb.hooks.eod
// @category extension-point
// @fileoverview End-of-day hooks, name -> {[date] ...}, run after the role's end-of-day action.
.rdb.hooks.eod:()!();

// @kind data
// @name .rdb.hooks.afterReplay
// @category extension-point
// @fileoverview Hooks run after every successful connect to the tickerplant and replay,
// name -> {[] ...}.
.rdb.hooks.afterReplay:()!();

// @desc Days held in memory under a fencing TP: date -> (table -> rows), the closing day's
// snapshot a follower keeps until the leader confirms the save (.rdb.eodConfirmed) or this RDB
// is told to save it itself (.u.endAs[date;1b]). Never dropped by a timeout.
.rdb.held:(`date$())!();
.rdb.heldSince:(`date$())!`timestamp$();

// @desc Hold the closing day: snapshot every ingest table with rows under `x`, then empty the
// live tables so the new day's rows go into fresh tables. A date already held is left as it is
// (the live tables then belong to the next day); a second unconfirmed day is an error, not a
// drop.
.rdb.eodHold:{[x]
    if[x in key .rdb.held;
        .log.error[("EOD for %s is already held and unconfirmed: keeping the first snapshot, the live tables were not touched"; string x)]; :()];
    if[count key .rdb.held;
        .log.error[("EOD for %s: a previous end of day (%s) is still unconfirmed by the TP; a second day is now held in memory — check the leader RDB and the HDB, then .rdb.eodConfirmed[date] or .u.endAs[date;1b] on this RDB";
            string x; "," sv string key .rdb.held)]];
    t:.rdb.i.gTables[]; t@:where 0<count each value each t;
    .rdb.held[x]:t!value each t;
    .rdb.heldSince[x]:.z.p;
    .rdb.eodClear[];
    .log.warn[("EOD for %s: %d row(s) in %d table(s) held in memory until the leader confirms the save"; string x; sum count each value .rdb.held x; count t)];
 };

// @desc The TP relayed the leader's confirmation for `x`: drop the hold. Also the operator's
// remedy once a held day has been verified on disk.
.rdb.eodConfirmed:{[x]
    if[not x in key .rdb.held; .log.debug[("EOD for %s confirmed; nothing held here"; string x)]; :()];
    n:sum count each value .rdb.held x;
    .rdb.held::.rdb.held _ x; .rdb.heldSince::.rdb.heldSince _ x;
    .log.info[("EOD for %s confirmed by the leader: %d held row(s) released"; string x; n)];
 };
.u.eodConfirmed:{[x] .rdb.eodConfirmed x};

// @desc Date of the last end of day whose save failed (0Nd when none): the rows of that day
// are still in memory (live tables under a core TP, .rdb.held under a fencing one) and must be
// saved by hand (fix the HDB root, then `.u.end[date]` / `.u.endAs[date;1b]` on this RDB).
// Exposed as the rdb_eod_failed metric.
.rdb.eodFailed:0Nd;

// @desc Run the leader action under protection: 1b on success. A failed action is logged as
// an error with the rows it left in memory (they are NOT discarded: they are the only copy)
// and recorded in .rdb.eodFailed.
.rdb.i.runEod:{[x]
    ok:@[{.rdb.eod x; 1b}; x; {[x;e]
        left:tables[`.] where 0<count each value each tables`.;
        .log.error[("END OF DAY SAVE FAILED for %s: %s — %d row(s) of that day are still in memory (%s) and are not on disk; fix the HDB root and run .u.end[%s] on this RDB";
            string x; e; sum count each value each left; "," sv string left; string x)];
        .rdb.eodFailed::x; 0b}[x]];
    if[ok; .rdb.eodFailed::0Nd];
    ok
 };

// @desc Save a held day: install its snapshot as the live tables, run the leader action, then
// put the new day's rows back. On success the hold is dropped; on failure it is kept (the
// snapshot is the only copy) and the live tables still carry only the new day.
.rdb.i.saveHeld:{[x]
    snap:.rdb.held x; t:key snap;
    live:t!value each t;
    .log.warn[("EOD for %s: saving %d held row(s) as the leader"; string x; sum count each value snap)];
    {[t;v] @[`.;t;:;v]}'[t;value snap];
    ok:.rdb.i.runEod x;
    {[t;v] @[`.;t;:;@[v;`sym;`g#]]}'[t;value live];
    if[ok; .rdb.held::.rdb.held _ x; .rdb.heldSince::.rdb.heldSince _ x];
    ok
 };

// @desc The leader's confirmation to a fencing TP, remembered and re-sent at the next connect
// when the TP is unreachable (a TP restarted mid-save still learns the day was saved).
.rdb.i.pendingAck:();
.rdb.i.ack:{[x;ok]
    .rdb.i.pendingAck::(x;ok);
    if[.rdb.i.tpSend (`.u.eodAck; .ra.procName; x; ok); .rdb.i.pendingAck::()];
 };
.rdb.i.resendAck:{[] if[count .rdb.i.pendingAck; if[`eodAck in .rdb.i.tpCaps; .rdb.i.ack . .rdb.i.pendingAck]]};

// @desc Save a day this RDB never held: it connected after that day closed (its replay was the
// next day's log), yet the TP asks it to save the day because nobody else can. The live tables
// belong to the new day and must not be written under `x`. The default has nothing of that
// day and refuses (0b -> a failed ack); a component whose role keeps that day on disk
// overrides it (intraday-writedown merges the day's staged int-partitions). Returns 1b on
// success.
//
// @param x       {date}      The closed day to save
.rdb.eodPast:{[x]
    .log.error[("Asked to save %s but this RDB holds only %s (it connected after that day closed): nothing of %s here — a holder must save it (.u.endAs[%s;1b]) or the operator resolves it on the TP (.u.qs.resolveEod[%s])";
        string x; string .rdb.tpDate; string x; string x; string x)];
    0b
 };
.rdb.i.runPast:{[x]
    ok:@[.rdb.eodPast; x; {[x;e] .log.error[("END OF DAY SAVE FAILED for %s (a day this RDB never held): %s"; string x; e)]; 0b}[x]];
    .rdb.eodFailed::$[ok; 0Nd; x];
    ok
 };

// @desc End of day for date `x`. `fenced` is 1b when the TP decided the leader (.u.endAs) and
// waits for the confirmation; 0b for a core TP's plain .u.end. Leader (MAIN_FLAG, persisting):
// save — from the held snapshot when this RDB holds `x`, through .rdb.eodPast when `x` closed
// before this RDB connected (the live tables are a later day), else from the live tables — and
// confirm when fenced. Follower under a fencing TP: hold. Follower under a core TP, or
// ephemeral: clear. Then the EOD hooks. Advances .rdb.tpDate.
.rdb.i.endOfDay:{[x;fenced]
    .log.info[("Running .u.end for %s as %s%s"; string x; $[MAIN_FLAG;"leader";"follower"]; $[fenced;" (fenced by the TP)";""])];
    past:fenced and (not null .rdb.tpDate) and x<.rdb.tpDate;     / re-issued by the TP for a day that closed before this RDB connected
    ok:$[MAIN_FLAG and not NO_PERSIST;
            $[x in key .rdb.held; .rdb.i.saveHeld x; past; .rdb.i.runPast x; .rdb.i.runEod x];
        fenced and not NO_PERSIST; [.rdb.eodHold x; 1b];
        [.rdb.eodClear[]; 1b]];
    / a fenced leader whose save of the live tables failed: hold what is left under `x`, so the
    / new day's rows do not mix with it (another RDB saves `x`; the confirmation releases this)
    if[fenced and MAIN_FLAG and not ok; if[not past or x in key .rdb.held; .rdb.eodHold x]];
    .rdb.tpDate::max .rdb.tpDate,x+1;
    if[fenced and MAIN_FLAG; .rdb.i.ack[x;ok]];
    .hooks.run[`rdb.eod; .rdb.hooks.eod; x];
    ok
 };

// @desc EOD entry point of a core TP — the role's action by this RDB's own MAIN_FLAG
.u.end:{[x] .rdb.i.endOfDay[x;0b];};

// @desc EOD entry point of a fencing TP: the TP says whether this RDB saves (`ldr`), and the
// save is confirmed back with .u.eodAck.
.u.endAs:{[x;ldr] MAIN_FLAG::ldr; .rdb.i.endOfDay[x;1b];};

// @desc Housekeeping: a held day whose confirmation is overdue is an error every tick (never
// dropped); the operator decides (.rdb.eodConfirmed[date] once verified on disk, or
// .u.endAs[date;1b] to save it here).
.rdb.i.heldOverdue:{[] key[.rdb.heldSince] where (.z.p - value .rdb.heldSince) > 1000000j*.rdb.eodAckTimeoutMs};
.rdb.i.reportHeld:{[]
    {.log.error[("EOD for %s unconfirmed for more than %d ms: %d row(s) still held in memory (the leader never confirmed the save) — verify the partition, then .rdb.eodConfirmed[%s] or .u.endAs[%s;1b] on this RDB";
        string x; .rdb.eodAckTimeoutMs; sum count each value .rdb.held x; string x; string x)]} each .rdb.i.heldOverdue[];
 };
.timer.funcs[`rdbEodHold]:.rdb.i.reportHeld;

// @desc Replay the TP log into root tables, then `cd` into the HDB dir for save-down.
// Replay is trapped: a missing or unreadable tplog logs a warning and the RDB still
// subscribes for live updates (today's earlier rows are lost, the process stays alive) but
// .rdb.replayOk stays 0b, so it does not announce itself as ready to lead.
.u.rep:{
    (.[;();:;].)each x;
    .rdb.replayOk::1b;
    if[null first y;:()];
    .rdb.replayOk::@[{-11!x; 1b};y;{.log.warn["tplog replay skipped: ",x]; 0b}];
    system "cd ",.rdb.hdbDir
 };

// @desc Tickerplant handle — null until `.rdb.connectTP[]` succeeds; cleared on disconnect
TP_H:0N;

// @desc Connect to TP, register (role, end-of-day priority, the leader flag asked for),
// subscribe to the streaming tables, replay the log, announce readiness to a TP that elects,
// then run .rdb.hooks.afterReplay.
//
// @returns        {boolean}   1b on success, 0b if the TP was unreachable
.rdb.connectTP:{[]
    h:@[hopen; .tls.dial[.rdb.tpHost; .u.x 0]; {.log.warn["Failed to connect to TP: ",x]; 0N}];
    if[null h; :0b];
    TP_H::h;
    / the TP's registry is authoritative for the leader flag: register with the role and
    / priority, take back the flag the TP recorded (an electing TP hands out the flag itself,
    / after this RDB has announced readiness), the TP's date and what this TP can consume
    r:h ({[pn;spec]
        .u.regRDB[pn;spec];
        ((.u.sub[;`] each .u.t inter .catalog.streaming); `.u `i`L; .u.RDB_CONNECTIONS[.z.w;`leader]; .u.d; key[`.u] inter `rdbReady`eodAck)};
        .ra.procName; `role`priority`leader!(.rdb.role; .rdb.eodPriority; MAIN_FLAG));
    if[not MAIN_FLAG~r 2;
        .log.warn[("TP registered this RDB as %s (asked for %s): %s"; $[r 2;"leader";"follower"]; $[MAIN_FLAG;"leader";"follower"];
            $[`rdbReady in r 4; "the TP elects the leader once the RDBs announce readiness"; "another RDB already holds the leader role"])];
        MAIN_FLAG::r 2];
    .rdb.tpDate::r 3;
    .rdb.i.tpCaps::(),r 4;
    .u.rep . 2#r;
    $[.rdb.replayOk;
        if[`rdbReady in .rdb.i.tpCaps; .rdb.i.tpSend (`.u.rdbReady; .ra.procName)];
        .log.warn["Replay failed: this RDB does not announce readiness and will not be elected to save the day until it reconnects"]];
    .rdb.i.resendAck[];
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

// @desc TP reconnect cadence. While the TP handle is lost the housekeeping period (\t) is
// lowered to TP_RECONNECT_MS (default 2000, floor 250) and restored on reconnect, so a TP
// restart costs seconds rather than a 60 s tick. q has one timer: the other entries run at the
// fast cadence meanwhile (the log roller is idempotent, the writedown flush rate-limits itself).
// A period of 0 (timer off) and a period already at or below the cadence are left alone.
.rdb.tpReconnectMs:{v:"J"$getenv`TP_RECONNECT_MS; $[null v; 2000; 250|v]}[];
.rdb.i.tpTimerSaved:0N;
.rdb.i.tpFastOn:{[]
    if[not null .rdb.i.tpTimerSaved; :()];
    cur:system"t";
    if[(0=cur) or cur<=.rdb.tpReconnectMs; :()];
    .rdb.i.tpTimerSaved:cur;
    system"t ",string .rdb.tpReconnectMs;
    .log.info[("TP down: reconnecting every %d ms (housekeeping period %d ms restored on reconnect)"; .rdb.tpReconnectMs; cur)];
 };
.rdb.i.tpFastOff:{[]
    if[null .rdb.i.tpTimerSaved; :()];
    system"t ",string .rdb.i.tpTimerSaved;
    .log.info[("TP back: housekeeping period restored to %d ms"; .rdb.i.tpTimerSaved)];
    .rdb.i.tpTimerSaved:0N;
 };
// @desc 1b while the timer runs at the reconnect cadence
.rdb.tpFastReconnect:{[] not null .rdb.i.tpTimerSaved};

// @desc Reconnection timer — re-establishes the TP subscription when `TP_H` is null
.timer.funcs[`rdbReconnectTP]:{[] if[null TP_H; .rdb.i.tpFastOn[]; if[.rdb.connectTP[]; .rdb.i.tpFastOff[]]]};

// @desc Clear `TP_H` when the tracked TP handle closes and switch to the fast reconnect cadence
.hooks.pc[`rdbTp]:{[h] if[h~TP_H; .log.warn["Lost connection to TP"]; TP_H::0N; .rdb.i.tpFastOn[]]};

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
// TP unreachable at start: reconnect at the fast cadence straight away
if[null TP_H; .rdb.i.tpFastOn[]];

.log.info[("RDB successfully initialized on port [%s] HDB location [%s]";`long$first system"p";first system"pwd")];

// ── Metrics ──────────────────────────────────────────────────────────────
.metrics.collectors[`rdb]:{[]
    ts:tables[`.];
    raze (
        .metrics.g[`rdb_tp_connected; "1 if TP_H is a live handle.";not null TP_H];
        .metrics.g[`rdb_leader;       "1 if this RDB owns the end-of-day save (MAIN_FLAG).";MAIN_FLAG];
        .metrics.g[`rdb_persist_enabled; "1 unless launched with -noPersist 1.";not NO_PERSIST];
        .metrics.g[`rdb_eod_failed;   "1 if the last end-of-day save failed and that day's rows are still in memory (.rdb.eodFailed).";not null .rdb.eodFailed];
        .metrics.g[`rdb_eod_priority; "End-of-day priority announced to the TP (lower wins); null when this RDB is never elected.";.rdb.eodPriority];
        .metrics.g[`rdb_replay_ok;    "1 if the tplog replay of the current TP connection succeeded (readiness announced).";.rdb.replayOk];
        .metrics.g[`rdb_eod_held_days; "Closed days held in memory awaiting the leader's confirmation (.rdb.held).";count .rdb.held];
        .metrics.g[`rdb_eod_held_rows; "Rows held in memory across those days.";sum count each raze value each value .rdb.held];
        .metrics.g[`rdb_eod_unconfirmed; "1 if a held day has waited longer than RDB_EOD_ACK_TIMEOUT_MS for the leader's confirmation.";0<count .rdb.i.heldOverdue[]];
        .metrics.g[`rdb_tp_fast_reconnect; "1 while the timer runs at TP_RECONNECT_MS because the TP is unreachable.";.rdb.tpFastReconnect[]];
        $[0=count ts; 0#.metrics.i.schema;
            raze .metrics.gl[`rdb_rows;"Row count of each in-memory table."]'[
                {enlist[`table]!enlist string x} each ts; count each value each ts]]
    )
 };
