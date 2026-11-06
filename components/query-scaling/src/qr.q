// @kind script
// @name components/query-scaling/src/qr.q
// @fileoverview The query router. Workers (QPs) register with it (.qr.register), each with the
// capabilities its HDB reports; the gateway sends it every request asynchronously (.qr.dispatch). It
// hands each request to an idle worker that can serve the target, round-robin, queues it when every
// such worker is busy, up to MAX_QUEUE_DEPTH, and rejects it when none can serve it. A worker reports
// completion (.qr.complete), which hands it the next queued request; a request whose worker goes away
// is queued again. A component says which capabilities a target needs in .qr.targetRequires. Extension
// files load after the definitions and before the timer starts.
// @capability router accepts requests from the gateway and dispatches each to one registered worker
// that can serve its target, queueing or rejecting it when none is free
// @env RA_HOME the repo root, where the script finds core/utils/main.q
// @env RA_CORE the core's directory, when it is not $RA_HOME/core
// @env MAX_QUEUE_DEPTH the requests the router queues when every worker is busy
// @see .qr.dispatch
// @see components/query-scaling/README.md

.ra.i.core:$[count c:getenv`RA_CORE; c; $[count h:getenv`RA_HOME; h; first system"pwd"],"/core"];
system"l ",.ra.i.core,"/utils/main.q";

.log.info["Initializing QR"];

// @desc Worker registry — keyed by IPC handle. caps: capability names the worker's HDB reports true.
WORKERS:([handle:`int$()] port:`int$(); procName:`$(); rdbPort:`int$(); hdbPort:`int$(); caps:(); alive:`boolean$(); inflight:`int$());

// @desc FIFO request queue — holds requests when every eligible worker is busy
QUEUE:([] reqID:`guid$(); gwHandle:`int$(); query:(); target:`$(); ts:`timestamp$());

// @desc Requests a worker is executing, so a request whose worker goes away (scaled down, or
// died) goes back on the queue instead of waiting out the GW's timeout. A query is kept enlisted, so
// a first char-atom query ("1") can't make the column a char vector that refuses a parse tree (QUEUE too).
INFLIGHT:([reqID:`guid$()] worker:`int$(); gwHandle:`int$(); query:(); target:`$(); ts:`timestamp$());

// @desc Max concurrent requests per worker. 1 = strict FIFO (no TCP-buffer queuing on the worker)
MAX_PER_WORKER:1;

// @desc Max queue depth before rejecting new requests (backpressure)
MAX_QUEUE_DEPTH:100^"J"$getenv`MAX_QUEUE_DEPTH;
.log.info[("Max queue depth set to [%s]";string MAX_QUEUE_DEPTH)];

.qr.rrIdx:0;

// @kind data
// @name .qr.targetRequires
// @category extension-point
// @fileoverview The capabilities a worker must have to serve a target, target -> capability names
// (`searchVec -> `vectorCapable, say). A component adds its targets; a target with no entry goes to
// any worker.
.qr.targetRequires:(`symbol$())!();

// @desc May a worker with capabilities `caps` serve `target`?
.qr.canServe:{[target;caps]
    req:$[target in key .qr.targetRequires; (),.qr.targetRequires target; `symbol$()];
    all req in (),caps
 };

// @desc Registration — called async by a QP on connect and whenever its capabilities change.
// The in-flight count survives a RE-registration only when the existing row is alive: a
// relaunched worker that reuses a dead worker's handle number starts at 0, so no phantom
// in-flight request halves its capacity.
.qr.register:{[cfg]
    caps:$[`caps in key cfg; (),cfg`caps; `symbol$()];
    inf:0i;
    if[.z.w in exec handle from WORKERS; if[WORKERS[.z.w;`alive]; inf:WORKERS[.z.w;`inflight]]];
    `WORKERS upsert (.z.w; `int$cfg`port; cfg`procName; `int$cfg`rdbPort; `int$cfg`hdbPort; caps; 1b; inf);
    .log.info[("QP registered: %s on port %d (caps: %s)"; string cfg`procName; `long$cfg`port; $[count caps; " " sv string caps; "none"])];
    neg[.z.w] (`.qp.ack; caps); neg[.z.w][];          / the QP's readiness: it is routable
    .qr.i.drain[];
 };

// @desc Send one request to worker w and track it until the worker completes it
.qr.i.send:{[w;reqID;gwH;query;target;ts]
    WORKERS[w;`inflight]:WORKERS[w;`inflight]+1;
    `INFLIGHT upsert (reqID; w; gwH; enlist query; target; ts);
    .log.info[("Dispatching reqID [%s] to worker [%s]";string reqID;string WORKERS[w;`procName])];
    neg[w] (`.qp.execute; reqID; query; target);
 };

// @desc Hand queued requests, oldest first, to idle eligible workers; the rest stay queued
.qr.i.drain:{[]
    k:0;
    while[k<count QUEUE;
        r:QUEUE k; w:.qr.selectWorker r`target;
        $[(w~(::)) or null w; k+:1;
          [delete from `QUEUE where i=k;
           .log.info[("Dequeuing reqID [%s], remaining queue: %d";string r`reqID;count QUEUE)];
           .qr.i.send[w; r`reqID; r`gwHandle; first r`query; r`target; r`ts]]]];
 };

// @desc Select an idle eligible worker via round-robin. (::) = none eligible, 0N = all busy.
.qr.selectWorker:{[target]
    cand:select handle, caps from WORKERS where alive;
    if[0=count cand; :(::)];
    aliveH:exec handle from cand where .qr.canServe[target] each caps;
    if[0=count aliveH; :(::)];
    n:count aliveH;
    idx:.qr.rrIdx mod n;
    i:0;
    while[i < n;
        h:aliveH (idx + i) mod n;
        if[MAX_PER_WORKER > WORKERS[h;`inflight];
            .qr.rrIdx:((idx + i) mod n) + 1;
            :h
        ];
        i+:1;
    ];
    0N
 };

