# Core Tick Architecture

The hardened basic KDB-X tick architecture, and the only thing a [component](../ARCHITECTURE.md)
may assume exists. It is complete and useful on its own; components attach to it through the
hooks described below without editing any core file.

## In a stack

- **Purpose:** the base tick stack every component attaches to: feeds publish to a tickerplant, an RDB holds today, an HDB holds history, an RTE enriches, and a gateway answers queries over both.
- **External capabilities:** the gateway, `.kxgw.query[target;query]` over q-IPC and the analytics' REST endpoints over HTTP; the tickerplant's `.u.upd`, for external feeds.
- **Qualities:** the baseline the components change. Memory: one RDB holds the whole day until the end-of-day save. Concurrency: one synchronous gateway, one query at a time. Durability: the TP log replays the day after a crash. Security: TLS on every link with `TLS_MODE`.

## Description

Six q processes:

- **Tickerplant (TP)** — receives updates from the feedhandler and distributes them to all subscribers; logs to disk for replay; rolls the day over at midnight
- **Feedhandler (FH)** — runs the publishers in `FH_ANALYTIC_DIR` on a timer and publishes to the tickerplant
- **Realtime Database (RDB)** — subscribes to the catalog's streaming tables, holds today's data in memory, saves to the HDB at end of day
- **Historical Database (HDB)** — serves the on-disk date partitions; reloads on request
- **Real-Time Engine (RTE)** — subscribes to the tickerplant, runs enrichment functions, and publishes derived or transformed tables back to the tickerplant
- **Gateway (GW)** — routes queries to the registered query tiers (`rdb`, `hdb`, and any a component adds) over q-IPC and REST

### Architecture Diagram

![core architecture](../arch/core.drawio.png)

## Usage

### Prerequisites

A licensed KDB-X runtime with `q` on `PATH` and these modules in `$QPATH` (default `~/.kx/mod`):

