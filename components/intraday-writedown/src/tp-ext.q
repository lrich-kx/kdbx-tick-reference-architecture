// @kind extension
// @name components/intraday-writedown/src/tp-ext.q
// @fileoverview Adds a watermark relay to the tickerplant. A subscriber registers for it with
// .u.regShed; .u.broadcastWatermark sends a flush watermark to every registered subscriber on the same
// ordered connection as upd, so a subscriber has every row below the watermark before it is told to
// drop them.
// @see .u.broadcastWatermark

// @desc Handles of subscribers that want shed signals (the chained RDBs); cleaned on disconnect
.u.shedSubs:`int$();

// @desc Register the calling subscriber (.z.w) as a shed target — idempotent across reconnects
.u.regShed:{[] .u.shedSubs:distinct .u.shedSubs,.z.w; `ok};

// @desc Relay a flush watermark to every registered query RDB (they drop rows where time < w)
//
// @param w       {timespan}  Flush cutoff
.u.broadcastWatermark:{[w] .u.broadcast[`.rdb.shedTo; enlist w; .u.shedSubs]};

.hooks.pc[`uShedSubs]:{[h] .u.shedSubs:.u.shedSubs except h};

.metrics.collectors[`tpShed]:{[] .metrics.g[`tp_shed_subscribers; "Chained RDBs registered for watermark relay.";count .u.shedSubs]};