// @desc Dispatch to the next available worker, or queue if all busy. Called async by the GW
// (.z.w is the GW handle); the result goes back to that GW through .kxgw.callback.
.qr.dispatch:{[reqID;query;target]
    w:.qr.selectWorker[target];
    if[w~(::);
        msg:$[target in key .qr.targetRequires;
            "No QP workers available for target ",string[target]," (requires ",(" " sv string (),.qr.targetRequires target),")";
            "No available QP workers"];
        .log.warn[(msg,": reqID ",string reqID)];
        neg[.z.w] (`.kxgw.callback; reqID; `error`msg!(msg;""));
        :()
    ];
    if[null w;
        if[MAX_QUEUE_DEPTH <= count QUEUE;
            .log.warn[("Queue full (%d), rejecting reqID [%s]";count QUEUE;string reqID)];
            neg[.z.w] (`.kxgw.callback; reqID; `error`msg!("Server busy, queue full";""));
            :()
        ];
        `QUEUE insert (reqID; .z.w; enlist query; target; .z.P);
        .log.info[("Queued reqID [%s], queue depth: %d";string reqID;count QUEUE)];
        :()
    ];
    .qr.i.send[w; reqID; .z.w; query; target; .z.P];
 };

// @desc Completion — called async by a QP after a request. Decrements in-flight and hands the
// oldest queued request an idle eligible worker can serve to it.
.qr.complete:{[rid]
    if[not .z.w in exec handle from WORKERS;
        .log.warn[("Complete from unknown handle [%s]";string .z.w)];
        :()
    ];
    WORKERS[.z.w;`inflight]:0i|WORKERS[.z.w;`inflight]-1;
    delete from `INFLIGHT where reqID=rid;
    .qr.i.drain[];
 };

// @desc Safety net — when the queue is empty, no worker can legitimately have work in flight
// for long; reset stale counts (either sign) so a worker is never stuck busy or unbounded.
.timer.funcs[`qrInflightReset]:{[]
    stuck:select from WORKERS where alive, inflight <> 0;
    if[(count stuck) and 0=count QUEUE;
        .log.warn[("Resetting %d worker(s) with stale inflight counts";count stuck)];
        update inflight:0i from `WORKERS where alive, inflight <> 0;
    ];
 };

// @desc Remove timed-out or cancelled requests from the queue (called async by the GW)
.qr.dequeue:{[reqIDs]
    n:count QUEUE;
    QUEUE::delete from QUEUE where reqID in reqIDs;
    INFLIGHT::delete from INFLIGHT where reqID in reqIDs;
    removed:n - count QUEUE;
    if[removed > 0; .log.info[("Dequeued %d timed-out/cancelled request(s), remaining queue: %d";removed;count QUEUE)]];
 };

// @desc Worker summary for readiness probes: alive workers and their capabilities
.qr.workers:{[] select procName, caps, inflight from WORKERS where alive};

// @desc Liveness — a closing worker is dead and has nothing in flight. What it was executing
// goes back to the front of the queue, for another worker.
.hooks.pc[`qrWorkers]:{[h]
    if[h in exec handle from WORKERS;
        .log.warn[("Lost connection to QP: %s";string WORKERS[h;`procName])];
        WORKERS[h;`alive]:0b;
        WORKERS[h;`inflight]:0i;
        lost:select from INFLIGHT where worker=h;
        if[count lost;
            .log.warn[("Re-queueing %d request(s) the lost worker was executing";count lost)];
            delete from `INFLIGHT where worker=h;
            QUEUE::(select reqID, gwHandle, query, target, ts from 0!lost),QUEUE;
            .qr.i.drain[]];
    ];
 };

// @desc Async message handler — evaluate incoming messages with error trapping
.z.ps:{[x] @[value; x; {[e;m] .log.error[("Async error: [%s] on message: %s";e;.Q.s1 m)]}[;x]]};

.timer.funcs[`gc]:{[] .Q.gc[]};

// ── Extension point ──────────────────────────────────────────────────────
.ra.extend[];

if[not system"t"; system"t 60000"];

.log.info[("QR successfully initialized on port [%s]";`long$first system"p")];

// ── Metrics ──────────────────────────────────────────────────────────────
.metrics.collectors[`qr]:{[]
    aliveW:select from WORKERS where alive;
    perWorkerLbl:{enlist[`worker]!enlist string x} each exec procName from WORKERS;
    oldestQ:$[0=count QUEUE; 0Nf; `float$(.z.p - min exec ts from QUEUE) % 1000000000];
    raze (
        .metrics.g[`qr_workers;         "Registered QP workers.";count WORKERS];
        .metrics.g[`qr_workers_alive;   "QP workers currently alive.";count aliveW];
        .metrics.g[`qr_queue_depth;     "Requests currently queued (all workers busy).";count QUEUE];
        .metrics.g[`qr_queue_max_depth; "Configured MAX_QUEUE_DEPTH.";MAX_QUEUE_DEPTH];
        .metrics.g[`qr_queue_oldest_age_seconds; "Age of the oldest queued request, seconds; null when the queue is empty.";oldestQ];
        $[0=count WORKERS; 0#.metrics.i.schema;
            raze .metrics.gl[`qr_worker_inflight;"Per-worker inflight request count."]'[perWorkerLbl; exec inflight from WORKERS]];
        $[0=count WORKERS; 0#.metrics.i.schema;
            raze .metrics.gl[`qr_worker_alive;"Per-worker alive flag."]'[perWorkerLbl; exec alive from WORKERS]]
    )
 };
