// @kind extension
// @name components/intraday-writedown/src/rdb-writedown.q
// @fileoverview Adds the writedown role (-role writedown) to the RDB: it subscribes and replays as the
// core RDB does, but holds rows only until the next flush, and is the only saver of the stack. While it
// leads (MAIN_FLAG), every -flushIntvMin minutes it writes the rows older than the cutoff (local time
// of day, floored at midnight) to a new int-partition, <idbDir>/today/<i>/<table>/, drops them from
// memory, saves the watermark, tells the IDB to reload and relays the watermark through the
// tickerplant (.u.broadcastWatermark). Its .rdb.eod flushes the rest, merges the int-partitions into
// the day's HDB partition (sorted, p#sym), clears the staging directory, fills every partition and
// reloads every registered HDB (.rdb.reloadHdbs) and the IDB. Staging is stamped with its day, so a
// day this RDB did not close is moved aside, not merged into today; when this RDB was down at an end
// of day, nobody saves, and the tickerplant re-issues the day when it returns (.rdb.eodPast): it merges
// the staged int-partitions and recovers the un-flushed tail from that day's TP log.
// @param -idbDir {string} the staging directory for the int-partitions and the watermark file
// @param -idbPort {long} the IDB's port, signalled after each flush
// @needs idb push
// @param [-idbHost] {string} the IDB's host; localhost when absent
// @param -flushIntvMin {long} the flush interval in minutes, at least 1: the most data a crash can lose
// @param [-tplogDir] {string} the TP log directory, from which a re-issued day's un-flushed tail is
// recovered; without it that tail is lost
// @env TPLOG_NAME the TP log's file name, before the date
// @see .rdb.flush
// @see components/intraday-writedown/README.md

if[not .rdb.role=`writedown; .ra.fatal["rdb-writedown.q requires -role writedown (got ",string[.rdb.role],")"]];
{if[not x in key CLI_ARGS; .ra.fatal["rdb-writedown.q requires -",string x]]} each `idbDir`idbPort`flushIntvMin;
system "mkdir -p '",(first CLI_ARGS`idbDir),"'";

// The writedown RDB owns persistence: ask the TP for the leader role, at the leader's priority
// unless the operator pinned one (-eodPriority / RDB_EOD_PRIORITY).
MAIN_FLAG:1b;
if[not @[value; `.rdb.i.priorityPinned; 0b]; .rdb.eodPriority:0j];

// @desc IDB endpoint for post-flush `.idb.reload[]` signals
.rdb.idb:.tls.dial[.cli.host`idbHost; first CLI_ARGS[`idbPort]];

