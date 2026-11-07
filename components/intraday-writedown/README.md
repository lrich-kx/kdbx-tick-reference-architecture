# Intraday writedown

Bounds the realtime database's memory and its data-loss window by flushing today's data to
disk every few minutes, and keeps queries off the writedown path. It is the `tick-x`
configuration of this repository re-expressed as a pluggable component: attach it to the core
and you have tick-x; detach it and you have the core.

## In a stack

- **Purpose:** bounds the RDB's memory and data-loss window by flushing today's data to disk every few minutes, and keeps queries off the writedown path.
- **External capabilities:** the `idb` tier on the gateway: today's flushed rows, so all of today is `rdb` plus `idb`.
- **Qualities:** Memory: the writedown RDB holds at most one flush interval; the chained RDB doubles the realtime footprint. Durability: a crash loses at most one flush interval. Concurrency: queries never wait on a writedown. I/O: continuous, every interval.

## Value to the system

In the core, one RDB ingests, serves queries and does the whole day's writedown at midnight.
Its memory grows all day, a crash at 3pm loses the day's buffer (only the tickerplant log saves
you), every query competes with ingest, and end of day is one big `.Q.hdpf` from RAM.

With this component attached:

- **Query path never blocks on writedown.** A dedicated chained RDB serves the `rdb` tier and
  never touches disk; the writedown RDB never serves a query.
- **Bounded RDB memory.** The writedown RDB sheds everything older than `FLUSH_INTV_MIN` on
  every flush, so the same process absorbs a higher message rate or a longer day.
- **Tighter data-loss window.** A writedown RDB crash loses at most one flush interval;
  everything older is already durable under `IDB_DIR/today/`.
- **Cheaper end of day.** A sorted merge of int-partitions already on disk instead of a
  one-shot save of the whole day from memory.

Costs: two more processes (the chained RDB doubles the realtime memory footprint because both
subscribe to the TP), doubled TP fan-out, continuous disk I/O every flush interval, a
three-tier query model (`rdb` holds only the un-flushed tail; "all of today" is `rdb` +
`idb`), and four more settings. Do not attach it for a low-volume demo whose overnight
writedown comfortably fits the window.

## What it adds

| | Core alone | With intraday-writedown |
| --- | --- | --- |
| Processes | 6 (TP, RDB, HDB, FH, RTE, GW) | 8: + **IDB**, **CHAINED_RDB**; the RDB is the *writedown* RDB (`-role writedown`) |
| Query tiers | `rdb`, `hdb` | `rdb` (chained RDB, un-flushed tail), **`idb`** (flushed today), `hdb` |
| Writedown | once per day at EOD | every `FLUSH_INTV_MIN` minutes to int-partitions + EOD merge |
| Runtime directories | `app/tplogs`, `app/hdb`, `app/proclogs` | + `app/idb/today/<i>/<table>/` and `app/idb/.watermark` |
| Configuration | core settings | + `IDB_DIR`, `IDB_PORT`, `CHAINED_RDB_PORT`, `FLUSH_INTV_MIN` |

## How it attaches

Nothing in `core/` is edited. `component.q` declares:

- a replacement for the core's `RDB` role: the same `rdb.q` with `-role writedown`, no longer
  providing `rdb`, extended with `src/rdb-writedown.q` through `RA_EXT_RDB` (reassigns `.rdb.eod`,
  adds the flush timer, registers `.rdb.hooks.afterReplay`);
- an **IDB** the writedown RDB waits for, so the first flush signal lands on a live
  IDB, and a **CHAINED_RDB** after the core (the core `rdb.q` with `-role chained` and
  `src/rdb-chained.q`);
- attaches `src/tp-ext.q` to the TP (`.u.regShed`, `.u.broadcastWatermark` on top of
  `.u.broadcast`, cleanup on `.hooks.pc`);
