// @kind script
// @name core/src/gw.q
// @fileoverview The gateway. It routes queries from q-IPC and REST clients to the registered query
// tiers: rdb and hdb, and any a component registers. .kxgw.query[target;query] runs a query on one
// tier, or on every tier with `all, returning tier!result in registration order, and each tier its own
// query when the query is a tier!query dictionary. A tier with no live connection answers
// `error`msg!("No available <TIER>";""); errors are returned, never thrown, except to REST clients:
// .restgw.query signals them tagged (core/utils/rest.q), so the HTTP status says what went wrong (400
// validation, 503 no tier, 500 query failure). .kxgw.queryThen is the continuation form, for a
// handler that composes on a tier result without blocking the gateway under a deferring dispatch. A
// lost tier connection is retried every GW_RECONNECT_MS until every tier answers again. The files in
// -analyticsDir define the REST endpoints (.endpoints), whose handlers call .restgw.query. Extension
// files load after the REST bootstrap and before the timer starts.
// @param -rdbPort {long[]} the ports of the rdb tier
// @needs rdb
// @param [-rdbHost] {string[]} their hosts; localhost when absent
// @param -hdbPort {long[]} the ports of the hdb tier
// @needs hdb
// @param [-hdbHost] {string[]} their hosts; localhost when absent
// @param -analyticsDir {string} the directory of REST analytics files (.q); not read with -noRest 1
// @param [-noRest] {long} 1: no REST listener, when a REST adapter pool serves HTTP instead
// @env RA_HOME the repo root, where the script finds core/utils/main.q
// @env RA_CORE the core's directory, when it is not $RA_HOME/core
// @env GW_RECONNECT_MS the reconnect cadence while a tier is down, in milliseconds
// @capability gateway answers .kxgw.query[target;query] over q-IPC, and the REST endpoints over HTTP
// unless -noRest 1
// @see .kxgw.query
// @see .kxgw.queryThen
// @see samples/analytics/energy-analytics.q

.ra.i.core:$[count c:getenv`RA_CORE; c; $[count h:getenv`RA_HOME; h; first system"pwd"],"/core"];
system"l ",.ra.i.core,"/utils/main.q";

.log.info["Initializing GW"];

// @desc DB connection registry — one row per `(handle; proc; alive)` triple
CONNECTIONS:([handle:`int$()];proc:`$();alive:`boolean$());

// @desc Tier registry — insertion order is the order `all` reports
.kxgw.TIERS:([tier:`symbol$()] label:(); hosts:(); ports:());

// @desc Registered tier names
.kxgw.tiers:{[] exec tier from .kxgw.TIERS};

