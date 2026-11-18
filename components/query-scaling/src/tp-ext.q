// @kind extension
// @name components/query-scaling/src/tp-ext.q
// @fileoverview Adds a leader election and a fenced end of day to the tickerplant, so one RDB of the
// stack saves each day. The tickerplant's registry (.u.RDB_CONNECTIONS) is the one source of who leads.
// Election: among the RDBs that are alive, ready (.u.rdbReady, sent once the replay succeeded) and
// have a priority, the lowest priority leads, then the shortest name, then the handle. It is applied
// after every registration, readiness announcement and close: the old leader is demoted before the
// new one is promoted; an equal priority never preempts a sitting leader; a returning RDB with a lower
// priority (the core leader, the writedown RDB) reclaims the role; and having no eligible RDB is an
// error. Fenced end of day: every alive RDB is sent .u.endAs[date;isLeader]; the leader saves and
// confirms with .u.eodAck, and the others hold the day until the tickerplant relays .u.eodConfirmed.
// A leader that fails the save, or dies before confirming, is replaced, and the new leader saves from
// its held copy. A save that is only slow is never reissued, since two writers would corrupt the
// partition: after RDB_EOD_ACK_TIMEOUT_MS the wait is reported (tp_eod_unconfirmed), and the operator
// confirms or saves by hand. The HDBs the leader reloads are the ones registered with the tickerplant
// (.u.hdbList), so a promoted RDB needs no list handed to it. Helpers and state live under .u.qs, never
// under the tickerplant's own .u.i .u.j .u.L .u.l .u.d .u.t .u.w, which tick.q assigns when it boots.
// @env RDB_EOD_ACK_TIMEOUT_MS how long an end of day waits quietly for the leader's confirmation, in
// milliseconds
// @see .u.qs.elect
// @see components/query-scaling/README.md

// @desc Asynchronous message to an RDB (flushed), the plain `.u.end` to the other subscribers,
// and the handle of the RDB being served — the seams a unit test stubs. The TP never blocks on
// an RDB.
.u.qs.rdbCall:{[h;msg] neg[h] msg; neg[h][]};
.u.qs.subCall:{[hs;msg] (neg hs)@\:msg};
.u.qs.caller:{[] .z.w};

// @desc Leadership epoch: bumped on every change of leader (metric tp_leader_epoch), and the
// procName of the last RDB promoted (`none before the first), for the change log line
.u.qs.epoch:0;
.u.qs.lastLeader:`none;

// @desc The end of day awaiting the leader's confirmation: `date (0Nd when none), `saver (the
// handle told to save), `started, `expired (the timeout was reported)
.u.qs.eod:`date`saver`started`expired!(0Nd; 0Ni; 0Np; 0b);

// @desc How long (ms) an end of day may wait for the leader's confirmation before the wait is
// reported (RDB_EOD_ACK_TIMEOUT_MS, default 300000). Nothing is reissued or dropped by it.
.u.qs.ackTimeoutMs:{v:"J"$getenv`RDB_EOD_ACK_TIMEOUT_MS; $[null v; 300000; 0|v]}[];

// @desc The core registration and end of day, kept
.u.qs.regRDBCore:.u.regRDB;
.u.qs.endCore:.u.end;