// @desc HDB root (hsym) — sym enumeration domain when writing int-partitions
.rdb.hdb:hsym `$.rdb.hdbDir;

// @desc Staging directory (hsym) — root of <idbDir>/today/<i>/<table>/
.rdb.tmp:` sv (hsym `$first CLI_ARGS[`idbDir]),`today;

// @desc Watermark file (hsym) — one timespan: "every row with time < W is persisted to the IDB".
// Lives OUTSIDE today/ so it never inflates the int-partition index.
.rdb.watermarkFile:hsym `$(first CLI_ARGS[`idbDir]),"/.watermark";

// @desc Staging stamp (hsym) — the date the int-partitions under today/ belong to; beside the
// watermark, outside today/. Written by the first flush of a day, removed with the staging.
.rdb.stampFile:hsym `$(first CLI_ARGS[`idbDir]),"/.today-date";

// @desc Final-flush mark (hsym) — the date whose in-memory tail the end-of-day merge has staged
// (or is staging) as the last int-partition; beside the stamp, outside today/. Set before that
// write, removed with the staging. A recovery of the day (.rdb.eodPast) that finds it does not
// replay the tail from the TP log.
.rdb.finalFile:hsym `$(first CLI_ARGS[`idbDir]),"/.final-flushed";

// @desc Atomic write of a small marker file (temp file + rename)
.rdb.i.setMark:{[f;v] tmp:hsym `$(1_string f),".tmp"; tmp set v; system "mv ",(1_string tmp)," ",1_string f};

// @desc Remove the staging's side files: the watermark, the stamp and the final-flush mark
.rdb.i.clearMarks:{[] @[{system "rm -f ",(1_string .rdb.watermarkFile)," ",(1_string .rdb.stampFile)," ",1_string .rdb.finalFile};(::);{[e]}]};

// @desc The date the staging dir belongs to (0Nd when there is no stamp: nothing staged, or a
// staging dir written before stamps existed, which is taken as today's)
.rdb.stagingDate:{[] @[get; .rdb.stampFile; 0Nd]};

// @desc The current TP day (.rdb.tpDate from the handshake, advanced at end of day); the
// calendar when the TP was never reached
.rdb.i.curDate:{[] d:@[value; `.rdb.tpDate; 0Nd]; $[null d; .z.D; d]};

// @desc A staging dir stamped with a day BEFORE `cur` (the day being flushed or saved) belongs
// to an end of day this RDB did not run (it was down, another RDB saved the day from memory):
// move it and its watermark aside to <IDB_DIR>/stale-<date> rather than merge it into today,
// and say so. The IDB reloads empty on the next signal. Returns the stamp moved (0Nd when
// nothing was).
.rdb.i.checkStaging:{[cur]
    s:.rdb.stagingDate[];
    if[null s; :0Nd];
    if[s>=cur; :0Nd];
    dest:` sv (hsym `$first CLI_ARGS[`idbDir]),`$"stale-",string s;
    .log.error[("Staging dir %s is stamped %s but the day in hand is %s: that day's end of day was run by another RDB (or by nobody) — moving the int-partitions and the watermark to %s instead of merging them into today; check the HDB has %s and delete the stale dir";
        string .rdb.tmp; string s; string cur; string dest; string s)];
    system "rm -rf ",1_string dest;
    system "mkdir -p ",1_string dest;
    if[count key .rdb.tmp; system "mv ",(1_string .rdb.tmp)," ",(1_string dest),"/today"];
    if[count key .rdb.watermarkFile; system "mv ",(1_string .rdb.watermarkFile)," ",(1_string dest),"/.watermark"];
    if[count key .rdb.finalFile; system "mv ",(1_string .rdb.finalFile)," ",(1_string dest),"/.final-flushed"];
    system "rm -f ",1_string .rdb.stampFile;
    .rdb.sigIDB[];
    s
 };

// @desc Flush interval in minutes (floored at 1)
.rdb.flushIntv:1|"J"$first CLI_ARGS[`flushIntvMin];

// @desc Tables this role flushes and merges: catalog persisted tables that exist here
.rdb.persistedTables:{[] .catalog.persisted[] inter tables`.};

// @desc Read a splayed table off disk if its directory exists, else return an empty list. A
// directory that exists but cannot be read (a flush or final flush that died mid-write) is
// skipped with an error rather than failing the whole merge: its rows were never readable, and
// a flush interrupted before the watermark moved is re-flushed by the replay.
.rdb.get:{$[count key x; @[{select from get x}; x; {[p;e] .log.error[("Skipping unreadable int-partition %s: %s"; string p; e)]; ()}[x]]; ()]};

// @desc Read the persisted flush watermark, or null timespan when nothing has been flushed today
.rdb.readWatermark:{[] @[get; .rdb.watermarkFile; 0Nn]};

// @desc Atomically persist the flush watermark (temp file + rename)
.rdb.setWatermark:{[w]
    tmp:hsym `$(1_string .rdb.watermarkFile),".tmp";
    tmp set w;
    system "mv ",(1_string tmp)," ",1_string .rdb.watermarkFile;
    };

// @desc Drop rows older than `w` from every persisted table (in-memory shed, no disk write).
// Assumes time-ordered insert (drops the first n rows). Re-applies `g#sym`.
.rdb.shedBelow:{[w]
    if[null w; :()];
    {[w;tbl]
        n:sum (value tbl)[`time]<w;
        if[n; @[`.;tbl;n _]; @[tbl;`sym;`g#]]
        }[w] each .rdb.persistedTables[];
    };

// @desc Shed rows already persisted — read the watermark and drop below it (post-replay). A
// stale staging dir (another day's) is moved aside first, so its watermark never sheds today.
.rdb.applyWatermark:{[] .rdb.i.checkStaging .rdb.i.curDate[]; .rdb.shedBelow .rdb.readWatermark[]};

// @desc Fire-and-forget IPC to the IDB to reload its int-partitions (logs, never throws)
.rdb.sigIDB:{[]
    @[{h:hopen x; neg[h]".idb.reload[]"; neg[h][]; hclose h}; .rdb.idb; {.log.warn["IDB signal failed: ",x]}]
    };

// @desc The flush cutoff for a flush at local timestamp `now`: the time of day minus the flush
// interval, floored at 0D00:00. The floor keeps the cutoff inside the TP's day: in the first
// interval after midnight nothing in memory is older than the interval, and an unfloored value
// (0D23:5x) would flush the whole new day at once and then, as the watermark, shed the next
// interval's rows unwritten. Pass .z.P (the TP's clock), never .z.p.
//
// @param now     {timestamp} The local time of the flush
// @return        {timespan}
.rdb.i.cutoff:{[now] 0D00:00 | ("n"$now) - .rdb.flushIntv * 0D00:01};

// @desc Periodic flush — move rows older than the cutoff to disk as a fresh int-partition.
// Only while this RDB holds the leader flag: staging written by a non-leader is merged by
// nobody (the TP's election decides who saves; the flag is set remotely).
.rdb.flush:{[] .rdb.i.flushAt .z.P};

// @desc The flush at local timestamp `now` (.rdb.flush with the clock injected, for the unit suite)
//
// @param now     {timestamp} The local time of the flush
.rdb.i.flushAt:{[now]
    if[NO_PERSIST; :()];
    if[not MAIN_FLAG; .log.debug["Flush skipped: this RDB is not the leader"]; :()];
    cutoff:.rdb.i.cutoff now;
    .rdb.i.checkStaging .rdb.i.curDate[];
    .rdb.shedBelow .rdb.readWatermark[];
    idx:count key .rdb.tmp;
    flushed:any {[cutoff;idx;t]
        v:value t;
        n:sum v[`time]<cutoff;
        if[not n;:0b];
        (` sv .rdb.tmp,`$string idx,t,`) set .Q.en[.rdb.hdb] @[;`sym;`g#] 0!n#v;
        @[`.;t;n _];
        @[t;`sym;`g#];
        1b
        }[cutoff;idx] each .rdb.persistedTables[] where 0<count each value each .rdb.persistedTables[];
    if[flushed;
        if[null .rdb.stagingDate[]; .rdb.stampFile set .rdb.i.curDate[]];
        .rdb.setWatermark[cutoff];
        .rdb.sigIDB[];
        if[not null TP_H; (neg TP_H)(`.u.broadcastWatermark; cutoff); (neg TP_H)[]];
        .log.info[("Intraday flush complete | int-partition=%d | cutoff=%s"; idx; string cutoff)]
        ];
    };

// @desc End of day (the leader action): final flush, merge int-partitions into the HDB date
// partition, clean up, signal the HDB peers and the IDB to reload. The staging is merged only
// when it belongs to `x` (unstamped staging counts as today's): a staging dir of an EARLIER day
// is moved aside first (.rdb.i.checkStaging) and the day is written from memory on fresh
// staging; a staging dir of a LATER day (this RDB saves a held day while already flushing the
// next one) is left alone and the day is written straight from memory.
//
// @param x       {date}      Partition date to write under
.rdb.eod:{[x]
    t:.rdb.persistedTables[];
    if[NO_PERSIST; .log.warn["-noPersist: discarding today's rows without writedown"]; @[`.;t;0#]; @[;`sym;`g#] each t; :()];
    .rdb.i.checkStaging x;
    s:.rdb.stagingDate[];
    $[(not null s) and s>x; .rdb.i.eodDirect[x;t]; .rdb.i.eodMerge[x;t]];
    // Every partition must carry every partitioned table (the HDB takes its table list from the
    // latest one): write empty stubs for the tables this merge skipped (nothing flushed today)
    // and for tables other writers hold on other dates, BEFORE the reload below exposes the day.
    @[{.rdb.fillPartitions x}; .rdb.hdb; {.log.error["EOD: partition fill failed (HDB queries may error until .Q.chk runs): ",x]}];
    // Reload every registered HDB, then the IDB (staging is gone, so it loads empty)
    .rdb.reloadHdbs[];
    .rdb.sigIDB[];
    @[;`sym;`g#] each t;
    .log.info[("EOD complete for %s — date partition written"; string x)];
    };

// @desc The merge path: final flush of memory as one more int-partition, every int-partition
// merged into a sorted `p#sym date partition, staging, stamp and watermark removed.
.rdb.i.eodMerge:{[x;t]
    .log.info["Running EOD (final flush + merge of int-partitions)"];
    idx:count key .rdb.tmp;
    / mark first: a recovery after a death from here on must not replay the tail from the TP log
    if[any 0<count each value each t; .rdb.i.setMark[.rdb.finalFile; x]];
    {[idx;tbl] if[count v:value tbl;
        (` sv .rdb.tmp,`$string idx,tbl,`) set .Q.en[.rdb.hdb] @[;`sym;`g#] 0!v]
        }[idx] each t;
    @[`.;t;0#];
    if[count parts:asc key .rdb.tmp;
        dest:` sv .rdb.hdb,`$string x;
        {[parts;dest;tbl]
            raw:raze .rdb.get each {` sv .rdb.tmp,x,y,`}[;tbl] each parts;
            if[count raw; (` sv dest,tbl,`) set @[`sym xasc raw;`sym;`p#]]
            }[parts;dest] each t;
        system"rm -rf ",1_string .rdb.tmp;
        ];
    .rdb.i.clearMarks[];
    };

// ── Recovery of a closed day's un-flushed tail from the TP log ───────────
// @desc The TP log of day `x` (hsym), or ` when this RDB has no -tplogDir or the file is absent
.rdb.i.tplogOf:{[x]
    if[not `tplogDir in key CLI_ARGS; :`];
    f:hsym `$(first CLI_ARGS`tplogDir),"/",getenv[`TPLOG_NAME],string x;
    $[()~key f; `; f]
 };

// @desc Accumulator of the replay (table -> rows) and the filtering `upd` installed while a
// closed day's log is replayed: rows of a persisted table with time >= w are kept (every row
// when w is null: nothing of that day was flushed), everything else is dropped as it is read,
// so only the tail is ever in memory. Rows arrive as a table, a list of column vectors or one
// row of atoms, as the TP logged them.
.rdb.i.tailAcc:()!();
.rdb.i.tailUpd:{[w;t;d]
    if[not t in key .rdb.i.tailAcc; :()];
    c:cols .rdb.i.tailAcc t;
    d:@[{[c;d] $[98h=type d; d; 0>type first d; enlist c!d; flip c!d]}[c]; d;
        {[t;e] .log.warn[("Skipping a malformed [%s] record in the closed day's TP log: %s"; string t; e)]; ()}[t]];
    if[not count d; :()];
    if[not null w; d:d where d[`time]>=w];
    if[count d; .rdb.i.tailAcc[t]:.rdb.i.tailAcc[t],d];
 };

// @desc Rows of day `x` with time >= w for the tables `t`, replayed from that day's TP log
// through .rdb.i.tailUpd; the live tables are not touched. An absent log, a failed replay or an
// RDB without -tplogDir leaves the tail empty and says so (then that tail, at most
// FLUSH_INTV_MIN, is lost).
.rdb.i.logTail:{[x;w;t]
    .rdb.i.tailAcc::t!{0#value x} each t;
    f:.rdb.i.tplogOf x;
    $[null f;
        .log.error[("No TP log of %s under -tplogDir %s (prefix TPLOG_NAME): its un-flushed tail (at most %d min) cannot be recovered"; string x; $[`tplogDir in key CLI_ARGS; first CLI_ARGS`tplogDir; "(not set)"]; .rdb.flushIntv)];
        [saved:upd; upd::.rdb.i.tailUpd[w];
         n:@[{-11!x}; f; {[e] .log.error["Replay of the closed day's TP log failed (keeping what was read): ",e]; 0N}];
         upd::saved;
         .log.warn[("Recovered %d un-flushed row(s) of %s from its TP log %s (%s message(s), rows with time >= %s)"; sum count each .rdb.i.tailAcc; string x; string f; $[null n; "?"; string n]; $[null w; "the start of the day"; string w])]]];
    r:.rdb.i.tailAcc; .rdb.i.tailAcc::()!();
    r
 };

// @desc Save a day this RDB never held (the TP re-issues a closed day to it because nobody else
// can: the chained RDB and the replicas hold only the tail): merge that day's staged
// int-partitions — still under today/ when stamped `x`, or under stale-<x>/ when a flush of the
// new day already moved them aside — with its un-flushed tail recovered from that day's TP log
// (rows at or after the staging's watermark; the whole day when nothing was flushed; nothing
// when the final-flush mark says the tail is already staged) into the date partition. Nothing
// in memory is touched (the live tables are the new day). Returns 1b when the day was written,
// 0b when nothing of it is here (no staging and no log).
.rdb.eodPast:{[x]
    t:.rdb.persistedTables[];
    idb:hsym `$first CLI_ARGS[`idbDir];
    stale:` sv idb,`$"stale-",string x;
    src:$[x=.rdb.stagingDate[]; .rdb.tmp;
          0<count key st:` sv stale,`today; st;
          `];
    root:$[null src; `; src~.rdb.tmp; idb; stale];
    w:$[null src; 0Nn; @[get; ` sv root,`.watermark; 0Nn]];
    final:(not null src) and x~@[get; ` sv root,`$".final-flushed"; 0Nd];
    tail:$[final; [.log.info[("The end-of-day merge of %s had already staged its tail (final-flush mark): nothing to replay from the TP log"; string x)]; t!{0#value x} each t];
                  .rdb.i.logTail[x;w;t]];
    parts:$[null src; `symbol$(); asc key src];
    if[(0=count parts) and not any 0<count each tail;
        .log.error[("Asked to save %s but this RDB holds only %s and has neither staged int-partitions nor a TP log of %s: nothing to write — .u.qs.resolveEod[%s] on the TP once the day is accounted for"; string x; string .rdb.tpDate; string x; string x)];
        :0b];
    .log.warn[("Saving %s from its %d staged int-partition(s)%s and %d recovered row(s) of its un-flushed tail (this RDB connected after that day closed)"; string x; count parts; $[count parts; " under ",string src; ""]; sum count each tail)];
    dest:` sv .rdb.hdb,`$string x;
    {[src;parts;dest;tail;tbl]
        raw:raze (.rdb.get each {` sv x,y,z,`}[src;;tbl] each parts),enlist .Q.en[.rdb.hdb] 0!tail tbl;
        if[count raw; (` sv dest,tbl,`) set @[`sym xasc raw;`sym;`p#]]
        }[src;parts;dest;tail] each t;
    $[null src; ::;
      src~.rdb.tmp; [system"rm -rf ",1_string .rdb.tmp; .rdb.i.clearMarks[]];
      system"rm -rf ",1_string stale];
    @[{.rdb.fillPartitions x}; .rdb.hdb; {.log.error["EOD: partition fill failed (HDB queries may error until .Q.chk runs): ",x]}];
    .rdb.reloadHdbs[];
    .rdb.sigIDB[];
    .log.info[("EOD complete for %s — staged int-partitions and the recovered tail merged into the date partition"; string x)];
    1b
 };

// @desc The direct path: the tables in memory (a held day's snapshot) written straight to the
// date partition, sorted `p#sym; the staging of the newer day is not touched.
.rdb.i.eodDirect:{[x;t]
    .log.warn[("Running EOD for %s from memory only: the staging dir belongs to %s and is left for that day"; string x; string .rdb.stagingDate[])];
    dest:` sv .rdb.hdb,`$string x;
    {[dest;tbl] if[count v:value tbl;
        (` sv dest,tbl,`) set @[`sym xasc .Q.en[.rdb.hdb] 0!v;`sym;`p#]]
        }[dest] each t;
    @[`.;t;0#];
    };

// After every replay drop everything already persisted so the next flush only writes new rows
.rdb.hooks.afterReplay[`watermark]:{[] .rdb.applyWatermark[]};

// Flush on the housekeeping timer, which runs every flushIntv minutes in this role. The entry
// rate-limits itself to one flush per interval (1 s of tick jitter allowed) so a faster timer —
// the core lowers \t to TP_RECONNECT_MS while the TP is unreachable — does not fragment the
// staging dir into one tiny int-partition per tick.
.rdb.lastFlushTick:0Np;
.rdb.i.flushDue:{[now] (null .rdb.lastFlushTick) or now >= .rdb.lastFlushTick + (.rdb.flushIntv*0D00:01) - 0D00:00:01};
.timer.funcs[`rdbFlush]:{[] if[.rdb.i.flushDue .z.p; .rdb.lastFlushTick:.z.p; .rdb.flush[]]};
system"t ",string `long$.rdb.flushIntv * 60000;

.log.info[("Writedown role | flush every [%d] min | staging=[%s] | IDB=[%s]"; .rdb.flushIntv; string .rdb.tmp; string .rdb.idb)];

.metrics.collectors[`rdbWritedown]:{[]
    raze (
        .metrics.g[`rdb_flush_interval_minutes; "Configured -flushIntvMin.";.rdb.flushIntv];
        .metrics.g[`rdb_int_partitions;        "Int-partitions in the staging dir today.";count key .rdb.tmp];
        .metrics.g[`rdb_watermark_seconds;     "Flush watermark as seconds since midnight; null before the first flush.";`float$(.rdb.readWatermark[]) % 1000000000]
    )
 };