- the GW's `rdb` tier finds the CHAINED_RDB (the only role that provides the `rdb` capability), and `src/gw-ext.q`,
  which calls `.kxgw.addTier[`idb; …]`;
- `src/catalog-ext.q` in every process (`.comp.catalog`, `RA_EXT_ALL`): `.catalog.addTier[`idb]`
  and placement of every persisted table on `idb`, so the shared catalog needs no edit.

```bash
./core/scripts/startup.sh -e .env -c intraday-writedown
./core/scripts/restart.sh IDB -e .env          # or CHAINED_RDB, RDB, ...
```

## Mechanics

### Intraday flush

```
                          ┌─> CHAINED_RDB ─ sheds time < W ─> (serves `rdb`: un-flushed tail)
TP ─(sub)─┬─> RDB ─ flush ─┼─> <IDB_DIR>/today/<i>/<table>/ ─ reload ─> IDB ─> (serves `idb`: flushed)
          │   every N min  │
          │               └─ watermark W (flush cutoff) ─ relayed via TP ─> CHAINED_RDB
          └ EOD: RDB merges int-partitions into <HDB_DIR>/<date>/, signals HDB.reload[]
```

Every `FLUSH_INTV_MIN` minutes the writedown RDB writes rows older than `now - FLUSH_INTV_MIN`
(UTC, the feed's clock) for every catalog-persisted table to a fresh int-partition under
`<IDB_DIR>/today/<i>/`, drops them from memory, persists the watermark atomically, signals the
IDB to reload, and relays the watermark to the chained RDBs through the TP.

### Flushed watermark

The `rdb` and `idb` tiers are kept **disjoint** by one watermark `W`: every row with
`time < W` is on disk. The relay goes through the TP so it rides the same ordered connection
as the data: the chained RDB has provably received every to-be-shed row before it is told to
shed. A periodic backstop re-reads the watermark file in case a push was missed. `W` is also
the floor of the flush itself, so a restart, log replay or re-delivery never re-flushes rows
already persisted. `W` is reset when staging is cleared at end of day.

Query consequence: `rdb` returns only the most recent rows. "All of today" is `rdb` + `idb`,
which the `all` target returns as one dictionary without double counting.

### End of day

The writedown RDB flushes the remaining rows as the final int-partition, merges every
int-partition into a sorted `p#sym` date partition under `HDB_DIR`, removes the staging dir
and the watermark, and tells every HDB peer and the IDB to reload. The chained RDB clears
memory only.

## Composed with

- **query-scaling**: the stack starts and the IDB becomes a third peer of every query
  worker, so `all` through the router is keyed `rdb`idb`hdb`. The replicas are query-scaling's
  follower RDBs, and this component extends them with `rdb-writedown.q`, so every writer of the HDB
  and the staging directory runs the same code. Until the TP promotes one, a follower sheds to the
  watermark as the chained RDB does, so a worker's `rdb` and `idb` tiers never overlap; once promoted
  it flushes from the watermark on disk and merges the int-partitions at end of day.
- **batch-ingest**, **dual-mode**: no interaction with the flush path; both write and read
  date partitions on the HDB.

## Trade-offs

Failure modes, all recoverable without data loss or duplication:

- Writedown RDB dies mid-flush: at most a partial int-partition; on restart it continues the
  partition sequence and the watermark prevents re-flushing. A partial dir is harmless.
- IDB is down when signalled: it keeps its stale view until the next signal or its restart,
  which reloads every int-partition.
- Chained RDB falls behind: queries are briefly stale; both catch up (independent subscribers).

When to pick it: high publish rate, a query-latency SLA, intraday durability, and the budget
for two more processes.

## Testing

```bash
python3 components/intraday-writedown/tests/run_e2e.py
```

Runs core + this component on free ports with `FLUSH_INTV_MIN=1` and a 1-second feed (two to
three minutes, mostly waiting for flushes): three tiers and `all`, registries (leader, shed
relay, catalog placement), the first flush (int-partition, watermark, disjoint tiers, chained
RDB shed), the core `api-test.q`, restarts of the writedown RDB, IDB and chained RDB, end of
day equal to closing `rdb` + `idb` with both tiers empty and staging cleared, and the REST
suite with `-tiers rdb,idb,hdb`. Needs only the core.

## Diagram

![intraday-writedown](../../arch/intraday-writedown.drawio.png)

Generated from `arch/fragment.drawio` by `arch/compose.sh`.