// @desc Registration (see the header): a stale alive row under the same procName is superseded
// (marked dead, non-leader, not ready, so its eventual close triggers nothing); nobody is
// leader at registration, the flag follows readiness (.u.rdbReady -> .u.qs.settle).
.u.regRDB:{[pn;spec]
    pn:`$$[10h=abs type pn; pn; string pn];
    me:.u.qs.caller[];
    stale:exec handle from .u.RDB_CONNECTIONS where alive, procName=pn, not handle=me;
    if[count stale;
        .log.warn[("RDB [%s] re-registered on handle %d while handle(s) %s were still marked alive — superseding"; string pn; me; "," sv string stale)];
        update alive:0b, leader:0b, ready:0b from `.u.RDB_CONNECTIONS where handle in stale];
    s:.u.regSpec spec;
    if[s`leader; .log.info[("RDB [%s] asked to be leader (role %s, priority %s): the TP elects by priority once it is ready"; string pn; string s`role; .u.qs.prStr s`priority)]];
    .u.qs.regRDBCore[pn; `role`priority`leader!(s`role; s`priority; 0b)];
    .u.qs.settle[`register];
 };

// @desc The core readiness mark, then the election
.u.qs.rdbReadyCore:.u.rdbReady;
.u.rdbReady:{[pn]
    .u.qs.rdbReadyCore[pn];
    me:.u.qs.caller[];
    if[me in key .u.RDB_CONNECTIONS; .u.RDB_CONNECTIONS[me;`ready]:1b];
    .log.info[("RDB [%s] is ready (replay done)"; string .u.RDB_CONNECTIONS[me;`procName])];
    .u.qs.settle[`ready];
 };

.u.qs.prStr:{[p] $[null p; "null"; string p]};

// @desc The election: the eligible RDBs (alive, ready, non-null priority) in leadership order
// — priority, then procName shortlex (length, then name), then handle. Pure: reads the
// registry only. The first handle is the leader; empty when nobody is eligible.
.u.qs.elect:{[]
    c:select handle, priority, nm:string each procName from .u.RDB_CONNECTIONS where alive, ready, not null priority;
    c:update len:count each nm from c;
    exec handle from `priority`len`nm`handle xasc c
 };

// @desc The alive leader's handle (0Ni when none)
.u.qs.leader:{[] exec first handle from .u.RDB_CONNECTIONS where alive, leader};

// @desc Promote `h`: set its MAIN_FLAG. Its end of day reloads every HDB registered with this
// TP (.u.hdbList), so nothing else is handed over. Returns 1b when the message was sent.
.u.qs.promote:{[h]
    @[{[h] .u.qs.rdbCall[h; ({[b] MAIN_FLAG::b; .log.warn["Promoted to leader RDB by the TP: this RDB owns end of day"]}; 1b)]; 1b};
        h;
        {.log.error["Failed to promote follower: ",x]; 0b}]
 };

// @desc Demote `h` (clear its MAIN_FLAG); a dead handle is simply skipped
.u.qs.demote:{[h]
    .u.RDB_CONNECTIONS[h;`leader]:0b;
    if[not .u.RDB_CONNECTIONS[h;`alive]; :()];
    @[.u.qs.rdbCall[h;]; ({[b] MAIN_FLAG::b; .log.warn["Demoted by the TP: another RDB owns end of day"]}; 0b); {.log.warn["Failed to demote the previous leader: ",x]}];
 };

