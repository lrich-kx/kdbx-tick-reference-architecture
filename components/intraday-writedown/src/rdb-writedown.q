// @kind extension
// @name components/intraday-writedown/src/rdb-writedown.q
// @fileoverview Adds the writedown role (-role writedown) to the RDB: it subscribes and replays as the
// core RDB does, but holds rows only until the next flush. Every -flushIntvMin minutes it writes the
// rows older than the cutoff to a new int-partition, <idbDir>/today/<i>/<table>/, drops them from
// memory, saves the watermark, tells the IDB to reload and relays the watermark through the
// tickerplant (.u.broadcastWatermark). Its .rdb.eod flushes the rest, merges the int-partitions into
// the day's HDB partition (sorted, p#sym), clears the staging directory and reloads the HDBs and the
// IDB.
// @param -idbDir {string} the staging directory for the int-partitions and the watermark file
// @param -idbPort {long} the IDB's port, signalled after each flush
// @needs idb
// @param [-idbHost] {string} the IDB's host; localhost when absent
// @param -flushIntvMin {long} the flush interval in minutes, at least 1: the most data a crash can lose
// @see .rdb.flush
// @see components/intraday-writedown/README.md

if[not .rdb.role=`writedown; .ra.fatal["rdb-writedown.q requires -role writedown (got ",string[.rdb.role],")"]];
{if[not x in key CLI_ARGS; .ra.fatal["rdb-writedown.q requires -",string x]]} each `idbDir`idbPort`flushIntvMin;

// The writedown RDB owns persistence: register with the TP as the leader.
MAIN_FLAG:1b;

// @desc IDB endpoint for post-flush `.idb.reload[]` signals
.rdb.idb:.tls.dial[.cli.host`idbHost; first CLI_ARGS[`idbPort]];

// @desc HDB root (hsym) — sym enumeration domain when writing int-partitions
.rdb.hdb:hsym `$.rdb.hdbDir;

// The writedown RDB is the IDB directory's one writer, so it creates it (nothing prepares it)
system "mkdir -p '",(first CLI_ARGS`idbDir),"'";

// @desc Staging directory (hsym) — root of <idbDir>/today/<i>/<table>/
.rdb.tmp:` sv (hsym `$first CLI_ARGS[`idbDir]),`today;

// @desc Watermark file (hsym) — one timespan: "every row with time < W is persisted to the IDB".
// Lives OUTSIDE today/ so it never inflates the int-partition index.
.rdb.watermarkFile:hsym `$(first CLI_ARGS[`idbDir]),"/.watermark";

// @desc Flush interval in minutes (floored at 1)
.rdb.flushIntv:1|"J"$first CLI_ARGS[`flushIntvMin];

// @desc Tables this role flushes and merges: catalog persisted tables that exist here
.rdb.persistedTables:{[] .catalog.persisted[] inter tables`.};

// @desc Read a splayed table off disk if its directory exists, else return an empty list
.rdb.get:{$[count key x;select from get x;()]};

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

// @desc Shed rows already persisted — read the watermark and drop below it (post-replay)
.rdb.applyWatermark:{[] .rdb.shedBelow .rdb.readWatermark[]};

// @desc Fire-and-forget IPC to the IDB to reload its int-partitions (logs, never throws)
.rdb.sigIDB:{[]
    @[{h:hopen x; neg[h]".idb.reload[]"; neg[h][]; hclose h}; .rdb.idb; {.log.warn["IDB signal failed: ",x]}]
    };

// @desc Periodic flush — move rows older than the cutoff to disk as a fresh int-partition
.rdb.flush:{[]
    if[NO_PERSIST; :()];
    cutoff:"n"$.z.p - .rdb.flushIntv * 0D00:01;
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
        .rdb.setWatermark[cutoff];
        .rdb.sigIDB[];
        if[not null TP_H; (neg TP_H)(`.u.broadcastWatermark; cutoff); (neg TP_H)[]];
        .log.info[("Intraday flush complete | int-partition=%d | cutoff=%s"; idx; string cutoff)]
        ];
    };

// @desc End of day: final flush, merge int-partitions into the HDB date partition, clean up,
// signal the registered HDBs and the IDB to reload.
//
// @param x       {date}      Partition date to write under
.rdb.eod:{[x]
    t:.rdb.persistedTables[];
    if[NO_PERSIST; .log.warn["-noPersist: discarding today's rows without writedown"]; @[`.;t;0#]; @[;`sym;`g#] each t; :()];
    .log.info["Running EOD (final flush + merge of int-partitions)"];
    idx:count key .rdb.tmp;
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
    @[{system "rm -f ",1_string .rdb.watermarkFile};(::);{[e]}];
    // Reload every registered HDB, then the IDB (staging is gone, so it loads empty)
    .rdb.reloadHdbs[];
    .rdb.sigIDB[];
    @[;`sym;`g#] each t;
    .log.info["EOD complete — int-partitions merged into the HDB date partition"];
    };

// After every replay drop everything already persisted so the next flush only writes new rows
.rdb.hooks.afterReplay[`watermark]:{[] .rdb.applyWatermark[]};

// Flush on the housekeeping timer, which runs every flushIntv minutes in this role
.timer.funcs[`rdbFlush]:{[] .rdb.flush[]};
system"t ",string `long$.rdb.flushIntv * 60000;

.log.info[("Writedown role | flush every [%d] min | staging=[%s] | IDB=[%s]"; .rdb.flushIntv; string .rdb.tmp; string .rdb.idb)];

.metrics.collectors[`rdbWritedown]:{[]
    raze (
        .metrics.g[`rdb_flush_interval_minutes; "Configured -flushIntvMin.";.rdb.flushIntv];
        .metrics.g[`rdb_int_partitions;        "Int-partitions in the staging dir today.";count key .rdb.tmp];
        .metrics.g[`rdb_watermark_seconds;     "Flush watermark as seconds since midnight; null before the first flush.";`float$(.rdb.readWatermark[]) % 1000000000]
    )
 };
