// core/utils/metrics.q - Prometheus metrics, liveness and readiness over each process's EXISTING port.
//
// A q process serves q-IPC (.z.pg/.z.ps) and HTTP GET (.z.ph) on the SAME
// socket, so this adds no listener, no extra Service port and — the actual
// point — no probe that has to spawn q. A kubelet exec probe shelling out to
// `q -c ... hopen` pays licence checkout plus interpreter startup on every
// tick, several times a minute, in every pod; an httpGet against the port the
// process is already listening on costs one GET.
//
// Routes (GET only; anything else falls through to the previous .z.ph):
//   /metrics  Prometheus text exposition, text/plain: the collectors below run, then prom serves
//   /health   liveness  — 200 whenever the interpreter answers at all
//   /ready    readiness — 200 when .metrics.ready[] is true, else 503
//
// The exposition is the `prom` module's (KxSystems/prometheus-kdb-exporter 2.x). This file keeps the
// routes, the collector registry and the builders, and hands every sample to prom; prom also brings
// the process metrics (memory_*, kdb_handles_total, kdb_syms_*, process_start_time_seconds, kdb_info)
// and the request metrics of the handlers it wraps (kdb_sync_*, kdb_ipc_*, kdb_ts_*). prom's own .z.ph
// is not used: this router runs the collectors itself, then returns prom's exposition.
//
// Opt-in via METRICS_ENABLED=1. Unset ⇒ prom is not loaded, nothing here installs .z.ph and no
// collector runs, so bare-metal and compose behaviour is byte-for-byte unchanged. Enabled without prom
// on the module path, the process still starts and serves /health and /ready; /metrics answers 503 and
// the log says why. Loaded by core/utils/main.q, which means it loads BEFORE a process has
// defined its own tables — so only the generic collectors register here. Each
// process adds its own at the foot of its script via `.metrics.collectors[...]`
// (see the block at the end of gw.q for the pattern) and, if it needs a
// non-trivial readiness condition, overrides .metrics.ready.
//
// A collector returns sample rows built with .metrics.g / .gl (gauges) and .c / .cl (counters):
//   - a gauge is set to the reported value on every scrape, and a gauge series a collector stops
//     reporting (a peer that went away, a null value) is gone from the next scrape, as before;
//   - a counter reports the running total the process already keeps. prom counters only increase, so
//     each scrape adds the change since the last one; a total that falls (a reset, the TP's counts at
//     end of day) adds the new total. The served value is then a true Prometheus counter: rate() and
//     increase() read it correctly across resets.
//
// WHY READINESS IS DELIBERATELY SHALLOW: a k8s readinessProbe removes the pod
// from its Service endpoints. QP and GW dial QR *through* its Service, and QPs
// are what make a worker vectorCapable — so gating QR's readiness on "search is
// routable" deadlocks the stack (QR unready → no endpoints → QP cannot register
// → no capable worker → QR never ready). Index/search state is therefore
// exported as a METRIC to alert on, never as a readiness gate. Only override
// .metrics.ready with a condition that cannot depend on a peer reaching you.
//
// @env METRICS_ENABLED 1 serves /metrics, /health and /ready on the process's port (needs the prom module)
// @env METRICS_PREFIX prefix of every metric the collectors report (default kdb_tick_); prom's own names have none

.metrics.i.envJ:{[k;d] v:getenv k; $[0=count v; d; "J"$v]};

// Env booleans are parsed, never matched: getenv returns a char VECTOR, so
// `"1"~getenv`X` compares an atom to a vector and is ALWAYS 0b. That exact bug
// silently disabled the cuVS gate in hdb.q — see its CUVS_ENABLED comment.
.metrics.enabled:1=.metrics.i.envJ[`METRICS_ENABLED; 0];

// Metric-name prefix. Prometheus convention is one prefix per subsystem; every
// name a collector reports is registered without it and gets it when it is handed to prom.
.metrics.prefix:$[0<count getenv`METRICS_PREFIX; getenv`METRICS_PREFIX; "kdb_tick_"];

// Labels stamped onto every sample. `proc` is not redundant with the scrape
// target's own `instance` label: procName carries the triplet ordinal (HDB_0 vs
// HDB_1), which is the dimension almost every query here groups by, and it
// survives a pod IP change.
.metrics.constLabels:enlist[`proc]!enlist $[`procName in key CLI_ARGS; first CLI_ARGS`procName; "unknown"];

// Registry: name → nullary function returning a metric table (see .metrics.g).
// A collector that signals is caught and skipped, so one broken collector
// degrades its own metrics instead of 500-ing the whole scrape.
.metrics.collectors:()!();