// @desc Apply the election. Called after every registration, readiness announcement and
// close. The sitting leader keeps the role unless it is gone or the best candidate's priority
// is strictly lower. Every change bumps the epoch and logs old/new/epoch/reason. No eligible
// RDB with no leader is an ERROR when a sitting leader was just lost (reason close /
// saveFailed) and a WARN while the stack is coming up (reason register / ready: the RDBs have
// registered but none has finished its replay yet — expected on every scaled start). Then, if
// an end of day is still waiting for a saver who is gone, the new leader is told to save it.
.u.qs.settle:{[reason]
    order:.u.qs.elect[];
    cur:.u.qs.leader[];
    if[0=count order;
        if[null cur;
            $[reason in `close`saveFailed;
                .log.error[("No eligible RDB to lead end of day (reason: %s) — nothing alive, ready and with a priority; the day is saved by nobody until one connects and replays"; string reason)];
                .log.warn[("No eligible RDB to lead end of day yet (reason: %s) — none is alive, ready and with a priority; a leader is elected when the first eligible RDB finishes its replay"; string reason)]]];
        :()];
    cand:first order;
    if[not null cur;
        if[cur=cand; :.u.qs.reissueEod[]];
        if[not .u.RDB_CONNECTIONS[cand;`priority] < .u.RDB_CONNECTIONS[cur;`priority]; :.u.qs.reissueEod[]];
        .u.qs.demote cur];
    if[not .u.qs.promote cand; :()];
    .u.RDB_CONNECTIONS[cand;`leader]:1b;
    .u.qs.epoch+:1;
    .log.warn[("Leader RDB: %s -> %s (priority %s) epoch %d reason %s"; string $[null cur; .u.qs.lastLeader; .u.RDB_CONNECTIONS[cur;`procName]];
        string .u.RDB_CONNECTIONS[cand;`procName]; .u.qs.prStr .u.RDB_CONNECTIONS[cand;`priority]; .u.qs.epoch; string reason)];
    .u.qs.lastLeader:.u.RDB_CONNECTIONS[cand;`procName];
    .u.qs.reissueEod[];
 };

// @desc Leader failover on connection close: the core hook has cleared `alive`; drop the flag
// and let the election pick the next leader. Kept under its historical name.
.u.failoverRDB:{[h]
    if[not h in key .u.RDB_CONNECTIONS; :()];
    row:.u.RDB_CONNECTIONS h;
    if[row`leader;
        .log.warn[("Leader RDB [%s] disconnected — electing the next leader"; string row`procName)];
        .u.RDB_CONNECTIONS[h;`leader]:0b];
    .u.qs.settle[`close];
 };
.hooks.pc[`rdbFailover]:.u.failoverRDB;

// ── Fenced end of day ─────────────────────────────────────────────────────

// @desc End of day: every alive RDB gets (.u.endAs; d; isLeader), every other subscriber the
// plain (.u.end; d). Records the date as awaiting the leader's confirmation. With no leader
// every RDB holds the day and the next RDB to become eligible is told to save it.
.u.end:{[d]
    rdbs:exec handle from .u.RDB_CONNECTIONS where alive;
    ldr:.u.qs.leader[];
    subs:union/[.u.w[;;0]];
    / every send is trapped: a handle that died this instant must not stop the others, nor
    / .u.endofday (which rotates the log and advances the date right after this)
    {[d;h] @[.u.qs.subCall[enlist h;]; (`.u.end;d); {[h;e] .log.error[("End of day: could not send .u.end to subscriber handle %d: %s"; h; e)]}[h]]}[d] each subs except rdbs;
    {[d;ldr;h] @[.u.qs.rdbCall[h;]; (`.u.endAs; d; h=ldr); {[h;e] .log.error[("End of day: could not send .u.endAs to RDB handle %d: %s"; h; e)]}[h]]}[d;ldr] each rdbs;
    if[not null .u.qs.eod`date;
        .log.error[("End of day %s is still unconfirmed when end of day %s starts: both days are held on the followers; check the leader RDB"; string .u.qs.eod`date; string d)]];
    .u.qs.eod:`date`saver`started`expired!(d; ldr; .z.p; 0b);
    $[null ldr;
        .log.error[("End of day %s has no leader: every RDB holds the day; the next RDB to become eligible is told to save it"; string d)];
        .log.info[("End of day %s fenced: [%s] saves, %d other RDB(s) hold until it confirms"; string d; string .u.RDB_CONNECTIONS[ldr;`procName]; -1+count rdbs)]];
 };

// @desc The leader's confirmation (async from the RDB). ok=1b: relay (.u.eodConfirmed; d) to
// every other alive RDB and close the wait. ok=0b: the saver's save failed — it is demoted and
// marked not ready (it stays out until it reconnects), and the next leader is told to save the
// day from its held snapshot.
.u.eodAck:{[pn;d;ok]
    pn:`$$[10h=abs type pn; pn; string pn];
    me:.u.qs.caller[];
    if[ok;
        others:exec handle from .u.RDB_CONNECTIONS where alive, not handle=me;
        .u.qs.relayConfirm[d; others];
        if[d=.u.qs.eod`date; .u.qs.eod:`date`saver`started`expired!(0Nd; 0Ni; 0Np; 0b)];
        .log.info[("End of day %s confirmed by [%s]: %d other RDB(s) told to release the day"; string d; string pn; count others)];
        :()];
    .log.error[("End of day %s: [%s] reports a FAILED save — demoting it and electing the next leader to save the day from its held rows"; string d; string pn)];
    if[me in key .u.RDB_CONNECTIONS; .u.RDB_CONNECTIONS[me;`ready]:0b; .u.qs.demote me];
    if[d=.u.qs.eod`date; .u.qs.eod[`saver]:0Ni];
    .u.qs.settle[`saveFailed];
 };
.u.qs.relayConfirm:{[d;hs] {[d;h] @[.u.qs.rdbCall[h;]; (`.u.eodConfirmed; d); {.log.warn["Failed to relay the EOD confirmation: ",x]}]}[d] each hs};

