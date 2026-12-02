// @kind script
// @name components/query-scaling/src/qp.q
// @fileoverview The query worker. It holds one connection to a peer of each tier it is given a
// -<tier>Port for (its own RDB and HDB at least), registers with the router along with the
// capabilities its HDB reports, runs each request the router hands it (.qp.execute) and sends the
// result to the gateway's .kxgw.callback. A request to `all, or a tier!query dictionary, runs on the
// peers in parallel and is collected here. Extension files load after the definitions and before it
// registers with the router.
// @param -qrPort {long} the router's port
// @needs router
// @param [-qrHost] {string} the router's host; localhost when absent
// @param -gwPort {long} the gateway's port, for results
// @needs gateway push
// @param [-gwHost] {string} the gateway's host; localhost when absent
// @param -rdbPort {long} the port of this worker's RDB
// @needs rdb-replica pair
// @param [-rdbHost] {string} its host; localhost when absent
// @param -hdbPort {long} the port of this worker's HDB
// @needs hdb-replica pair
// @param [-hdbHost] {string} its host; localhost when absent
// @param [-idbPort] {long} the IDB's port, when the stack has one; any other catalog tier's
// -<tier>Port is read the same way
// @needs idb
// @param [-idbHost] {string} the IDB's host; localhost when absent
// @env RA_HOME the repo root, where the script finds core/utils/main.q
// @env RA_CORE the core's directory, when it is not $RA_HOME/core
// @see .qp.execute
// @see components/query-scaling/README.md

.ra.i.core:$[count c:getenv`RA_CORE; c; $[count h:getenv`RA_HOME; h; first system"pwd"],"/core"];
system"l ",.ra.i.core,"/utils/main.q";

.log.info["Initializing QP"];

