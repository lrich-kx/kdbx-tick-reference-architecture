// @kind extension
// @name components/query-scaling/src/gw-ext.q
// @fileoverview Replaces the gateway's synchronous dispatch (.kxgw.dispatch) with a deferred one
// through the router: each request gets an id and goes to the router asynchronously, and the client's
// response is suspended (-30!) until a worker's .kxgw.callback resumes it, so the gateway never
// blocks. Requests not answered within -reqTimeout fail with a timeout, and losing the router fails
// every request in flight. q-IPC clients and the REST adapters share this path. Every reply passes through
// .kxgw.resume, and .kxgw.submit sends a request without suspending, for clients that are not sync.
// @param -qrPort {long} the router's port
// @needs router
// @param [-qrHost] {string} the router's host; localhost when absent
// @param [-reqTimeout] {string} the request timeout, in seconds ("45") or as a timespan
// ("0D00:00:45"); 60 seconds when absent
// @see .kxgw.callback
// @see .kxgw.resume
// @see .kxgw.submit

if[not `qrPort in key CLI_ARGS; .ra.fatal["gw-ext.q (query-scaling) requires -qrPort"]];

// @desc Request tracking — reqID -> the suspended client handle
REQUESTS:([reqID:`guid$()] clientHandle:`int$(); ts:`timestamp$(); status:`$());

// @desc Request timeout: plain seconds ("45") or a timespan literal ("0D00:00:45"); default 60s
.gw.i.parseTimeout:{[raw]
    d:0D00:01:00;
    if[0=count raw; .log.warn["No -reqTimeout supplied — defaulting to ",string d]; :d];
    s:$[10h=type raw; raw; first raw];
    if[0=count s; .log.warn["Empty -reqTimeout — defaulting to ",string d]; :d];
    n:"J"$s;
    if[not null n; :`timespan$1e9*n];
    t:"N"$s;
    if[not null t; :t];
    .log.warn["Unparseable -reqTimeout [",s,"] — defaulting to ",string d];
    d
 };
REQ_TIMEOUT:.gw.i.parseTimeout CLI_ARGS[`reqTimeout];
.log.info[("Request timeout set to [%s]";string REQ_TIMEOUT)];

// @desc Connect to the QR with retry; fatal if it never comes up
.gw.connectQRWithRetry:{[maxRetries]
    i:0; h:0N;
    while[(i < maxRetries) and null h;
        h:@[hopen; .tls.dial[.cli.host`qrHost; first CLI_ARGS[`qrPort]]; {.log.warn[x]; 0N}];
        if[null h;
            delay:(0.1 * 2 xexp i) + 0.1 * first 1?1f;
            .log.warn[("QR connect attempt %d/%d failed, retrying in %s ms";i+1;maxRetries;string`long$1000*delay)];
            system"sleep ",string delay];
        i+:1];
    if[null h; .ra.fatal["Failed to connect to QR after ",string[maxRetries]," attempts"]];
    h
 };