- [logging](https://github.com/KxSystems/logging) (`kx.log`) — loaded by every process
- [printf](https://github.com/KxSystems/printf) (`kx.printf`)
- [kx.rest](https://code.kx.com/kdb-x/modules/rest-server/overview.html) — the GW's REST listener
- [prom](https://github.com/KxSystems/prometheus-kdb-exporter) 2.x (`prom`) — only with `METRICS_ENABLED=1`,
  for `/metrics`. 2.0.0 is not yet released: until it is, take the `prom/` directory of the commit the
  Docker image pins (`PROM_REPO`, `PROM_REF` in [render/docker/Dockerfile](scripts/render/docker/Dockerfile))

```bash
git clone https://github.com/KxSystems/logging.git /tmp/logging
git clone https://github.com/KxSystems/printf.git  /tmp/printf
mkdir -p ~/.kx/mod/kx
cp /tmp/logging/log.q    ~/.kx/mod/kx/log.q
cp /tmp/printf/printf.q  ~/.kx/mod/kx/printf.q
# metrics only: the prom module, as its own directory
git clone https://github.com/lrich-kx/prometheus-kdb-exporter.git /tmp/prom
git -C /tmp/prom checkout c06ee659792234778f81456c23d5b7df7747be86
cp -R /tmp/prom/prom ~/.kx/mod/prom
export QPATH="$QPATH:$HOME/.kx/mod"     # add to .bashrc / .zshrc
```

Verify with `q -q` and ``.l:use`kx.log`` — a missing module reports `notfound:` plus every path it tried.

The lifecycle scripts need Bash 3.2 or later and run on macOS and Linux. The tests also need
Python 3 and `curl`.

### Configuration

Every setting has its default in [`core/component.q`](component.q) (`.comp.defaults`) or an attached
component's `component.q`; the environment overrides any of them. Your file, passed with `-e`, is plain
`export X=value` lines, only for what you change ([`samples/env/example.env`](../samples/env/example.env)),
sourced before the stack is resolved. `q core/scripts/resolve.q -show settings` lists them all.

Running without `-e` uses the shipped defaults: everything under the checkout, runtime files in
`app/`, ports 5010–5016.

| Variable | Default | Description |
| --- | --- | --- |
| RA_HOME | launch directory | Repository root; every other path is derived from it and is absolute |
| SCHEMA_DIR | `$RA_HOME/samples/schemas` | One or more `.q` files defining the tables (every table starts with `time`, `sym`) |
| CATALOG_FILE | `$RA_HOME/config/catalog.q` | **Required** deployment catalog, see below |
| FH_ANALYTIC_DIR | `$RA_HOME/samples/data/fh-analytics` | `.q` files defining `.fh.upsert.*` publishers for the FH |
| ANALYTIC_DIR | `$RA_HOME/samples/analytics` | `.q` files registering REST endpoints for the GW |
| RTE_ENRICH_FILE | `$RA_HOME/samples/enrichments/enrich-sample.q` | Enrichment definitions loaded by the RTE (`""` to disable) |
| SAMPLE_DATA | `$RA_HOME/samples/data` | Read by the CSV publishers via `getenv` |
| DATA_DIR | `$RA_HOME/app`; `/data` in containers | The root every shared directory defaults under; in containers (`-hostMode service`) the data volume |
| TPLOG_DIR, TPLOG_NAME | `$DATA_DIR/tplogs`, `tpLog` | Tickerplant log directory and file prefix |
| HDB_DIR | `$DATA_DIR/hdb` | Date-partitioned database root |
| PROCESS_LOG_DIR | `$DATA_DIR/proclogs` | Per-process log files, `startup.log`, the stack record (`.stack/`) |
| LOG_LEVEL | `info` | `trace`, `debug`, `info`, `warn`, `error`, `fatal` |
| LOG_STDOUT, LOG_FILE | `0`, `1`; `1`, `0` in containers | Keep console sinks beside the file; `LOG_FILE=0` is console-only, as containers are |
| TICK_PORT, RDB_PORT, HDB_PORT, GW_PORT, FH_PORT, RTE_PORT | 5010, 5011, 5012, 5013, 5014, 5016 | Process ports (GW serves q-IPC and REST on one port) |
| FH_TIMER | 60000 | Feedhandler publish interval, ms |
| QUERY_TIMEOUT | 60 | `-T` per-query timeout on RDB and HDB, seconds |
| TP_RECONNECT_MS | 2000 | RDB and RTE reconnect cadence while the TP is unreachable: the housekeeping period is lowered to it on disconnect and restored on reconnect (floor 250) |
| RDB_EOD_PRIORITY, RDB_EOD_PRIORITY_<procName> | by role | End-of-day priority the RDB announces to the TP (lower wins; `leader` 0, `follower` 100, component roles null = never elected); only an electing TP extension (query-scaling) uses it. `-eodPriority n` on the q line beats both |
| RDB_EOD_ACK_TIMEOUT_MS | 300000 | Under a fencing TP (query-scaling): how long a held end of day waits for the leader's confirmation before the wait is reported (`rdb_eod_unconfirmed`); the rows are never dropped by it |
| GW_RECONNECT_MS | 5000 | GW reconnect cadence while a query tier has no live connection: the same scheme, so a restarted RDB/HDB is served again within seconds rather than on the 60 s tick (floor 250) |
| REALTIME_PERSIST | 1 | `0` = ephemeral: no tplog, no end-of-day save |
| TLS_MODE, TLS_HOST, SSL_* | 0 | TLS listener mode and peer addressing, see `core/utils/tls.q` |
| METRICS_ENABLED | 0 | `1` serves `/metrics`, `/health`, `/ready` on every process port |

#### The deployment catalog

`config/catalog.q` is required by every process and validated before it starts. It states, for
every table in `SCHEMA_DIR`, which query tiers may serve it, whether it is written as date
partitions, whether the RDB streams it, and (empty tier list) whether it is a staging table that
rides the tickerplant only:

```q
.catalog.tiers:`rdb`hdb;                      / a component appends its own tier (e.g. `idb)
.catalog.placement:(!) . flip (
    (`energyRaw;        `symbol$());          / staging: FH -> TP -> RTE -> energy
    (`energy;           `rdb`hdb);
    (`weather;          `rdb`hdb);
    (`weatherHeatIndex; `rdb`hdb));
.catalog.partitioned:`energy`weather`weatherHeatIndex;   / must include `hdb
.catalog.streaming:  `energy`weather`weatherHeatIndex;   / must include `rdb
```

The RDB subscribes to `streaming` and saves `streaming inter partitioned` at end of day; the
HDB presents the `date` partition column on `partitioned` tables and never shows staging
tables; the GW accepts only catalog tiers. A catalog that disagrees with the schema files, uses
an unregistered tier, or marks a staging table as streaming stops the process with a message
naming the table. Generate a starting point from your schemas:

```bash
q core/utils/catalog-gen.q -schemaDir samples/schemas > config/catalog.q
```

### Start

```bash
$ ./core/scripts/startup.sh                     # shipped defaults
$ ./core/scripts/startup.sh -e .env -s 2        # your config, 2 secondary threads per process
$ ./core/scripts/startup.sh -e .env -c query-scaling -m 2   # attach components; -m sizes the ones that scale
$ ./core/scripts/startup.sh -e .env -c all -n   # dry run: validate, print what would start, start nothing
  Started TP           [5010]
  Started HDB          [5012]
  Started FH           [5014]
  Started RTE          [5016]
  Started RDB          [5011]
  Started GW           [5013]
  [OK]   TP
  ...
```

"Started" only means the fork succeeded, so startup waits for every port, then reports each process
and exits non-zero if any died during initialisation; the live processes are left running and
listed. Before anything is launched it refuses (exit 1) an `-m` that is not a positive integer, a
`-c` name that is unknown, a template (`_*`), `deploy` or part of a `requires` cycle, a stack of
this checkout already running on the configured ports, and a port held by another process.
Components are attached with `-c name[,name]` (see [ARCHITECTURE.md](../ARCHITECTURE.md)); `-m` is
the scale handed to components that scale (`RA_SCALE`: an explicit `-m` always wins, otherwise 1),
and `-n` runs every check and prints what would start without starting it. `startup.sh`,
`shutdown.sh` and `restart.sh` are `stack.sh up`, `down` and `restart` under their older names;
the resolved stack is installed in `$PROCESS_LOG_DIR/.stack` so `restart.sh`, `monitor.sh`,
`shutdown.sh` and the component scripts know the running stack. The next `up` resolves again from
its own options and never reads that record.

### Stop

```bash
$ ./core/scripts/shutdown.sh -e .env
  Watchdog paused (app/proclogs/.monitor-paused); up clears it
  Killed GW           [118671]
  ...
```

Shutdown stops only q processes launched from this checkout by this user whose `-procName` and
configured port match, so another stack on the same host is never touched. Pass the same `-e`
file used at startup.

### Restart one process

```bash
./core/scripts/restart.sh GW -e .env
./core/scripts/restart.sh RDB -e .env
```

The process name and the options may come in any order (`restart.sh -e .env RDB` works), and a
relative `-e` is resolved against the directory you run the script from. The GW reconnects to a
restarted database on its own: when a tier's handle drops it lowers its timer to
`GW_RECONNECT_MS` (default 5000 ms) and restores the 60 s housekeeping period once every tier
answers again; `.kxgw.reconnect[]` forces a retry at once. A restarted RDB replays the
tickerplant log. After `restart.sh TP` the
RDB, RTE and FH reconnect on their own: the RDB and RTE lower their housekeeping timer to
`TP_RECONNECT_MS` (default 2000 ms) while the tickerplant is unreachable and restore it on
reconnect, so both are resubscribed within a few seconds, and the RDB replays the day's log.
The RTE does not replay, so raw rows the TP received while the RTE was disconnected are never
enriched (the raw tables in the TP log are complete); keep TP restarts to quiet periods.

### Watchdog

```bash
./core/scripts/monitor.sh -e .env          # relaunch anything dead (cron: */1 * * * *)
./core/scripts/monitor.sh status -e .env   # read-only report, exit 1 if anything is down
```

The watchdog takes the stack from the record startup installed (`$PROCESS_LOG_DIR/.stack`), holds a lock so overlapping
runs never double-launch, and honours the pause flag shutdown leaves behind.

### Other scripts

| Script | Purpose |
| --- | --- |
| `core/scripts/rotate-logs.sh -e .env [--keep-days N] [--tp-keep-days N]` | Delete old process and tickerplant logs (BSD and GNU `date`) |
| `source core/scripts/fh-timer.sh; start_fh_timer / stop_fh_timer` | Pause and resume publishing without restarting the FH |
| `core/scripts/makeCerts.sh` | Generate a CA, server and client certificate set for `TLS_MODE` |

## Data flow

### Feed

The FH loads every `.q` file in `FH_ANALYTIC_DIR` and, on each tick, runs every niladic
function in the `.fh.upsert` namespace under protected evaluation (one failing publisher never
stops the others). A publisher reads its source and publishes column-major rows:

```q
.fh.upsert.myFeed:{[] rows:...; neg[TP_H] (".u.upd"; `energyRaw; value flip rows)};
```

The shipped `publish-synthetic.q` publishes one `energyRaw` reading and one `weather`
observation per tick; `samples/data/fh-analytics-csv/` is a CSV-backed alternative. A lost TP
connection is re-dialled on the next tick.

### Enrichment: two conventions, one API

**Registered (additive).** Define a global function and register it against a source table.
The source is published final by the feed and persisted as is; the enrichment adds a derived
table beside it:

```q
addHeatIndex:{[data] .rte.pub[`weatherHeatIndex; select time, sym, dateTime, heatIndex:calcHeatIndex'[temp;humidity] from data]};
.rte.addEnrichment[`addHeatIndex; `weather];
.rte.addSubscription[`weather; `];
```

**Raw/final (transform in flight).** For every schema table `<X>Raw` whose sibling `<X>` exists,
the RTE subscribes to `<X>Raw`, applies `.rte.enrich.<X>` if defined (identity otherwise) and
publishes the rows to `<X>` in schema column order. No registration call; the catalog marks
`<X>Raw` as staging so the RDB never subscribes to or saves it:

```q
.rte.enrich.energy:{[data] update timeWindow:`time$900000*(`int$`time$time) div 900000 from data};
```

An enricher that returns `(::)` drops the batch. Both conventions are built on the same
registration API and both run in the shipped sample. Definitions live in `RTE_ENRICH_FILE`, or
are registered over IPC at runtime (`h (`.rte.addEnrichment; `myEnrich; `weather)`).

### End of day

At midnight (or on `.u.endofday[]`) the TP rotates its log and broadcasts `.u.end`. The leader
RDB (`MAIN_FLAG`) runs `.rdb.eod`: it saves the catalog's persisted tables as a date partition
under `HDB_DIR`, clears memory, and reloads every HDB registered with the TP
(`.rdb.reloadHdbs`); every other RDB runs `.rdb.eodClear`. Each HDB registers itself with the TP
(`-tpPort`, `.u.registerHdb`) when it starts, and again if the TP restarts, so an HDB added later
is reloaded too, by whichever RDB leads. With the core TP
alone the RDB's own role decides the flag (the registry records what it asked for); a TP
extension that elects (query-scaling) sends `.u.endAs[date;isLeader]` instead, and the RDB
then holds the closing day until the leader confirms (see the component). A table that is
empty at end of day is written only if its partition does not already
exist, so a partition written by another loader is never truncated. Before the reload signal
the RDB runs `.rdb.fillPartitions[HDB_DIR]`: every date partition gets an empty splay for each
catalog-partitioned table it lacks (schema from the latest partition that holds the table, sym
file untouched, existing table dirs never touched), so a partition another writer created with
only some of the tables cannot make `hdb` queries fail with `No such file` once the HDB takes
its table list from the latest date. A failed save is logged as `END OF DAY SAVE FAILED`, keeps
the rows in memory and sets `.rdb.eodFailed` (metric `rdb_eod_failed`). With
`REALTIME_PERSIST=0` nothing is written.

The day the TP is on is durable state, not the wall clock. On boot the TP takes its date from
the newest `<TPLOG_NAME><yyyy.mm.dd>` log in `TPLOG_DIR` when that log is dated today or later,
and from the calendar otherwise (`.u.bootDate` in `core/src/tick.q`). So a TP restarted after a
forced `.u.endofday[]` resumes the post-EOD day and its log instead of reopening the day the RDB
has already saved (which would make the RDB replay a day already on disk and drop the post-EOD
rows from memory); a first start, a restart the same day and a restart after midnight behave as
before (today's log, reopened or new). To put a TP back on the calendar date after a forced end
of day, stop it and move the later-dated log out of `TPLOG_DIR` first.

## Querying

### q-IPC

```q
gwh:hopen 5013
gwh ".kxgw.tiers[]"                                    / `rdb`hdb — components add tiers
gwh (`.kxgw.query; `rdb; "select from energy")
gwh (`.kxgw.query; `hdb; "select from energy where date=.z.d-1")
gwh (`.kxgw.query; `all; "select from energy")          / every tier: `rdb`hdb!(...)
gwh (`.kxgw.query; `all; `rdb`hdb!("select from energy"; "select from energy where date=.z.d-1"))
```

`all` fans out over every registered tier and returns a dictionary keyed by tier in
registration order, so a caller never needs to know how many tiers are attached. With a
`tier!query` dictionary each named tier runs its own query (keys must be registered tiers).
A tier with no live connection contributes `` `error`msg!("No available RDB";"") `` in its slot;
the other tiers still answer. Every error is returned as an `` `error`msg `` dictionary, never
thrown — an unknown target as `` `error`msg!("Unknown target: x; expected one of ...";"") ``, a
tier failure as `` `error`msg!("RDB query failed";"type") ``. The query-api component's
`.api.*` entry points follow the same contract: a validation failure comes back as
`` `error`msg!(text;"") ``, so a direct caller checks `` `error in key r `` whatever failed. The
one exception is a signal raised inside a `.kxgw.queryThen` continuation, which reaches the
client as that error text (see [CONTRIBUTING.md](../CONTRIBUTING.md)). See
[`samples/endpoints-examples.q`](../samples/endpoints-examples.q).

### REST

The GW serves the endpoints registered by the analytics in `ANALYTIC_DIR`. The samples expose
`/energy/{rdb,hdb,meta}` and `/weather/{rdb,hdb,meta}` (and `/…/idb`, which answers with an
error body until the intraday-writedown component is attached):

```bash
curl "localhost:5013/energy/rdb?s=BLOWER78_1"
curl "localhost:5013/energy/hdb?d=2026.05.06"
curl "localhost:5013/energy/meta"
```

A missing required parameter is HTTP 400; an unknown path is 404. Handlers call
`.restgw.query` (`.kxgw.query` whose error dictionary is signalled with a class tag, so kx.rest
answers with the class's status instead of a 200 carrying the dictionary) and register through
the `.endpoints` namespace — see
[`samples/analytics/energy-analytics.q`](../samples/analytics/energy-analytics.q) for the format.
Typed parameters are guarded with `.restgw.require[name;type;value]` (kx.rest casts an
unparseable literal to the typed null; the guard turns `?t1=garbage` or `?d=notadate` into a
400 instead of a 200 with rows). The mapping, shared with the query-scaling adapters through
[`core/utils/rest.q`](utils/rest.q), is one JSON body `{"code","text","details"}` with the tag
first in `details`:

| Class | HTTP | `text` | `details` tag | Examples |
| --- | --- | --- | --- | --- |
| validation | 400 | `bad_request` | `BAD_REQUEST:` | unknown target or tier, unknown table or column, malformed typed parameter, table not placed on the target |
| unavailable | 503 | `service_unavailable` | `UNAVAIL:` | `No available HDB`, router or gateway not connected, no workers |
| busy | 503 | `busy` | `BUSY:` | query-scaling queue full |
| timeout | 504 | `gateway_timeout` | `TIMEOUT:` | request or database timeout |
| query failed | 500 | `query_failed` | `QUERY:` | `HDB query failed: nosuchtable` |
| cancelled | 500 | `cancelled` | `CANCEL:` | client disconnected mid-request |

An `all` result where every tier failed is signalled with the common class (500 when the
classes differ); one where only some tiers failed is a 200 with the error dictionary in the
failed tier's slot. A handler may also signal `"BAD_REQUEST: ..."` itself.

## Extension points

Components attach only through these; none of them requires editing a core file.

| Process | Hook | Purpose |
| --- | --- | --- |
| all | `-ext f [f…]` / `RA_EXT_<PROCNAME>` | Extension files loaded at the process's extension point (after its definitions, before its first connect/boot and before its timer) |
| all | `-extAll f` / `RA_EXT_ALL` | Catalog files (a component's `.comp.catalog`) loaded in every process right after the catalog, before validation (for `.catalog.addTier`, validators) |
| all | `.timer.funcs[`name]` | Timer functions, each protected |
| all | `.hooks.pc[`name]:{[h] …}` | Named `.z.pc` chain |
| all | `.metrics.collectors[`name]` | Prometheus collectors |
| all | `.sub.add[name;opts]`, `.sub.extend[name;table;syms]`, `.sub.remove[name]`, `.sub.status[]`, `.sub.h[name]`, `.sub.connect[name]` / `.sub.reconnect[name]` (`core/utils/sub.q`, core 1.4.0) | The shared TP subscriber: connect with retries, `.u.sub` semantics, replay of the day's TP log without gap or duplicate (`replay` `log` default, `none`, `custom`; skipped with a reason on a `-noPersist` TP or an unreachable log), one reconnect timer entry at the `TP_RECONNECT_MS` cadence, the root `upd` routed by subscription, `.u.end` chained to `onEnd`, the `sub_*` metrics. The RTE runs on it; the RDB roles do not yet |
| TP | `.u.hooks.sub`, `.u.broadcast[fn;args;handles]`, `.u.RDB_CONNECTIONS` / `.u.regRDB[pn;spec]` / `.u.rdbReady[pn]` / `.u.eodAck[pn;date;ok]`, `.u.hdbs` / `.u.registerHdb` / `.u.hdbList` | Post-subscription hooks, generic relay, the RDB registry (role, end-of-day priority, readiness, leader flag; `spec` is the legacy boolean or a `role`priority(`leader) dictionary), the readiness mark an RDB sends after its replay, and the leader's end-of-day confirmation (a no-op on the core TP). A TP extension wraps `.u.regRDB` / `.u.rdbReady` to elect and replaces `.u.end` / `.u.eodAck` to fence end of day (query-scaling's does); the RDB adopts the flag the TP records. The HDB registry is the list of HDBs the leader reloads at end of day |
| RDB | `-role`, `-eodPriority` / `.rdb.eodPriority`, `.rdb.eod`, `.rdb.eodClear`, `.rdb.eodPast`, `.rdb.hooks.eod`, `.rdb.hooks.afterReplay`, `.rdb.reloadHdbs`, `.rdb.fillPartitions[root]`, `.rdb.eodFailed`, `.rdb.replayOk`, `.rdb.tpDate`, `.rdb.held` / `.rdb.eodConfirmed[date]`, `.u.endAs[date;isLeader]` | Role flag and the end-of-day priority it announces (null = never elected); the LEADER's end-of-day action (replaceable; called only when this RDB owns the save), the follower action, the save of a day that closed before this RDB connected (default refuses); hooks; reload every HDB registered with the TP; partition fill for a replacement EOD (call it after writing and before the reload signals; core 1.2.0); the date of the last failed save (null when none); whether the current connection's replay succeeded; the TP's day; the days held for a fencing TP and their release; the fenced entry point (core 1.3.0) |
| HDB | `.hdb.reload` / `.hdb.refresh`, `.hdb.hooks.afterLoad`, `.hdb.capabilities`, `.hdb.indexList`, `.hdb.tmo.disarm/restore` | Reload hooks, capability flags, index advertisement, long-operation timeout handling |
| GW | `.kxgw.addTier`, `.kxgw.addTarget` (GW-local target), `.kxgw.addRoutedTarget` (routed target), `.kxgw.dispatch`, `.kxgw.queryThen[target;query;cb]` / `.kxgw.dispatchThen`, `.kxgw.deferred` / `.kxgw.isDeferred`, `.kxgw.reply` / `.kxgw.final`, `.kxgw.addEntryPoint[name]` / `.kxgw.entryPoints`, `.kxgw.targets`, `-noRest` | Tiers; extra targets whose handler runs in the GW under every dispatch strategy (local) or is sent to a dispatch-replacing component's workers (routed: the handler is then only the synchronous fallback and the workers need an executor); replaceable dispatch strategy; the continuation form of a query (core 1.2.0: `cb[result]` is the reply, chains allowed, synchronous in the core and suspended under query-scaling) with its replaceable strategy and the marker a deferring strategy returns; one function every result passes through once on its way to a client, sync or deferred (core 2.1.0: the value of the outermost `.kxgw.query` / `.kxgw.queryThen`, and what a deferring strategy resumes the client with), and the wrapper that applies it; the registry of functions whose return value is the `.kxgw.query` result they end in (only a direct call of one of these is suspended by a deferring strategy); REST off-switch |
| catalog | `.catalog.addTier`, `.catalog.roles`, `.catalog.validators` | Tier and role registration, component rules |
| contract | `.comp.roles`, `.comp.extend` in `components/<name>/component.q`, and the `@needs` in its scripts' qdoc (generated into `needs.q`) | Own processes, extra args, extension files, per-process environment, readiness ([ADDONS.md](../ADDONS.md)) |

## Logging

Every process logs through `kx.log` to `PROCESS_LOG_DIR/<procName>_<datetime>.log`, rolled
daily; `startup.log` collects stdout/stderr from launches. The log file is opened before the
console sinks are dropped, so a failed open or rollover never leaves a process silent. Set
`LOG_STDOUT=1` to keep console output beside the file (container log collectors) or
`LOG_FILE=0` for console only. `LOG_LEVEL` applies to all processes; `-logLevel` on one launch
line overrides it for that process.

## Metrics

With `METRICS_ENABLED=1` every process serves Prometheus text at `/metrics`, liveness at
`/health` and readiness at `/ready` on its existing port (no sidecar). The exposition is the
[`prom`](https://github.com/KxSystems/prometheus-kdb-exporter) module's; `core/utils/metrics.q` keeps the
routes and the collector registry (`.metrics.collectors`) and hands prom every sample at scrape time.

- **Role metrics** carry the prefix `kdb_tick_` (`METRICS_PREFIX`) and a `proc` label; each process adds
  its own collectors (TP message counts, subscribers and current date `tp_day`, RDB row counts and leader
  flag, HDB partitions and capabilities, GW tiers, live connections and client queries `gw_queries_total`,
  FH and RTE connectivity). A gauge series a collector stops reporting is gone from the next scrape. A
  counter (`.metrics.c`, `.cl`) reports the running total the process keeps; each scrape adds the change,
  and a total that falls (the TP's counts at end of day) adds the new total, so the counter never goes down.
- **Process metrics** are prom's, without the prefix: `memory_*`, `kdb_syms_*`, `kdb_handles_total`,
  `process_start_time_seconds`, `kdb_info`. `up`, `uptime_seconds`, `start_time_seconds`, `build_info` and
  the timer gauges stay under the prefix.
- **Request metrics** come from prom's wrappers on `.z.po`, `.z.pc`, `.z.pg` and `.z.ts`
  (`kdb_sync_total`, `kdb_sync_histogram_seconds`, …), with buckets from 100 µs to 5 s
  (`PROM_REQUEST_BUCKETS`) and the request summaries off (`PROM_REQUEST_SUMMARIES=1` turns them on).
  `.z.ps` is never wrapped: it is the TP's and the RDB's ingest path.

Without prom on the module path a process still starts and serves `/health` and `/ready`; `/metrics`
answers 503 and the log says why.

## Testing

```bash
python3 core/tests/run_e2e.py            # disposable stack on free ports through the lifecycle scripts
```

The harness creates a temporary data directory and env file, checks the fail-loud
configuration paths (missing catalog, catalog/schema disagreement, unregistered tier, missing
extension), starts the stack with `startup.sh`, runs `core/tests/e2e-test.q` (which runs
`api-test.q` and `rest-test.q`), then checks `shutdown.sh` scoping, the watchdog pause flag and
`monitor.sh status`. Results land in `core/tests/e2e-results/`. The q suites can also be run
against a live stack:

```bash
q core/tests/e2e-test.q -gwPort 5013 -tpPort 5010 -fhPort 5014 -rtePort 5016 -procName e2e [-envFile /abs/.env]
q core/tests/api-test.q -gwPort 5013 -procName api-test
q core/tests/rest-test.q -gwPort 5013 -procName rest-test
```

**The e2e advances the tickerplant date and rotates its log — use a disposable stack, never
one holding data you need.**

```bash
python3 -m unittest discover -s tests -p 'test_launcher.py'     # the lifecycle scripts, no stack (~1 s)
```

`tests/test_launcher.py` checks the lifecycle scripts without a stack: every script parses
under bash, the wrappers refuse bad arguments before anything starts, `stack.sh` refuses a
`-m` that is not a positive whole number, a relative `-e` is read from the caller's directory,
`mcp.sh` requires an action, and the resolver warns when `-scale` has nothing to scale. The
refusals that need the resolver or a running stack are tested there:
`tests/resolver/negative.sh` (`-c deploy` / `-c _*`, `requires` cycles) and
`tests/resolver/bash-runner-live.sh` (`[UP]`, `[BUSY]`, `down` with nothing installed,
`startup.sh -n`).

## Appendix

### Directory tree

```
core/
├── README.md
├── scripts/
│   ├── resolve.q  render.q    the resolver and the Compose/Helm renderers
│   ├── stack.sh               the bash runner (up, down, status, restart, print, env)
│   ├── startup.sh  shutdown.sh  restart.sh  monitor.sh  rotate-logs.sh  fh-timer.sh  makeCerts.sh
├── src/
│   ├── tick.q  u.q  rdb.q  hdb.q  fh.q  rte.q  gw.q  client.q
├── tests/
│   ├── api-test.q  rest-test.q  e2e-test.q  run_e2e.py
│   ├── fixtures/gw-local-target.q  gw-local-target-test.q   (GW target routing, run by components/query-scaling/tests/run_routing_e2e.py)
└── utils/
    ├── main.q  catalog.q  catalog-gen.q  hooks.q  logging.q  metrics.q  rest.q  sub.q  timer.q  tls.q
```

### Runtime tree

```
app/
├── hdb/
│   ├── 2026.05.06/
│   │   ├── energy/           sym time timeWindow consumption
│   │   ├── weather/          sym time dateTime temp humidity precipitation windSpeed
│   │   └── weatherHeatIndex/ sym time dateTime heatIndex
│   └── sym
├── proclogs/
│   ├── GW_<datetime>.log  RDB_<datetime>.log  ...  startup.log  .stack/
└── tplogs/
    └── tpLog<date>
```

### Sample data

The structured samples are energy-consumption and weather CSVs; the unstructured sample is the
DUKES energy statistics PDF (used by the dual-mode component).

- https://www.kaggle.com/datasets/vitthalmadane/energy-consumption-time-series-dataset/data?select=KwhConsumptionBlower78_1.csv
- https://www.kaggle.com/datasets/prasad22/weather-data
- https://www.gov.uk/government/statistics/energy-chapter-1-digest-of-united-kingdom-energy-statistics-dukes