// @desc Connect with retry + exponential backoff + jitter; fatal after maxRetries
.qp.connectWithRetry:{[name;host;port;maxRetries]
    i:0;
    h:0N;
    while[(i < maxRetries) and null h;
        h:@[hopen; .tls.dial[host;port]; {.log.warn[x]; 0N}];
        if[null h;
            delay:(0.1 * 2 xexp i) + 0.1 * first 1?1f;
            .log.warn[("%s connect attempt %d/%d failed, retrying in %s ms";name;i+1;maxRetries;string`long$1000*delay)];
            system"sleep ",string delay;
        ];
        i+:1;
    ];
    if[null h; .ra.fatal[("Failed to connect to %s after %d attempts"; name; maxRetries)]];
    h
 };

// ── Database peers ──────────────────────────────────────────────────────
// @kind data
// @name .qp.peerTiers
// @category extension-point
// @fileoverview The tiers this worker has a peer for: each catalog tier it was given a -<tier>Port
// for, rdb and hdb at least. An extension reads it to know which tiers a request can reach.
.qp.peerTiers:.catalog.tiers where (`$string[.catalog.tiers],\:"Port") in key CLI_ARGS;
if[not all `rdb`hdb in .qp.peerTiers; .ra.fatal["QP needs -rdbPort and -hdbPort"]];

DB_CONNECTIONS:([handle:`int$()] tier:`$(); host:(); port:(); alive:`boolean$());
{[t]
    host:.cli.host `$string[t],"Host";
    port:first CLI_ARGS `$string[t],"Port";
    h:.qp.connectWithRetry[upper string t; host; port; 10];
    `DB_CONNECTIONS upsert (h; t; host; port; 1b);
 } each .qp.peerTiers;
.log.info[("Connected to DB peers: %s"; ", " sv string[exec tier from DB_CONNECTIONS],'":",'exec port from DB_CONNECTIONS)];

// @desc Live handle for a tier, or 0N
.qp.getDB:{[t] first exec 1?handle from DB_CONNECTIONS where alive, tier=t};

// @desc Capability names the paired HDB reports true (.hdb.capabilityFlags[]); empty if unreachable
.qp.probeCaps:{[]
    h:.qp.getDB`hdb;
    if[null h; :`symbol$()];
    @[{[h] f:h".hdb.capabilityFlags[]"; $[99h=type f; (),where f; `symbol$()]}; h; {`symbol$()}]
 };
.qp.caps:.qp.probeCaps[];

// @desc Registration payload for the QR
.qp.regCfg:{[]
    `port`procName`rdbPort`hdbPort`caps!(
        `long$first system"p"; `$.ra.procName; "J"$first CLI_ARGS[`rdbPort]; "J"$first CLI_ARGS[`hdbPort]; .qp.caps)
 };

// ── Execution ───────────────────────────────────────────────────────────
// @kind data
// @name .qp.handlers
// @category extension-point
// @fileoverview Executors for targets that are not tiers (search, say), target -> {[reqID;query] ...}.
// .qp.execute calls the target's executor, which must end by calling .qp.sendResult.
.qp.handlers:(`symbol$())!();

// @desc Entry point called async by the QR. Always answers, even on an internal failure.
.qp.execute:{[reqID;query;target]
    .log.info[("Executing reqID [%s] on [%s]";string reqID;string target)];
    .[.qp.i.dispatch; (reqID;query;target);
        {[reqID;e] .qp.sendResult[reqID; `error`msg!("Query execution failed";e)]}[reqID]];
 };

.qp.i.dispatch:{[reqID;query;target]
    $[target=`all;                 .qp.execAll[reqID;query];
      target in .qp.peerTiers;     .qp.execSingle[reqID;query;target];
      target in key .qp.handlers;  .qp.handlers[target][reqID;query];
      .qp.sendResult[reqID; `error`msg!("Unknown target: ",string target;"")]]
 };

// @desc One tier — sync IPC to the peer
.qp.execSingle:{[reqID;query;target]
    dbH:.qp.getDB[target];
    res:$[null dbH;
        `error`msg!("No available ",upper string target;"");
        @[{x y}[dbH]; query; {[t;e] `error`msg!((upper string t)," query failed";e)}[target]]
    ];
    .qp.sendResult[reqID;res];
 };

// @desc Fan-out over every peer tier (atom query) or the named tiers (tier!query dictionary).
// Each peer evaluates asynchronously (.db.execAsync) and answers through .qp.collectResult;
// a tier with no live connection contributes its own error entry. Same contract as the core GW.
// Pending results are kept in a flat dictionary keyed "<reqID>|<tier>" with (::;result) values:
// a dictionary of result dictionaries would collapse into a table and fail to amend ('mismatch).
.qp.pendExpect:(`guid$())!();
.qp.pending:(`symbol$())!();
.qp.i.pkey:{[reqID;src] `$string[reqID],"|",string src};
.qp.execAll:{[reqID;query]
    tiers:.qp.peerTiers;
    if[99h=type query;
        if[count bad:((),key query) except tiers;
            .qp.sendResult[reqID; `error`msg!("Unknown tier(s) in query dictionary: "," " sv string bad;"")]; :()];
        tiers:tiers inter key query];
    qs:$[99h=type query; query tiers; count[tiers]#enlist query];
    .qp.pendExpect[reqID]:tiers;
    {[reqID;t;q]
        h:.qp.getDB t;
        $[null h; .qp.collectResult[reqID; t; `error`msg!("No available ",upper string t;"")];
          [neg[h] (`.db.execAsync; reqID; t; q); neg[h][]]]
     }[reqID]'[tiers;qs];
 };

// @desc Collect one fan-out result; send when every expected tier has answered
.qp.collectResult:{[reqID;src;result]
    if[not reqID in key .qp.pendExpect; .log.warn["collectResult for unknown reqID ",string reqID]; :()];
    .qp.pending[.qp.i.pkey[reqID;src]]:(::;result);
    expect:(),.qp.pendExpect reqID;
    pks:.qp.i.pkey[reqID] each expect;
    if[all pks in key .qp.pending;
        res:expect!last each .qp.pending pks;
        .qp.pendExpect _:reqID;
        .qp.pending:pks _ .qp.pending;
        .qp.sendResult[reqID; res];
    ];
 };

// @desc Deliver a result to the GW and tell the QR this worker is free. If the GW handle is
// gone, re-dial once; if that fails the result is dropped (the GW's own timeout answers the
// client) but the QR is still told, so the worker never looks busy forever.
.qp.sendResult:{[reqID;res]
    if[null GW_H;
        GW_H::@[hopen; .tls.dial[.cli.host`gwHost; first CLI_ARGS[`gwPort]]; {.log.warn["GW re-dial failed: ",x]; 0N}]];
    $[null GW_H;
        .log.error[("Dropping result for reqID [%s]: GW not connected";string reqID)];
        [neg[GW_H] (`.kxgw.callback; reqID; res); neg[GW_H][]]];
    if[not null QR_H; neg[QR_H] (`.qr.complete; reqID); neg[QR_H][]];
    .log.info[("Completed reqID [%s]";string reqID)];
 };

// ── Connections to QR and GW ────────────────────────────────────────────
QR_H:0N; GW_H:0N;

// @desc Registered with the QR: set by the QR's reply to .qr.register (with the capabilities it
// recorded), cleared when the QR connection drops. The QP's `ready check reads it.
.qp.registered:0b; .qp.ackCaps:`symbol$();
.qp.ack:{[caps]
    .qp.registered:1b; .qp.ackCaps:(),caps;
    .log.info[("The QR routes to this worker (caps: %s)"; $[count .qp.ackCaps; " " sv string .qp.ackCaps; "none"])];
 };

// ── Extension point ──────────────────────────────────────────────────────
.ra.extend[];

QR_H:.qp.connectWithRetry["QR"; .cli.host`qrHost; first CLI_ARGS[`qrPort]; 10];
neg[QR_H] (`.qr.register; .qp.regCfg[]); neg[QR_H][];
.log.info[("Registered with QR on port [%s] (caps: %s)";first CLI_ARGS[`qrPort]; $[count .qp.caps; " " sv string .qp.caps; "none"])];
GW_H:.qp.connectWithRetry["GW"; .cli.host`gwHost; first CLI_ARGS[`gwPort]; 10];
.log.info[("Connected to GW on port [%s]";first CLI_ARGS[`gwPort])];

.hooks.pc[`qpPeers]:{[h]
    if[h~QR_H; .log.warn["Lost connection to QR"]; QR_H::0N; .qp.registered:0b];
    if[h~GW_H; .log.warn["Lost connection to GW"]; GW_H::0N];
    if[h in exec handle from DB_CONNECTIONS;
        .log.warn[("Lost connection to DB peer: %s";string DB_CONNECTIONS[h;`tier])];
        DB_CONNECTIONS[h;`alive]:0b;
        // Redial at once: a query timeout (-T) closes a handle to a peer that is still there. If the peer
        // is gone (a scale-down can remove HDB_i before QP_i), this worker can't serve: it leaves the QR,
        // which re-queues what it sent here, and registers again once every peer is back (timer, below).
        row:DB_CONNECTIONS h;
        newH:@[hopen; (.tls.dial[row`host; row`port]; 500); {0N}];
        $[not null newH;
            [delete from `DB_CONNECTIONS where handle=h;
             `DB_CONNECTIONS upsert (newH; row`tier; row`host; row`port; 1b);
             .log.info[("Reconnected to DB peer %s:%s"; string row`tier; row`port)]];
          not null QR_H;
            [.log.warn["DB peer gone: leaving the QR until every DB peer is back"];
             @[hclose; QR_H; ::]; QR_H::0N; .qp.registered:0b];
          ::]];
 };

// @desc Reconnect lost handles (DB peers first: the QP registers only with all of them), re-probe
// capabilities every tick and re-register on change
.timer.funcs[`qpReconnect]:{[]
    dead:select from DB_CONNECTIONS where not alive;
    {[row]
        newH:@[hopen; .tls.dial[row`host; row`port]; {0N}];
        if[not null newH;
            delete from `DB_CONNECTIONS where handle=row`handle;
            `DB_CONNECTIONS upsert (newH; row`tier; row`host; row`port; 1b);
            .log.info[("Reconnected to DB peer %s:%s"; string row`tier; row`port)]];
     } each 0!dead;
    if[(null QR_H) and all exec alive from DB_CONNECTIONS;
        QR_H::@[hopen; .tls.dial[.cli.host`qrHost; first CLI_ARGS[`qrPort]]; {.log.warn["QR reconnect failed: ",x]; 0N}];
        if[not null QR_H;
            .qp.caps:.qp.probeCaps[];
            neg[QR_H] (`.qr.register; .qp.regCfg[]); neg[QR_H][];
            .log.info["Reconnected and re-registered with QR"]];
    ];
    if[null GW_H;
        GW_H::@[hopen; .tls.dial[.cli.host`gwHost; first CLI_ARGS[`gwPort]]; {.log.warn["GW reconnect failed: ",x]; 0N}];
        if[not null GW_H; .log.info["Reconnected to GW"]];
    ];
    caps:.qp.probeCaps[];
    if[(not (asc caps)~asc .qp.caps) and not null QR_H;
        .qp.caps:caps;
        neg[QR_H] (`.qr.register; .qp.regCfg[]); neg[QR_H][];
        .log.info[("Capabilities changed to [%s] — re-registered with QR"; $[count caps; " " sv string caps; "none"])]];
 };

// Async messages (QR dispatches, peer fan-out results) are evaluated with error trapping so a
// failure is logged instead of silently dropping the message
.z.ps:{[x] @[value; x; {[e;m] .log.error[("Async error: [%s] on message: %s";e;.Q.s1 m)]}[;x]]};
.timer.funcs[`gc]:{[] .Q.gc[]};

// 5s: reconnect quickly after a GW/QR restart; the probes are two cheap sync calls
system"t 5000";

.log.info[("QP successfully initialized on port [%s]";`long$first system"p")];

// ── Metrics ──────────────────────────────────────────────────────────────
.metrics.collectors[`qp]:{[]
    peerLbl:{enlist[`peer]!enlist string x} each exec tier from DB_CONNECTIONS;
    raze (
        .metrics.g[`qp_db_connections;       "Configured DB peer connections.";count DB_CONNECTIONS];
        .metrics.g[`qp_db_connections_alive; "DB peer connections currently alive.";count select from DB_CONNECTIONS where alive];
        .metrics.g[`qp_qr_connected;         "1 if QR_H is a live handle.";not null QR_H];
        .metrics.g[`qp_gw_connected;         "1 if GW_H is a live handle.";not null GW_H];
        .metrics.g[`qp_capabilities;         "Capability names advertised to the QR.";count .qp.caps];
        $[0=count DB_CONNECTIONS; 0#.metrics.i.schema;
            raze .metrics.gl[`qp_db_connection_alive;"Per-peer DB connection alive flag."]'[peerLbl; exec alive from DB_CONNECTIONS]]
    )
 };
.metrics.ready:{[] .qp.registered and (0<count DB_CONNECTIONS) and all exec alive from DB_CONNECTIONS};