// @kind data
// @name .kxgw.targets
// @category extension-point
// @fileoverview The accepted targets: every tier and `all, and any a component adds (search, say).
.kxgw.targets:enlist `all;

// @kind data
// @name .kxgw.handlers
// @category extension-point
// @fileoverview Target handlers, target -> {[query] ...}, for targets that are not tiers. Two kinds.
// A GW-local target (.kxgw.addTarget) is implemented by its handler, which runs in the gateway under
// every dispatch strategy: status, metadata, a wrapper around a tier query. A routed target
// (.kxgw.addRoutedTarget) is placed by the router: its handler is the fallback for the synchronous
// dispatch, where no workers exist, and a dispatch-replacing component (query-scaling) sends it to its
// workers instead, where an executor must exist (.qp.handlers[target]); dual-mode's searchVec and
// searchTokens are routed. Both add the target to .kxgw.targets; .kxgw.routed lists the routed ones.
.kxgw.handlers:(`symbol$())!();
.kxgw.routed:`symbol$();

// @kind function
// @name .kxgw.addTarget
// @category extension-point
// @fileoverview Add a GW-local target, with the handler that answers it in the gateway.
// @param target {symbol} the target's name
// @param handler {fn} {[query] ...}, which answers it
.kxgw.addTarget:{[target;handler] .kxgw.handlers[target]:handler; .kxgw.targets:distinct .kxgw.targets,target};
// @kind function
// @name .kxgw.addRoutedTarget
// @category extension-point
// @fileoverview Add a routed target: the handler answers it under the synchronous dispatch, and a
// dispatch-replacing component sends it to its workers, where an executor must exist.
// @param target {symbol} the target's name
// @param handler {fn} {[query] ...}, the synchronous fallback
.kxgw.addRoutedTarget:{[target;handler] .kxgw.addTarget[target;handler]; .kxgw.routed:distinct .kxgw.routed,target};

// @kind function
// @name .kxgw.addEntryPoint
// @category extension-point
// @fileoverview Declare a GW function whose return value is the reply of the .kxgw.query or
// .kxgw.queryThen it ends in, so a deferring dispatch may suspend a client's direct call of it.
// @param name {symbol} the function's name (.api.query, say)
//
// Entry points: GW functions whose return value is exactly the reply of the .kxgw.query or
// .kxgw.queryThen call they end in. The core registers .kxgw.query, .kxgw.queryThen and
// .restgw.query (below); a component registers its own (query-api: .api.query .api.qsql
// .api.meta .api.compareWindows; dual-mode: .api.searchVec ...). A dispatch-replacing component
// may suspend a client's sync message (-30!) only when that message is a DIRECT CALL of an entry
// point — `(`.api.query; params)`, `".kxgw.query[`rdb;\"count t\"]"` — because then the dispatch
// result is the client's whole reply. Any other message (`1+.kxgw.query[...]`, a lambda that
// runs two queries) is evaluated with the synchronous strategy instead, so the client never
// gets the worker's raw result in place of its own value. Register only functions that never
// compose on the result; one that must compose uses .kxgw.queryThen.
.kxgw.entryPoints:`symbol$();
.kxgw.addEntryPoint:{[name] .kxgw.entryPoints:distinct .kxgw.entryPoints,name};

// @desc Attempt to connect to each host:port, registering successes in CONNECTIONS.
// Failures log a warning and are skipped; nothing is fatal so the GW can start ahead of DB processes.
//
// @param label   {string}    Label prefix for the entry's `proc` symbol (e.g. "RDB_")
// @param hosts   {string[]}  Hosts, parallel to ports
// @param ports   {string[]}  Ports
.kxgw.tryConnect:{[label;hosts;ports]
    {[label;i;host;port]
        h:@[hopen; .tls.dial[host;port]; {0N}];
        if[null h;
            .log.warn[("Cannot connect to ",label,(string i)," at ",host,":",port," - will retry on timer")];
            :()
        ];
        `CONNECTIONS upsert (h; `$label,string i; 1b);
     }[label] ./: flip (1+til count ports; hosts; ports);
    };

// @kind function
// @name .kxgw.addTier
// @category extension-point
// @fileoverview Register a query tier and connect to its processes.
// @param tier {symbol} the tier's name (`rdb, `hdb, `idb ...), which must be a catalog tier
// @param label {string} the CONNECTIONS proc prefix
// @param hosts {string[]} the hosts (empty: localhost for every port)
// @param ports {string[]} the ports
.kxgw.addTier:{[tier;label;hosts;ports]
    if[not tier in .catalog.tiers; .ra.fatal["GW tier [",string[tier],"] is not a catalog tier (.catalog.tiers: "," " sv string .catalog.tiers; ")"]];
    ports:(),ports;
    hosts:$[0=count hosts; count[ports]#enlist "localhost"; (),hosts];
    `.kxgw.TIERS upsert (tier; label; hosts; ports);
    .kxgw.targets:distinct .kxgw.targets,tier;
    .kxgw.tryConnect[label; hosts; ports];
    .log.info[("Registered tier [%s] -> %s"; string tier; ", " sv hosts,'":",'ports)];
 };

// @desc Mark the closed handle as not alive in CONNECTIONS and switch to the reconnect cadence
.hooks.pc[`gwConnections]:{[h]
    if[not h in exec handle from CONNECTIONS; :()];
    .log.warn[("Lost connection to DB process:\t %r"; CONNECTIONS[h])];
    CONNECTIONS[h;`alive]:0b;
    .kxgw.i.fastOn[]
    };

// @desc Return a random handle of an alive connection for `tier`, or 0N if none alive
// (the pattern is built outside the qsql: a top-level comma inside a where clause starts a
// new where phrase, so `proc like (x),"*"` would have made "*" its own, type-erroring, phrase)
.kxgw.get:{[tier] pat:(.kxgw.TIERS[tier;`label]),"*"; first exec 1?handle from CONNECTIONS where alive, proc like pat};

// @desc Evaluate `query` on one tier, trapping errors into an `error`msg dictionary
.kxgw.i.one:{[tier;query]
    h:.kxgw.get tier;
    if[null h; :`error`msg!("No available ",upper string tier;"")];
    @[h; query; {[tier;e] `error`msg!((upper string tier)," query failed";e)}[tier]]
 };

