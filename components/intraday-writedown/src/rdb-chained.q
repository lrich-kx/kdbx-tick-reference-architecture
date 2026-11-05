// @kind extension
// @name components/intraday-writedown/src/rdb-chained.q
// @fileoverview Adds the chained role (-role chained) to the RDB: it holds only the rows the writedown
// RDB has not flushed yet, so the rdb and idb tiers never overlap. When the tickerplant relays a flush
// watermark (.rdb.shedTo), it drops the rows older than it; on its timer and after each replay it
// rereads the watermark file, in case a relay was missed. It writes nothing to disk: end of day
// clears memory.
// @param -idbDir {string} the staging directory, which holds the watermark file
// @see .rdb.shedTo

if[not .rdb.role=`chained; .ra.fatal["rdb-chained.q requires -role chained (got ",string[.rdb.role],")"]];
if[not `idbDir in key CLI_ARGS; .ra.fatal["rdb-chained.q requires -idbDir"]];

MAIN_FLAG:0b;

.rdb.watermarkFile:hsym `$(first CLI_ARGS[`idbDir]),"/.watermark";
.rdb.persistedTables:{[] .catalog.persisted[] inter tables`.};
.rdb.readWatermark:{[] @[get; .rdb.watermarkFile; 0Nn]};

// @desc Drop rows older than `w` from every persisted table (in-memory shed, no disk I/O)
.rdb.shedBelow:{[w]
    if[null w; :()];
    {[w;tbl]
        n:sum (value tbl)[`time]<w;
        if[n; @[`.;tbl;n _]; @[tbl;`sym;`g#]]
        }[w] each .rdb.persistedTables[];
    };

// @desc Push entry point — the TP relays the writedown RDB's post-flush watermark here
.rdb.shedTo:{[w] .rdb.shedBelow w};

// @desc Re-derive the shed boundary from the watermark file and apply it
.rdb.applyWatermark:{[] .rdb.shedBelow .rdb.readWatermark[]};

// @desc End of day — clear memory only; the writedown RDB owns durability
.rdb.eod:{[x]
    .log.info["EOD (chained): clearing memory — writedown is owned by the writedown RDB"];
    t:.rdb.persistedTables[];
    @[`.;t;0#];
    @[;`sym;`g#] each t;
    };

// After every connect + replay: register for watermark relays, then shed what is already on disk
.rdb.hooks.afterReplay[`shed]:{[]
    @[{TP_H ".u.regShed[]"}; ::; {.log.warn["Could not register as a shed target with the TP: ",x]}];
    .rdb.applyWatermark[];
    };

// Backstop: re-apply the watermark on each housekeeping tick
.timer.funcs[`rdbShed]:{[] .rdb.applyWatermark[]};

.log.info["Chained (query) role | sheds to the writedown watermark at ",string .rdb.watermarkFile];
