// @kind script
// @name core/src/fh.q
// @fileoverview The feedhandler. It connects to the tickerplant and, on every timer tick, runs each
// publisher in the .fh.upsert namespace, under protected evaluation so that one failing publisher stops
// neither the others nor the timer. The publishers come from the .q files in -fhDir: each is a niladic
// function that reads its source and publishes with neg[TP_H] (".u.upd"; `table; value flip rows).
// It exits when the tickerplant stays unreachable at start-up or no publisher is defined. Extension
// files load after the publishers and before the timer starts.
// @param -tpPort {long} the tickerplant's port, which it publishes to
// @needs tickerplant push
// @param [-tpHost] {string} the tickerplant's host; localhost when absent
// @param -fhDir {string} the directory of publisher files (.q)
// @param [-fhTimer] {long} the publish interval in milliseconds; 60000 when absent or unparseable
// @env RA_HOME the repo root, where the script finds core/utils/main.q
// @env RA_CORE the core's directory, when it is not $RA_HOME/core
// @see .fh.publishers
// @see samples/data/fh-analytics

.ra.i.core:$[count c:getenv`RA_CORE; c; $[count h:getenv`RA_HOME; h; first system"pwd"],"/core"];
system"l ",.ra.i.core,"/utils/main.q";

.log.info["Initializing FH"];

// @desc Tickerplant handle — null until connected; re-dialled on the next tick after a loss
TP_H:0N;
.fh.tpTarget:.tls.dial[.cli.host`tpHost; first CLI_ARGS[`tpPort]];

// @desc Open a TP connection with exponential backoff + jitter, fatal-exiting after `maxRetries`
.fh.connectTPWithRetry:{[maxRetries]
    i:0;
    h:0N;
    while[(i < maxRetries) and null h;
        h:@[hopen; .fh.tpTarget; {.log.warn[x]; 0N}];
        if[null h;
            delay:(0.1 * 2 xexp i) + 0.1 * first 1?1f;
            .log.warn[("TP connect attempt %d/%d failed, retrying in %s ms";i+1;maxRetries;string`long$1000*delay)];
            system"sleep ",string delay;
        ];
        i+:1;
    ];
    if[null h; .ra.fatal["Failed to connect to TP after ",string[maxRetries]," attempts — exiting"]];
    h
    };

TP_H:.fh.connectTPWithRetry[10];
.log.info[("Connected to TP at port [%s]"; first CLI_ARGS[`tpPort])];

// @desc Clear a disconnected TP handle; the next feed tick retries the connection
.hooks.pc[`fhTp]:{[h] if[h~TP_H; TP_H::0N; .log.warn["Lost connection to TP"]]};

// Publishers: every .q file in -fhDir defines one or more .fh.upsert.* functions
.main.loadDir["FH publishers"; first CLI_ARGS[`fhDir]];

// @kind function
// @name .fh.publishers
// @fileoverview The publishers each timer tick runs: every function in .fh.upsert, which the files in
// -fhDir, or an extension, define as niladic functions, .fh.upsert.myFeed:{[] ...}.
// @returns {symbol[]} the publishers' names
.fh.publishers:{[] 1_key .fh.upsert};
if[0=count .fh.publishers[]; .ra.fatal["No .fh.upsert.* publishers defined by the files in ",first CLI_ARGS[`fhDir]]];
.log.info[("Publishers: %s"; .fh.publishers[])];

// @desc Timer dispatch — reconnect if needed, then run every publisher under protected
// evaluation so one failing publisher neither stops the others nor the timer.
.timer.funcs[`fhUpsert]:{[]
    if[null TP_H; TP_H::@[hopen; .fh.tpTarget; {0N}]; if[not null TP_H; .log.info["Reconnected to TP"]]];
    if[null TP_H; :()];
    {[f] .Q.trp[{[f] .fh.upsert[f] (::)}; f;
        {[f;e;bt] .log.error[("Publisher [%s] failed: %s"; string f; e)]; .log.debug["Backtrace:\n",.Q.sbt bt]}[f]]
     } each .fh.publishers[];
    };

// @desc Timer interval with a default and a warning, so an empty -fhTimer never READS the
// interval instead of setting it (which left the FH connected and publishing nothing).
.fh.i.timerMs:{[raw]
    d:"60000";
    if[0=count raw; .log.warn["No -fhTimer supplied — defaulting to ",d," ms"]; :d];
    s:$[10h=type raw; raw; first raw];
    if[(0=count s) or null "J"$s; .log.warn["Unparseable -fhTimer [",s,"] — defaulting to ",d," ms"]; :d];
    s
 };
.fh.timerMs:.fh.i.timerMs CLI_ARGS[`fhTimer];

// ── Extension point ──────────────────────────────────────────────────────
.ra.extend[];

system"t ",.fh.timerMs;
.log.info[("Timer interval set to every [%s] ms"; .fh.timerMs)];
.log.info["Successfully initialized FH"];

// ── Metrics ──────────────────────────────────────────────────────────────
.metrics.collectors[`fh]:{[]
    raze (
        .metrics.g[`fh_tp_connected;      "1 if TP_H is a live handle.";not null TP_H];
        .metrics.g[`fh_timer_interval_ms; "Configured -fhTimer publish interval, ms.";`long$"J"$.fh.timerMs];
        .metrics.g[`fh_publishers;        "Publishers registered in .fh.upsert.";count .fh.publishers[]]
    )
 };
