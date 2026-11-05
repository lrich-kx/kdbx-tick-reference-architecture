// @kind extension
// @name components/query-scaling/src/tp-ext.q
// @fileoverview Adds RDB leader failover to the tickerplant: when the leader RDB's connection closes,
// it promotes the first live follower (-role follower) by setting its MAIN_FLAG, so that follower owns
// the end-of-day save. A restarted leader registers as a leader again, so two RDBs then save the same
// partition (the last write wins).
// @see .u.failoverRDB
// @see components/query-scaling/README.md

.u.failoverRDB:{[h]
    if[not h in key .u.RDB_CONNECTIONS; :()];
    row:.u.RDB_CONNECTIONS h;
    if[not row`leader; :()];
    .log.warn[("Leader RDB [%s] disconnected — looking for a follower to promote"; string row`procName)];
    .u.RDB_CONNECTIONS[h;`leader]:0b;
    cands:exec handle from .u.RDB_CONNECTIONS where alive, not handle=h;
    cands:cands where `follower=@[;".rdb.role";`]each cands;
    if[0=count cands; .log.error["No alive follower RDB to promote — end-of-day has no owner until an RDB reconnects"]; :()];
    newH:first cands;
    r:@[{[h] h (set;`MAIN_FLAG;1b); 1b}; newH; {.log.error["Failed to promote follower: ",x]; 0b}];
    if[r;
        .u.RDB_CONNECTIONS[newH;`leader]:1b;
        .log.warn[("Promoted [%s] to leader RDB"; string .u.RDB_CONNECTIONS[newH;`procName])]];
 };
.hooks.pc[`rdbFailover]:.u.failoverRDB;