// @kind function
// @name .kxgw.dispatch
// @category extension-point
// @fileoverview The dispatch strategy. Synchronous: a registered handler (GW-local, or routed, whose
// handler is the implementation when there are no workers), else one tier, or `all over every
// registered tier. A query-routing component reassigns it (deferred sync through a router), and must
// keep running the GW-local handlers in the gateway itself.
// @param target {symbol} a registered tier, `all, or a component's target
// @param query {*} the query, or for `all a tier!query dictionary
// @returns {*} the result, or an `error`msg dictionary
.kxgw.dispatch:{[target;query]
    if[target in key .kxgw.handlers; :.kxgw.handlers[target] query];
    tiers:.kxgw.tiers[];
    if[target=`all;
        if[99h=type query;
            if[count bad:((),key query) except tiers; :`error`msg!("Unknown tier(s) in query dictionary: "," " sv string bad;"")];
            ks:tiers inter (),key query;
            :ks!.kxgw.i.one'[ks; query ks]];
        :tiers!.kxgw.i.one[;query] each tiers];
    .kxgw.i.one[target;query]
 };

// @kind function
// @name .kxgw.reply
// @category extension-point
// @fileoverview Every result passes through here once on its way to the client: the value of the outermost
// .kxgw.query or .kxgw.queryThen (a query nested in a handler or a continuation is not a reply), and under a
// deferring strategy the result or continuation value the client is resumed with (query-scaling's
// .kxgw.resume). The identity by default; a component reassigns it to cap, reshape or audit results. A
// reply that signals answers `error`msg instead. An error sent to a client as a signal does not pass here.
// @param res {*} the result, or an `error`msg dictionary; for `all a tier!result dictionary
// @returns {*} what the client receives
.kxgw.reply:{[res] res};

// @desc How many .kxgw.final calls are running: a reply is applied only when the count is back to 0
.kxgw.i.depth:0;

// @kind data
// @name .kxgw.i.queries
// @fileoverview Queries clients have asked of this gateway since it started (the gw_queries_total metric): each
// outermost .kxgw.query / .kxgw.queryThen. A handler's own query, or one inside a continuation, runs inside its
// client's .kxgw.final and is not counted again, so a query is one whatever strategy dispatches it.
.kxgw.i.queries:0;

// @desc Count one client query (.kxgw.i.queries), unless it is nested in another's .kxgw.final
.kxgw.i.countQuery:{[] if[0=.kxgw.i.depth; .kxgw.i.queries+:1];};

// @kind function
// @name .kxgw.final
// @category extension-point
// @fileoverview Run f over args as a client's reply: its value goes through .kxgw.reply once, unless the call
// is nested in another .kxgw.final (a handler's own query, a query inside a continuation) or the value is
// .kxgw.deferred (the client is suspended, and the reply passes here when it is resumed). .kxgw.query and
// .kxgw.queryThen run through it; a deferring strategy runs each continuation, and applies the reply to
// each plain result, through it. A signal from f reaches the caller unchanged.
// @param f {fn} the function whose value is the reply
// @param args {list} its arguments
// @returns {*} the reply, .kxgw.deferred, or f's value when nested
.kxgw.final:{[f;args]
    .kxgw.i.depth+:1;
    r:.[f; args; {[e] .kxgw.i.depth-:1; 'e}];
    .kxgw.i.depth-:1;
    if[(0<.kxgw.i.depth) or .kxgw.isDeferred r; :r];
    @[.kxgw.reply; r; {[e] .log.warn["Reply failed: ",e]; `error`msg!("Reply failed";e)}]
 };

// @desc Query dispatch entry point — the public API for q clients and REST handlers; its value is the
// client's reply (.kxgw.final)
//
// @param target  {symbol}    A registered tier, `all, or a component target
// @param query   {*}         String / parse-tree, or (for `all) a tier!query dictionary
// @returns        {*}         Query result, or `error`msg dictionary on failure
.kxgw.query:{[target;query] .kxgw.i.countQuery[]; .kxgw.final[.kxgw.i.query; (target;query)]};
.kxgw.i.query:{[target;query]
    if[not target in .kxgw.targets;
        :`error`msg!("Unknown target: ",string[target],"; expected one of ",", " sv string .kxgw.targets;"")];
    .kxgw.dispatch[target;query]
    };

// @kind data
// @name .kxgw.deferred
// @category extension-point
// @fileoverview The marker a deferring dispatch strategy returns in place of a reply; a handler passes
// it through as its tail value, and .kxgw.isDeferred tells it apart from any result.
//
// The marker a deferring dispatch strategy returns in place of a reply: the client has
// been suspended and the continuation will produce the reply later. A handler returns it as
// its tail value, unchanged; .kxgw.isDeferred tells it apart from any result.
.kxgw.deferred:enlist[`.kxgw.deferred]!enlist 1b;
.kxgw.isDeferred:{[r] r~.kxgw.deferred};

// @kind function
// @name .kxgw.dispatchThen
// @category extension-point
// @fileoverview The strategy behind .kxgw.queryThen. Synchronous: cb .kxgw.dispatch[target;query]; a
// query-routing component reassigns it together with .kxgw.dispatch.
//
// The continuation strategy. Synchronous: dispatch, then run the continuation on the
// result at once — the GW blocks for the query, as it does for .kxgw.query. A query-routing
// component replaces this with a suspend-and-resume path and returns .kxgw.deferred.
//
// @param target  {symbol}    A tier, `all, or a component target
// @param query   {*}         As for .kxgw.query
// @param cb      {function}  {[result] ...}: receives the dispatch result (an `error`msg
//                            dictionary when the tier failed, exactly as .kxgw.query returns
//                            it) and returns the client's reply, or another .kxgw.queryThen
// @return        {*}         cb[result] (synchronous), or .kxgw.deferred (deferring strategy)
.kxgw.dispatchThen:{[target;query;cb] cb .kxgw.dispatch[target;query]};

// @kind function
// @name .kxgw.queryThen
// @category extension-point
// @fileoverview Continuation form of .kxgw.query: cb runs in the gateway on the result, and its return
// value is the client's reply; it may return another .kxgw.queryThen.
// @param target {symbol} a registered tier, `all, or a component's target
// @param query {*} as for .kxgw.query
// @param cb {fn} {[result] ...}, given the result or an `error`msg dictionary
//
// Continuation form of .kxgw.query: the result is handed to `cb` in the GW and cb's return
// value is the client's reply. Use it in a GW-local handler (or an .api.* function) that needs
// to compose on a tier result; under query-scaling the GW is not blocked while the worker runs.
// A chain is a cb that returns another .kxgw.queryThen. An unknown target reaches cb as the
// same `error`msg dictionary .kxgw.query returns.
.kxgw.queryThen:{[target;query;cb] .kxgw.i.countQuery[]; .kxgw.final[.kxgw.i.queryThen; (target;query;cb)]};
.kxgw.i.queryThen:{[target;query;cb]
    if[not target in .kxgw.targets;
        :cb `error`msg!("Unknown target: ",string[target],"; expected one of ",", " sv string .kxgw.targets;"")];
    .kxgw.dispatchThen[target;query;cb]
    };

// @desc The REST analytics handlers' entry point. The same dispatch as `.kxgw.query`; when the
// REST listener is on (core/utils/rest.q loaded below) an `error`msg result is signalled
// tagged instead of returned, so kx.rest answers with the class's HTTP status rather than a 200
// carrying the dictionary (`all: signalled only when every tier failed, see .restgw.raise).
.restgw.query:.kxgw.query;
.kxgw.addEntryPoint each `.kxgw.query`.kxgw.queryThen`.restgw.query;

// Register the core tiers
.kxgw.addTier[`rdb; "RDB_"; $[`rdbHost in key CLI_ARGS; CLI_ARGS[`rdbHost]; ()]; CLI_ARGS[`rdbPort]];
.kxgw.addTier[`hdb; "HDB_"; $[`hdbHost in key CLI_ARGS; CLI_ARGS[`hdbHost]; ()]; CLI_ARGS[`hdbPort]];

// @desc Reconnect cadence (N4). GW_RECONNECT_MS (env, default 5000, floor 250): while any tier
// has no alive handle the timer period is lowered to this cadence and the period in force is
// remembered; once every tier has a live handle again it is restored. The same scheme as the
// RDB/RTE's TP_RECONNECT_MS. A period that is off (0) or already at or below the cadence
// (query-scaling runs the GW timer at 1 s for its request sweep) is left alone.
.kxgw.reconnectMs:{v:"J"$getenv`GW_RECONNECT_MS; $[null v; 5000; 250|v]}[];
.kxgw.i.timerSaved:0N;
.kxgw.i.fastOn:{[]
    if[not null .kxgw.i.timerSaved; :()];
    cur:system"t";
    if[(0=cur) or cur<=.kxgw.reconnectMs; :()];
    .kxgw.i.timerSaved:cur;
    system"t ",string .kxgw.reconnectMs;
    .log.info[("Tier down: reconnecting every %d ms (housekeeping period %d ms restored on reconnect)"; .kxgw.reconnectMs; cur)];
 };
.kxgw.i.fastOff:{[]
    if[null .kxgw.i.timerSaved; :()];
    system"t ",string .kxgw.i.timerSaved;
    .log.info[("Every tier back: housekeeping period restored to %d ms"; .kxgw.i.timerSaved)];
    .kxgw.i.timerSaved:0N;
 };
// @desc 1b while the timer runs at the reconnect cadence
.kxgw.fastReconnect:{[] not null .kxgw.i.timerSaved};
// @desc Tiers with no alive handle
.kxgw.down:{[] exec tier from .kxgw.TIERS where not {[l] pat:l,"*"; 0<count select from CONNECTIONS where alive, proc like pat} each label};

// @desc Reconnect timer — retry any tier with no alive handle so the GW recovers after a DB
// process restarts (or a DB starts after the GW). Reaps dead rows first so CONNECTIONS does
// not grow unbounded. Arms the reconnect cadence while a tier is down, restores it after.
.kxgw.reconnect:{[]
    delete from `CONNECTIONS where not alive;
    down:.kxgw.down[];
    if[0=count down; .kxgw.i.fastOff[]; :()];
    .kxgw.i.fastOn[];
    {[t] .kxgw.tryConnect[t`label; t`hosts; t`ports]} each 0!select from .kxgw.TIERS where tier in down;
    if[0=count .kxgw.down[]; .kxgw.i.fastOff[]];
    };
.timer.funcs[`reconnect]:.kxgw.reconnect;

// @desc Periodic garbage collection
.timer.funcs[`gc]:{[] .Q.gc[]};

// ── REST bootstrap (unless -noRest 1) ────────────────────────────────────
.gw.noRest:(`noRest in key CLI_ARGS) and 1=first "J"$CLI_ARGS[`noRest];
if[not .gw.noRest;
    .log.info["Initializing REST server"];
    .rest:use`kx.rest;
    .rest.init enlist[`autoBind]!enlist[1b];
    .ra.load .ra.corePath"utils/rest.q";          // .restgw.require* / .restgw.raise for the analytics handlers
    .restgw.query:{[target;query] .restgw.raise .kxgw.query[target;query]};
    .main.loadDir["Analytics"; first CLI_ARGS[`analyticsDir]];
    if[not `endpoints in key `; .ra.fatal["Analytics files defined no .endpoints entries"]];
    .log.info["Registering endpoints:\t",.j.j value 1_.endpoints[;`endpoint]];
    .rest.register ./: value value each 1_.endpoints;
    // .rest.init replaces .z.ph wholesale — map BAD_REQUEST signals to 400, then put the
    // metrics routes back in front of it
    .restgw.installBadRequest[];
    .metrics.install[];
 ];
if[.gw.noRest; .log.info["REST listener disabled (-noRest 1)"]];

// ── Extension point ──────────────────────────────────────────────────────
.ra.extend[];

if[not system"t"; system"t 60000"];
// a GW started ahead of its databases retries at the reconnect cadence, not on the 60 s tick
if[count .kxgw.down[]; .kxgw.i.fastOn[]];

.log.info[("GW successfully initialized on port [%s] with tiers [%s]"; `long$first system"p"; " " sv string .kxgw.tiers[])];

// ── Metrics ──────────────────────────────────────────────────────────────
.metrics.collectors[`gw]:{[]
    alive:select n:sum alive by tier:`$-1_/:string proc from CONNECTIONS;
    raze (
        .metrics.g[`gw_tiers; "Registered query tiers.";count .kxgw.TIERS];
        .metrics.g[`gw_connections_alive; "Alive DB connections across all tiers.";exec sum alive from CONNECTIONS];
        .metrics.c[`gw_queries_total; "Queries clients have asked of this gateway (.kxgw.query / .kxgw.queryThen, each once).";.kxgw.i.queries];
        $[0=count alive; 0#.metrics.i.schema;
            raze .metrics.gl[`gw_tier_connections_alive;"Alive connections per tier label."]'[
                {enlist[`tier]!enlist string x} each exec tier from alive; exec n from alive]]
    )
 };
