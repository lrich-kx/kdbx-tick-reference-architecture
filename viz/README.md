# Stack Visualizer

Draws a stack from what the resolver writes about it. It reads `stack.json` (ADDONS.md, Outputs) and never
composes, starts or stops anything.

![The iw stack, with RDB selected](docs/iw.png)

- **Instances** are cards: name, role, port, script, and a badge when the instance is exposed.
- **Needs** are edges, one per pair of instances, coloured by the need's flow (the last word of its `@needs`,
  [ADR 0003](../adr/0003-flow-on-the-need.md)): `pull` carries data from the provider to the needer, `push`
  from the needer to the provider, `both` both ways, and `register` (dotted) no data. Arrowheads point where
  data arrives. Clicking an edge lists each need on it with its flag and the capability's meaning.
- Which provider fills a need is read from the needer's command line: the port after the need's flag.
- **Shared directories** are drums, with solid edges from their writers and dashed edges to their readers.
- **Scaled roles** (`HDB_N`, `QP_N`) are one stacked card that expands to its instances.
- **Provenance**: a card has a badge per component that added it (gold), replaced an earlier component's role of
  that name (magenta, `replaces` in stack.json) or extended it (outlined `+`). What core adds carries no badge, so a
  badge always marks something a component changed. The highlight menu dims everything a component did not touch.
  An add-on (a component attached with `-x`, a key of stack.json's `addons`) is marked apart from the repository's
  components: its badges are black tags, the instance panel labels it, the highlight menu lists it under Add-ons,
  and each shows the directory it came from (on hover, and in the panel).
- **Panels**: an instance's command line (each flag linked to its edge), its files in load order, the settings it
  reads and its readiness check; a file opens in the code panel, its source beside its own qdoc.
- **Deployment view**: Compose, Helm, systemd or supervisord, as `render.q` rendered the stack (its `units.json`):
  each instance in its unit, each shared directory as its volume, what is published, framed by the project, release
  or target.
- **Simulation**: a clock over any stack view, with synthetic rows moving along its edges (below).
- **Refusals**: a stack the resolver refuses is drawn from its `refusal.json`, the rows resolved before the refusal,
  with what it refused marked in red (the writers of one directory, or an unmet need as a dangling edge). A refused
  add-on (written against another core major, a stale `needs.q`, no `component.q`) is left out by the resolver, so
  the rest of the stack is drawn with the add-on as a red card beside it: its name, the kind of refusal, the reason,
  and the fix, which for a stale `needs.q` is the resolver's `core/scripts/catalog.sh <dir>` line with a copy button.

## Running it

Needs Node 20 or later and a q with the qdoc parser on its module path.

```bash
Q=~/.kx/bin/q viz/scripts/resolve-stacks.sh     # resolve and render every root stack into viz/public/stacks/
npm --prefix viz install
npm --prefix viz run dev                        # http://localhost:5173/?stack=iw (&select=RDB opens on a card)
npm --prefix viz test                           # the model's tests, against the resolved root stacks
npm --prefix viz run build                      # a static site in viz/dist
```

`resolve-stacks.sh` writes, per root stack, `stack.json` (or `refused.txt` and `refusal.json`), `sources.json`
(`scripts/sources.q`: each instance's files and their parsed qdoc), `schemas.json` (`scripts/schemas.q`: the tables the
simulation moves) and `deploy/<target>/` (`scripts/render-stacks.sh`:
the stack resolved for the target's host mode, and `render.q`'s `units.json`).

## Simulation

Start, Stop, Reset, "Write down now" and three speeds (1×, 3×, 10×) in the tools bar run a clock over the stack view
(not over a deployment view or a refusal). Nothing runs: the page steps a small engine (`src/sim.ts`, no DOM) that moves
synthetic rows. A simulated day is 120 simulated seconds, shown as 24 hours. Every counter, the clock and the data panel
are labelled simulated.

The engine reads flows and shared directories, never a role's name, so a component with a new role animates without code.

- A **need edge** carries rows as its flow says: `pull` from provider to needer, `push` from needer to provider, `both`
  both ways, `register` nothing. The needs of an exposed instance (`expose` not `internal`) are queries: a pulse goes out
  along the edge and a reply comes back, round-robin.
- A **feed** is an instance rows leave and none arrive at (the FH). It emits the tables the catalog says ride the
  tickerplant and, more slowly, the batch tables.
- A **hub** is an instance rows arrive at through a push (the TP). It appends what arrives to the directories it writes (a
  log, shown as records) and relays it to its needers. A staging table (empty placement) goes only to the instance that
  consumes it over a `both` edge, which sends the derived table (`energyRaw` to `energy`) back.
- A **holder** is a needer that writes a directory or is queried by an exposed instance (the RDB, a chained RDB). It holds
  the streaming tables in memory and writes a batch table straight to its directory.
- **Write down**: a holder drains into the directories it writes. When it writes two and every reader of one also reads the
  other (the IDB's directory, read by the IDB and the chained RDB, which also read the HDB's), the first is an overlay: it is
  the flush target (every 30 simulated seconds, and "Write down now"), a push edge to a reader of it carries the flushed rows,
  and end of day folds it into the day's partition of the other. With no overlay a flush, "Write down now" and end of day all
  drain to the HDB's directory. So on `core` "Write down now" drains the RDB into today's HDB partition, and on `iw` it flushes
  to the IDB.

A run is deterministic (seeded, fixed half-second tick), and stepping in any span gives the same state. Dots run along the
paths ELK laid out (`placed.edges`), a counter sits under each card and the data panel under the legend shows the TP log as
records, each holder's tables in memory and the HDB's and IDB's partitions with today's marked. With
`prefers-reduced-motion: reduce` there are no dots and the clock ticks four times a second; the counters and the panel stay.

**Rows are shaped by the stack's catalog.** `scripts/schemas.q` loads SCHEMA_DIR's files and CATALOG_FILE as a stack's
processes do, then each component's `.comp.catalog` files in order (intraday-writedown adds the `idb` tier), and writes
`schemas.json` beside `stack.json`: each table's columns with q type names, its tiers and whether it streams, is
partitioned or is staging. `resolve-stacks.sh` and `viz.sh` write it; the static documentation snapshots carry none, so there
the rows are one generic table and the panel says so. A column's value follows its type; a general-list column (`any`) is
read by its name (a vector, a token bag, text, an id). `dm` therefore moves `content` and `vectors` rows beside the sample
tables, `core` its sample tables only.

Two approximations: batch tables (`content`, `vectors`) ride the same feed and the TP log in the simulation, then go straight
to the HDB's directory, where the real stack loads them with batch ingest; and `weatherHeatIndex`, which an enrichment
derives, is fed like any table (only the `<table>Raw` to `<table>` convention is derived).

## Seeing your own stack

```bash
viz/viz.sh -c intraday-writedown [-x <addon-dir>[,...]] [-scale N] [-port 5180] [-e envfile] [-o outdir]
```

Resolves the stack you name (stack.sh's flags; `-c ''` is core alone) and serves the app with it at
http://localhost:5180/, building `viz/dist` first when it is missing and npm is on PATH. The stack appears as `local`,
and the Components box re-resolves it when you tick a component; add-ons given with `-x` stay attached. Apart from that first
build (`viz/node_modules`, `viz/dist`), it writes only under its output directory, starts no stack process, opens no handle to any instance, and listens on 127.0.0.1 only.

## Live

```bash
core/scripts/stack.sh up -c intraday-writedown -e my.env        # METRICS_ENABLED=1 in my.env
viz/viz.sh --live -c intraday-writedown -e my.env [-runner bash|compose|systemd|supervisord|kubernetes]
           [-live-port P] [-project NAME] [-host H] [-namespace NS] [-prometheus URL|svc:<ns>/<service>:<port>]
```

`--live` draws a stack that is already running and keeps the drawing current. Give it the `-c`, `-x`, `-scale` and `-e`
the stack was started with. Beside the page server it starts the bridge (`scripts/bridge.q`), a q process that is not
a role and runs nothing in the stack, on `127.0.0.1:<live-port>` (the page's port plus one by default). The bridge
reads, once a second, each instance's `/health`, `/ready` and `/metrics`, and every five seconds the runner's own
report, and pushes both to the page over a websocket. In live mode the Components box is hidden and `/api/resolve`
answers 409: the page shows the stack that runs, not one you compose.

| Runner | Stack drawn | Unit report read | Instances reached at |
|---|---|---|---|
| `bash` (default) | the installed `$PROCESS_LOG_DIR/.stack/stack.json` | `stack.sh summary` | `127.0.0.1:<port>` |
| `systemd` | resolved from `-c`, `deploy/systemd` | `systemctl show` of `<project>-*.service` | `-host` (127.0.0.1) |
| `supervisord` | resolved from `-c`, `deploy/supervisord` | `supervisorctl status` | `-host` (127.0.0.1) |
| `compose` | resolved from `-c` for service hosts | `docker compose -p <project> ps --all --format json` | the ports Compose publishes on this host |
| `kubernetes` | resolved from `-c` for service hosts | `kubectl get pods -o json` in `-namespace` | Prometheus, named with `-prometheus` |

What the page shows:

- **Readiness per card**: `ready`, `starting` (health answers, ready does not yet), `busy` (it answered a moment ago
  and now times out), `dead` (nothing listens), `no metrics` (it runs with `METRICS_ENABLED` off) or `unreachable`
  with the reason (a TLS failure, a port Compose does not publish, a pod Prometheus does not scrape). A role with
  several instances reads `2/3 ready · 1 dead`.
- **Card rows** from `/metrics`: rows per table on the RDB, IDB and RTE (`rdb_rows`, `idb_rows`, `rte_rows`), int
  partitions (`rdb_int_partitions`, `idb_int_partitions`), HDB partitions (`hdb_partitions`), the TP's messages and
  rate (`tp_msgs_total` or `tp_msgs_logged_total`, whichever the TP's mode counts) and subscribers, the saving RDB
  (`rdb_leader`), the gateway's queries and rate (`gw_queries_total`) and requests in flight, the query router's queue
  depth and workers, and the FH and RTE link to the TP.
- **Edges**: an edge out of the TP pulses at the sampled message rate (faster dashes for a higher rate, none at zero),
  an edge into the gateway at the query rate, and an edge whose far end is dead is drawn broken.
- **Unit status** in the deployment view: what the runner reports for each unit (`active`, `RUNNING`, `running`,
  `exited`, a pod's phase and restarts), next to what the instance itself answers.
- **Timeline**: events derived from successive samples, no hook in the stack. A state change; a restart
  (`process_start_time_seconds` moves); end of day (`tp_day` moves); an intraday flush (`rdb_int_partitions` rises) and
  a merge (it falls at end of day); an IDB reload (`idb_rows` rises as the RDB's fall); an HDB reload
  (`hdb_partitions` rises or `hdb_last_refresh_time_seconds` moves); an election (`tp_leader_epoch` moves, `rdb_leader`
  changes hands); a failed end of day (`eod_failures_total` rises).

Security: the bridge listens on 127.0.0.1 only, answers no HTTP and no IPC, and refuses a websocket upgrade whose
`Host` or `Origin` is not the loopback page (403). A socket must then present the token the page reads from its own
origin's `/api/info.json` before anything is sent to it. It never sends a request that starts, stops or writes: GETs
of the three endpoints and the five report commands above are all it runs, and it polls only while a page is
connected. It exits when the page server does.

TLS: with `TLS_MODE` 1 or 2 in the settings file the bridge GETs over https, verifying against `SSL_CA_CERT_FILE`
with the name `TLS_HOST` (and not verifying when `SSL_VERIFY_SERVER=NO`). An instance it cannot connect to says why on
its card (`unreachable: TLS: ...`).

Limits. The bridge needs `curl`. A stack run with `METRICS_ENABLED` off shows readiness only, each card marked `no
metrics`. Under Compose only published ports are reachable from the host (the gateway's, by default), so the other
cards show their unit status and `unreachable: its port is not published to this host`. On Kubernetes the chart does
not deploy Prometheus, so `-prometheus` must name one (a URL, or `svc:<ns>/<service>:<port>` read through `kubectl get
--raw`); without it the cards show pod status only. A TP started with `-noPersist 1` serves neither message
counter, so its card has no message rate and its edges do not pulse.

## In the documentation site

Each root stack has a page in the site: `viz/index.html?stack=<stack>`, opened from CATALOG.md's stack table and from
each card (`stacks/<stack>.md`). The page reads the snapshot the catalog step commits, `stacks/<stack>/stack.json` (or
`refusal.json` for a stack the resolver refuses, which the page draws as a refusal), and `core/scripts/catalog.sh -check`
fails when one is stale. `scripts/gen-docs-symlinks.sh` puts the built app and the snapshots in `docs/viz/`, building
`viz/dist` with `npm --prefix viz run build` when npm is on PATH and dist is missing or older than `viz/src` (the Pages
job builds it in a Node image first). The snapshots carry no `sources.json` and no `deploy/`, so there the code panel and
the deployment tabs report that they have nothing to show; `viz.sh` and `resolve-stacks.sh` give the full views.

## Tests

```bash
npm --prefix viz test                           # the model, view, deployment and simulation tests (after resolve-stacks.sh)
q viz/scripts/sources-test.q                    # the sources bundle, on iw
q viz/scripts/schemas-test.q                    # the schema bundle, on core, iw and dm
q viz/scripts/live-test.q                       # the bridge's rules: targets, TLS, states, the five unit reports (fixtures in test/fixtures/live)
viz/scripts/viz-sh-test.sh [port]               # viz.sh end to end, --live and the bridge's refusals included
```
