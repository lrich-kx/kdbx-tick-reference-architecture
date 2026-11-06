// @kind script
// @name core/src/gw.q
// @fileoverview The gateway. It routes queries from q-IPC and REST clients to the registered query
// tiers: rdb and hdb, and any a component registers. .kxgw.query[target;query] runs a query on one
// tier, or on every tier with `all, returning tier!result in registration order, and each tier its own
// query when the query is a tier!query dictionary. A tier with no live connection answers
// `error`msg!("No available <TIER>";""); errors are returned, never thrown. The files in -analyticsDir
// define the REST endpoints (.endpoints), whose handlers call .restgw.query. Extension files load after
// the REST bootstrap and before the timer starts.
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
// @capability gateway answers .kxgw.query[target;query] over q-IPC, and the REST endpoints over HTTP
// unless -noRest 1
// @see .kxgw.query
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
// @fileoverview Target handlers, target -> {[query] ...}, for targets that are not tiers (search,
// say). The synchronous dispatch consults them before the tiers; a component that replaces the
// dispatch (query-scaling) routes such targets to its workers instead.
.kxgw.handlers:(`symbol$())!();

// @kind function
// @name .kxgw.addTarget
// @category extension-point
// @fileoverview Add a target that is not a tier, with its handler.
// @param target {symbol} the target's name
// @param handler {fn} {[query] ...}, which answers it
.kxgw.addTarget:{[target;handler] .kxgw.handlers[target]:handler; .kxgw.targets:distinct .kxgw.targets,target};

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

// @desc Mark the closed handle as not alive in CONNECTIONS
.hooks.pc[`gwConnections]:{[h]
    if[not h in exec handle from CONNECTIONS; :()];
    .log.warn[("Lost connection to DB process:\t %r"; CONNECTIONS[h])];
    CONNECTIONS[h;`alive]:0b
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
// @name .kxgw.reply
// @category extension-point
// @fileoverview Every result passes through here on its way to the client: from the synchronous
// dispatch below, and from a deferred one when the result arrives (query-scaling's .kxgw.callback).
// The identity by default; a component reassigns it to cap, reshape or audit results.
// @param res {*} the result, or an `error`msg dictionary; for `all a tier!result dictionary
// @returns {*} what the client receives
.kxgw.reply:{[res] res};

// @kind function
// @name .kxgw.dispatch
// @category extension-point
// @fileoverview The dispatch strategy. Synchronous: one tier, or `all over every registered tier,
// the result passed through .kxgw.reply. A query-routing component reassigns it (deferred sync
// through a router) and applies .kxgw.reply where it resumes the client.
// @param target {symbol} a registered tier, `all, or a component's target
// @param query {*} the query, or for `all a tier!query dictionary
// @returns {*} the result, or an `error`msg dictionary
.kxgw.dispatch:{[target;query] .kxgw.reply .kxgw.i.route[target;query]};

// @desc Run `query` on `target` synchronously: a component's handler, `all, or one tier
.kxgw.i.route:{[target;query]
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

// @desc Query dispatch entry point — the public API for q clients and REST handlers
//
// @param target  {symbol}    A registered tier, `all, or a component target
// @param query   {*}         String / parse-tree, or (for `all) a tier!query dictionary
// @returns        {*}         Query result, or `error`msg dictionary on failure
.kxgw.query:{[target;query]
    if[not target in .kxgw.targets;
        :`error`msg!("Unknown target: ",string[target],"; expected one of ",", " sv string .kxgw.targets;"")];
    .kxgw.dispatch[target;query]
    };

// @desc Alias used by REST analytics handlers — identical to `.kxgw.query`
.restgw.query:.kxgw.query;

// Register the core tiers
.kxgw.addTier[`rdb; "RDB_"; $[`rdbHost in key CLI_ARGS; CLI_ARGS[`rdbHost]; ()]; CLI_ARGS[`rdbPort]];
.kxgw.addTier[`hdb; "HDB_"; $[`hdbHost in key CLI_ARGS; CLI_ARGS[`hdbHost]; ()]; CLI_ARGS[`hdbPort]];

// @desc Reconnect timer — retry any tier with no alive handle so the GW recovers after a DB
// process restarts (or a DB starts after the GW). Reaps dead rows first so CONNECTIONS does
// not grow unbounded.
.kxgw.reconnect:{[]
    delete from `CONNECTIONS where not alive;
    {[t]
        pat:(t`label),"*";
        if[count select from CONNECTIONS where alive, proc like pat; :()];
        .kxgw.tryConnect[t`label; t`hosts; t`ports];
     } each 0!.kxgw.TIERS;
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
    .ra.load .ra.corePath"utils/rest.q";          // .restgw.requireDate for the analytics handlers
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

.log.info[("GW successfully initialized on port [%s] with tiers [%s]"; `long$first system"p"; " " sv string .kxgw.tiers[])];

// ── Metrics ──────────────────────────────────────────────────────────────
.metrics.collectors[`gw]:{[]
    alive:select n:sum alive by tier:`$-1_/:string proc from CONNECTIONS;
    raze (
        .metrics.g[`gw_tiers; "Registered query tiers.";count .kxgw.TIERS];
        .metrics.g[`gw_connections_alive; "Alive DB connections across all tiers.";exec sum alive from CONNECTIONS];
        $[0=count alive; 0#.metrics.i.schema;
            raze .metrics.gl[`gw_tier_connections_alive;"Alive connections per tier label."]'[
                {enlist[`tier]!enlist string x} each exec tier from alive; exec n from alive]]
    )
 };