// @desc If an end of day awaits a saver who is gone (dead, failed, or there was none), tell the
// current leader to save it from its held rows and make it the saver.
.u.qs.reissueEod:{[]
    d:.u.qs.eod`date;
    if[null d; :()];
    s:.u.qs.eod`saver;
    if[not null s; if[.u.RDB_CONNECTIONS[s;`alive]; :()]];
    ldr:.u.qs.leader[];
    if[null ldr; :()];
    .log.warn[("End of day %s: its saver is gone — telling the new leader [%s] to save it from its held rows"; string d; string .u.RDB_CONNECTIONS[ldr;`procName])];
    if[not @[{.u.qs.rdbCall[x; y]; 1b}[ldr;]; (`.u.endAs; d; 1b); {.log.error["End of day: could not re-issue the day to the new leader: ",x]; 0b}]; :()];
    .u.qs.eod[`saver]:ldr; .u.qs.eod[`started]:.z.p; .u.qs.eod[`expired]:0b;
 };

// @desc The operator's remedy for an end of day no RDB can confirm (the holders' rows were
// written by hand, or the loss was accepted): stop waiting for `d` and tell every alive RDB to
// release it. Never called by the code.
.u.qs.resolveEod:{[d]
    .u.qs.relayConfirm[d; exec handle from .u.RDB_CONNECTIONS where alive];
    if[d=.u.qs.eod`date; .u.qs.eod:`date`saver`started`expired!(0Nd; 0Ni; 0Np; 0b)];
    .log.warn[("End of day %s resolved by the operator: every RDB told to release it"; string d)];
 };

// @desc Housekeeping: an unconfirmed end of day past the timeout is reported once as an error
// (the metric stays up until it is confirmed); nothing is reissued or dropped.
.u.qs.ackOverdue:{[] (not null .u.qs.eod`date) and (.z.p - .u.qs.eod`started) > 1000000j*.u.qs.ackTimeoutMs};
.timer.funcs[`qsEodAck]:{[]
    if[.u.qs.ackOverdue[] and not .u.qs.eod`expired;
        .u.qs.eod[`expired]:1b;
        .log.error[("End of day %s unconfirmed after %d ms: the leader [%s] has not reported its save; the followers keep the day in memory — verify the partition, then .u.eodConfirmed[date] on the holders or .u.endAs[date;1b] on one of them";
            string .u.qs.eod`date; .u.qs.ackTimeoutMs; $[null s:.u.qs.eod`saver; "none"; string .u.RDB_CONNECTIONS[s;`procName]])]];
 };

.metrics.collectors[`tpLeader]:{[]
    raze (
        .metrics.g[`tp_leader_epoch;     "Leadership changes since the TP started (.u.qs.epoch).";.u.qs.epoch];
        .metrics.g[`tp_leader_present;   "1 if an alive RDB holds the leader flag.";not null .u.qs.leader[]];
        .metrics.g[`tp_eod_pending;      "1 while an end of day awaits the leader's confirmation.";not null .u.qs.eod`date];
        .metrics.g[`tp_eod_unconfirmed;  "1 if that wait has exceeded RDB_EOD_ACK_TIMEOUT_MS.";.u.qs.ackOverdue[]]
    )
 };