// Readiness predicate. Default is "the interpreter answered", i.e. identical to
// liveness — read the header note before making it anything else.
.metrics.ready:{[] 1b};

.metrics.i.start:.z.p;

// ── Sample construction ──────────────────────────────────────────────────────
// Column names are deliberately m-prefixed: `name`, `type`, `value` and `help`
// are all q reserved words, and a column that shadows one turns every qsql
// clause touching it into a coin flip.
.metrics.i.schema:([] mname:`$(); mtype:`$(); mhelp:(); mlabels:(); mval:());

.metrics.i.rec:{[nm;ty;hlp;lbl;v]
    enlist `mname`mtype`mhelp`mlabels`mval!(nm;ty;hlp;lbl;v)
 };

// Each returns a ONE-ROW table so a collector can build its result with `raze`
// over a list, and per-row metrics with `raze f'[labels;values]`.
.metrics.g :{[nm;hlp;v]     .metrics.i.rec[nm;`gauge;   hlp; ()!(); v]};   / gauge
.metrics.gl:{[nm;hlp;lbl;v] .metrics.i.rec[nm;`gauge;   hlp; lbl;   v]};   / gauge + labels
.metrics.c :{[nm;hlp;v]     .metrics.i.rec[nm;`counter; hlp; ()!(); v]};   / counter (a running total)
.metrics.cl:{[nm;hlp;lbl;v] .metrics.i.rec[nm;`counter; hlp; lbl;   v]};   / counter + labels

// ── Text that goes into the exposition ───────────────────────────────────────
// prom writes label values and HELP text as it is given them, so they are escaped here.
// Escape order matters: the backslash rule must run FIRST or it re-escapes the
// backslashes the later rules just introduced.
.metrics.i.esc:{[x]
    s:$[10h=abs type x; (),x; -11h=type x; string x; 11h=type x; " " sv string x; .Q.s1 x];
    ssr/[s; ("\\"; "\""; "\n"); ("\\\\"; "\\\""; "\\n")]
 };

// HELP is single-line and unquoted, so only backslash and newline need care.
.metrics.i.escHelp:{[x]
    s:$[10h=abs type x; (),x; -11h=type x; string x; .Q.s1 x];
    ssr/[s; ("\\"; "\n"); ("\\\\"; "\\n")]
 };

// A sample is served only when it is a finite number. A null is dropped rather than served as a
// misleading 0: Prometheus has no "unknown", and an absent series is the honest encoding — `absent()`
// in a rule can alert on it, whereas a fabricated 0 cannot be told from a real zero. A non-atom, a
// non-number or an infinity is a malformed sample and is dropped the same way.
.metrics.i.isnull:{[x] $[not (type x) in -1 -4 -5 -6 -7 -8 -9h; 1b; null x; 1b; (type x) in -8 -9h; 0w=abs `float$x; 0b]};

// the value as prom stores it: whole numbers (booleans included) as longs, the rest as floats
.metrics.i.num:{[x] $[(type x) in -8 -9h; `float$x; `long$x]};

// Collector-supplied labels win over the const ones, so a collector can
// override `proc` when it reports on a PEER rather than on itself (QR does).
// prom takes labels as a dictionary of symbols, or ` for none.
.metrics.i.lbl:{[d]
    m:.metrics.constLabels, $[99h=type d; d; ()!()];
    $[0=count m; `; (key m)!`$.metrics.i.esc each value m]
 };

.metrics.i.safe:{[f]
    r:@[f; ::; {[e] .log.warn["metrics: collector failed: ",e]; 0#.metrics.i.schema}];
    $[98h=type r; r; 0#.metrics.i.schema]
 };

// ── prom ─────────────────────────────────────────────────────────────────────
// Bound by .metrics.i.loadProm when metrics are enabled; .metrics.i.promOk says whether it loaded.
.metrics.i.promOk:0b;

// Request-duration buckets in seconds, for in-memory queries that mostly finish in under a
// millisecond (prom's defaults, .25 to 10 seconds, suit slow HTTP requests). PROM_REQUEST_BUCKETS wins.
.metrics.i.buckets:.0001 .0005 .001 .005 .01 .05 .1 .5 1 5;

// The handlers prom wraps for its request metrics. Never .z.ps: it is the tickerplant's and the RDB's
// ingest path, and a wrapper there taxes every update message.
.metrics.i.handlers:`po`pc`pg`ts;

// prom installs its own .z.ph when it loads; the routes here own .z.ph, so the previous one is put back.
// Its request summaries sort their window on every scrape and cost each request an observation, and
// nothing here reads them: a small window (prom reads CACHELENGTH at load), and none at all where
// prom can leave them out. A caller who sets either variable keeps their choice.
.metrics.i.loadProm:{[]
    if[0=count getenv`CACHELENGTH; `CACHELENGTH setenv "1000"];
    hadPh:`ph in key `.z;
    if[hadPh; ph0:.z.ph];
    ok:@[{.prom:use`prom; 1b}; ::; {[e] .log.error["metrics: the prom module did not load (",e,"), so /metrics answers 503; put prom on the module path (QPATH or QHOME/mod)"]; 0b}];
    $[hadPh; .z.ph:ph0; `ph in key `.z; system"x .z.ph"; ::];
    if[not ok; :0b];
    if[0=count getenv`PROM_REQUEST_BUCKETS;
        @[.prom.setRequestBuckets; .metrics.i.buckets; {[e] .log.warn["metrics: request buckets not set: ",e]}]];
    if[(`setRequestSummaries in key .prom) and 0=count getenv`PROM_REQUEST_SUMMARIES;
        @[.prom.setRequestSummaries; 0b; {[e] .log.warn["metrics: request summaries left on: ",e]}]];
    @[.prom.enableInstHdlr; .metrics.i.handlers; {[e] .log.warn["metrics: prom's request metrics not enabled: ",e]}];
    1b
 };

// The collectors' samples, handed to prom. The state kept between scrapes:
.metrics.i.gauges:`symbol$();         / gauges created on the last scrape, recreated on this one
.metrics.i.counters:`symbol$();       / counters created so far (prom keeps them for the process's life)
.metrics.i.last:(`$())!`float$();     / counter series → the running total seen on the last scrape

// One metric name's samples. A metric's label keys are fixed when prom creates it, so a collector
// must report one name with one set of label keys; a name that breaks that is skipped and logged.
.metrics.i.publish1:{[t;nm]
    s:select from t where mname=nm;
    full:`$.metrics.prefix, string nm;
    ty:first s`mtype;
    lbls:.metrics.i.lbl each s`mlabels;
    lk:$[99h=type first lbls; key first lbls; `symbol$()];
    if[(ty=`gauge) or not full in .metrics.i.counters;
        .prom.create $[count lk;
            `name`mtype`help`labels!(full; ty; .metrics.i.escHelp first s`mhelp; lk);
            `name`mtype`help`init!(full; ty; .metrics.i.escHelp first s`mhelp; `)];
        $[ty=`gauge; .metrics.i.gauges,:full; .metrics.i.counters,:full]];
    vals:.metrics.i.num each s`mval;
    $[ty=`gauge; .prom.setv[full]'[vals; lbls]; .metrics.i.count1[full]'[lbls; vals]];
 };

// A counter series: add the change in the running total since the last scrape. The series is created
// on its first scrape, so a total still at zero is served as 0 rather than missing. prom refuses an
// increment of 0.
.metrics.i.count1:{[full;l;v]
    k:`$(string full), .Q.s1 l;
    p:.metrics.i.last k;
    d:$[null p; v; v<p; v; v-p];
    .metrics.i.last[k]:`float$v;
    if[null p; @[.prom.init[full]; l; ::]];
    if[d>0; .prom.incr[full; d; l]];
 };

.metrics.i.publish:{[t]
    if[not 98h=type t; t:0#.metrics.i.schema];
    t:select from t where not .metrics.i.isnull each mval;
    .prom.del each .metrics.i.gauges;
    .metrics.i.gauges:`symbol$();
    {[t;nm] @[.metrics.i.publish1[t]; nm; {[nm;e] .log.warn["metrics: ",string[nm]," not published: ",e]}[nm]]}[t] each distinct t`mname;
 };

// prom sets its memory gauges from .Q.w[] in its own .z.ph, which is not used here, so the scrape sets
// them (the same names, in the same order as .Q.w[] returns them), and the open-handle count with them.
// As longs: prom writes a float with q's default precision, seven significant digits, which would
// round a heap of 67108864 bytes to 6.710886e+07.
.metrics.i.memNames:`memory_usage_bytes`memory_heap_bytes`memory_heap_peak_bytes`memory_heap_limit_bytes`memory_mapped_bytes`memory_physical_bytes`kdb_syms_total`kdb_syms_memory_bytes;
.metrics.i.processMem:{[]
    @[{.prom.setv[;;`]'[.metrics.i.memNames; "j"$value .Q.w[]]; .prom.setv[`kdb_handles_total; count .z.W; `]}; ::;
        {[e] .log.warn["metrics: prom's process metrics not set: ",e]}];
 };

// The exposition: every collector's samples into prom, then prom's text, which ends with a newline.
.metrics.render:{[]
    if[not .metrics.i.promOk; :""];
    .metrics.i.publish raze .metrics.i.safe each value .metrics.collectors;
    .metrics.i.processMem[];
    .prom.serve[]
 };

// ── Generic collectors (every process) ───────────────────────────────────────
// Memory, symbols and handles are prom's (memory_*, kdb_syms_*, kdb_handles_total). These are what
// prom has no generic equivalent of; the Stack Visualizer matches `<prefix>up`.
.metrics.collectors[`process]:{[]
    raze (
        .metrics.g[`up;              "1 while this process is serving.";                            1];
        .metrics.g[`uptime_seconds;  "Seconds since process start.";                                `long$(.z.p - .metrics.i.start) % 1000000000];
        .metrics.g[`start_time_seconds; "Process start time, unix epoch seconds.";                  `long$(.metrics.i.start - 1970.01.01D00:00:00.000000000) % 1000000000];
        .metrics.g[`timer_funcs;     "Functions registered in .timer.funcs.";                       count key .timer.funcs];
        .metrics.g[`timer_interval_ms; "Timer period from \\t, 0 if the timer is off.";             `long$first system"t"];
        .metrics.gl[`build_info;     "Always 1; carries version labels.";
                    `qversion`qrelease!(string .z.K; string .z.k);                                  1]
    )
 };

// ── HTTP surface ─────────────────────────────────────────────────────────────
// Rank 1 (implicit x) to match the .z.ph contract without naming the request.
.metrics.i.notFound:{.h.hn["404 Not Found"; `txt; "not found\n"]};
.metrics.i.prev:.metrics.i.notFound;

// Match rather than cast: a ready predicate that returns a non-boolean (or
// signals) must read as NOT ready, never as truthy.
.metrics.i.isReady:{[] 1b~@[.metrics.ready; ::; {[e] .log.warn["metrics: ready check failed: ",e]; 0b}]};

// /metrics: 503 when prom is not loaded, 500 (and a warning) if serving fails, else the exposition
.metrics.i.metrics:{[]
    if[not .metrics.i.promOk; :.h.hn["503 Service Unavailable"; `txt; "metrics unavailable: the prom module is not loaded\n"]];
    r:@[{(1b; .metrics.render[])}; ::; {[e] .log.warn["metrics: scrape failed: ",e]; (0b; e)}];
    $[first r; .h.hn["200 OK"; `txt; last r]; .h.hn["500 Internal Server Error"; `txt; "scrape failed\n"]]
 };

.metrics.i.ph:{[x]
    // x is (request; header-dict). q strips the leading "/" before handing it
    // over, so "/metrics?verbose=1" arrives as "metrics?verbose=1" and "/" as "".
    u:$[0h=type x; first x; x];
    p:`$first "?" vs $[10h=abs type u; (),u; string u];
    $[p~`metrics; .metrics.i.metrics[];
      p~`health;  .h.hn["200 OK";                    `txt; "ok\n"];
      p~`ready;   $[.metrics.i.isReady[];
                      .h.hn["200 OK";               `txt; "ready\n"];
                      .h.hn["503 Service Unavailable"; `txt; "not ready\n"]];
      // Not ours — hand back to whatever owned .z.ph before us (kx.rest in
      // REST_GW, q's own landing page elsewhere).
      .metrics.i.prev x]
 };

// Idempotent. REST_GW must call this a SECOND time after .rest.register,
// because .rest.init replaces .z.ph wholesale; the identity guard is what makes
// that safe — without it the re-install would capture our own handler as `prev`
// and recurse until the stack blew.
.metrics.install:{[]
    if[not .metrics.enabled; :0b];
    if[not .z.ph~.metrics.i.ph;
        .metrics.i.prev:$[`ph in key `.z; .z.ph; .metrics.i.notFound]];
    .z.ph:.metrics.i.ph;
    1b
 };

if[.metrics.enabled;
    .metrics.i.promOk:.metrics.i.loadProm[];
    .metrics.install[];
    .log.info[("Metrics enabled on the process port at /metrics, /health, /ready (prefix %s, prom %s)"; .metrics.prefix; $[.metrics.i.promOk; "loaded"; "MISSING"])];
 ];