QR_H:.gw.connectQRWithRetry[10];
.log.info[("Connected to QR on port [%s]";first CLI_ARGS[`qrPort])];

// @kind function
// @name .kxgw.submit
// @category extension-point
// @fileoverview Send a request to the router and track it, without suspending anyone: the request's
// reply goes through .kxgw.resume when a worker answers, it times out, it is cancelled or the router is
// lost. The deferred dispatch below is submit then -30!; a component whose client cannot be suspended
// (an async caller, such as KX Dashboards) submits directly and answers it from .kxgw.resume.
// @param target {symbol} a registered tier, `all, or a component's target
// @param query {*} the query, or for `all a tier!query dictionary
// @returns {guid} the request's id, or an `error`msg dictionary when the router is not connected
.kxgw.submit:{[target;query]
    if[(null QR_H) or QR_H=0i; .log.warn["QR not connected"]; :`error`msg!("QR not connected";"")];
    reqID:first -1?0Ng;
    `REQUESTS upsert (reqID; .z.w; .z.P; `inflight);
    .log.info[("Received query [%s] target [%s] from client [%s]";string reqID;string target;string .z.w)];
    neg[QR_H] (`.qr.dispatch; reqID; query; target); neg[QR_H][];
    reqID
 };

// @desc The deferred-sync dispatch strategy (replaces the core's synchronous one)
.kxgw.dispatch:{[target;query]
    r:.kxgw.submit[target;query];
    if[99h=type r; :r];
    -30!(::)
 };

// @desc Resume a suspended client under protected evaluation (-30! signals if the client is gone)
.gw.i.resume:{[handle;isError;result]
    @[-30!; (handle; isError; result); {.log.warn["Failed to resume deferred response (client likely gone): ",x]}]
 };

// @kind function
// @name .kxgw.resume
// @category extension-point
// @fileoverview Every reply to a submitted request passes through here: a worker's result, a cancel, a
// timeout, and the failure of every request in flight when the router is lost. By default it resumes the
// suspended sync client with -30!. A component that submits requests of its own (.kxgw.submit) reassigns
// it, answers those, and passes every other request to the previous definition.
// @param req {dict} the request: reqID, clientHandle, ts, status
// @param isError {boolean} 1b when result is an error message (cancel, timeout, router loss)
// @param result {*} the result, or the error message
.kxgw.resume:{[req;isError;result] .gw.i.resume[req`clientHandle; isError; result]};

// @desc The request row for reqID, as a dictionary with its reqID
.gw.i.req:{[reqID] (enlist[`reqID]!enlist reqID),REQUESTS reqID};

// @desc Callback from a QP — reply to the request through .kxgw.resume
.kxgw.callback:{[reqID;result]
    req:REQUESTS[reqID];
    if[null req`clientHandle; .log.warn["Callback for unknown reqID: ",string reqID]; :()];
    .log.info[("Returning result for reqID [%s] to client [%s]";string reqID;string req`clientHandle)];
    .kxgw.resume[.gw.i.req reqID; 0b; result];
    ![`REQUESTS; enlist (=;`reqID;reqID); 0b; `symbol$()];
 };

// @desc Cancel an in-flight request: error to the client, dequeue at the QR
.kxgw.cancel:{[reqID]
    req:REQUESTS[reqID];
    if[null req`clientHandle; :`error`msg!("Unknown reqID";"")];
    .kxgw.resume[.gw.i.req reqID; 1b; "Request cancelled"];
    ![`REQUESTS; enlist (=;`reqID;reqID); 0b; `symbol$()];
    if[not null QR_H; neg[QR_H] (`.qr.dequeue; enlist reqID); neg[QR_H][]];
    .log.info[("Cancelled request [%s]";string reqID)];
    `ok
 };

// @desc In-flight requests this GW is tracking (for tests and operators)
.kxgw.inflight:{[] 0!REQUESTS};

// @desc Timeout sweep
.timer.funcs[`gwTimeout]:{[]
    stale:select from REQUESTS where status=`inflight, ts < .z.P - REQ_TIMEOUT;
    if[count stale;
        staleIDs:exec reqID from stale;
        .log.warn[("Timing out %d stale request(s)";count stale)];
        .kxgw.resume[;1b;"Request timed out"] each .gw.i.req each staleIDs;
        ![`REQUESTS; enlist (in;`reqID;enlist staleIDs); 0b; `symbol$()];
        if[not null QR_H; neg[QR_H] (`.qr.dequeue; staleIDs); neg[QR_H][]];
    ];
 };

// @desc QR loss fails every in-flight request; a departing client's requests are dropped
.hooks.pc[`gwQr]:{[h]
    if[h~QR_H;
        .log.warn["Lost connection to QR"];
        QR_H::0N;
        inflight:select from REQUESTS where status=`inflight;
        if[count inflight;
            .log.warn[("Failing %d inflight request(s) due to QR disconnect";count inflight)];
            .kxgw.resume[;1b;"QR disconnected, request failed"] each .gw.i.req each exec reqID from inflight;
            ![`REQUESTS; enlist (=;`status;`inflight); 0b; `symbol$()]];
    ];
    stale:exec reqID from REQUESTS where clientHandle=h;
    if[count stale;
        .log.warn[("Client [%s] disconnected with %d inflight request(s)";string h;count stale)];
        ![`REQUESTS; enlist (in;`reqID;enlist stale); 0b; `symbol$()]];
 };

.timer.funcs[`gwReconnect]:{[]
    if[null QR_H;
        QR_H::@[hopen; .tls.dial[.cli.host`qrHost; first CLI_ARGS[`qrPort]]; {.log.warn["QR reconnect failed: ",x]; 0N}];
        if[not null QR_H; .log.info["Reconnected to QR"]]];
 };

// The QP and QR callbacks arrive as async messages, which q evaluates when no .z.ps is set. This extension
// sets none, so a handler an earlier component installed stays in place whatever the -c order.

// Timer tick must be well below REQ_TIMEOUT for timeouts to fire promptly
system"t 1000";

.metrics.collectors[`gwRequests]:{[]
    byStatus:select cnt:count i by status from REQUESTS;
    oldest:$[0=count REQUESTS; 0Nf; `float$(.z.p - min exec ts from REQUESTS) % 1000000000];
    raze (
        .metrics.g[`gw_requests_inflight;          "Requests currently tracked in REQUESTS.";count REQUESTS];
        .metrics.g[`gw_qr_connected;               "1 if QR_H is a live handle.";not null QR_H];
        .metrics.g[`gw_request_timeout_seconds;    "Configured -reqTimeout, in seconds.";`float$REQ_TIMEOUT % 1000000000];
        .metrics.g[`gw_oldest_request_age_seconds; "Age of the oldest inflight request, seconds; null when none.";oldest]
    )
 };

.log.info["Query-scaling: deferred-sync dispatch through the QR installed"];
