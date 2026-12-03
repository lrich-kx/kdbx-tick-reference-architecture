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
  or target. `resolve-stacks.sh` renders the root stacks; `viz.sh` renders every stack it opens, add-ons included.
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
viz/viz.sh [-c <components>] [-x <addon-dir>[,...]] [-m N] [-f <stack file>] [-r [name=]<dir>]... [-port 5180] [-e envfile] [-o outdir]
```

Serves the app at http://localhost:5180/, building `viz/dist` first when it is missing and npm is on PATH. With no
stack flag it opens on the start page. `-c`, `-x`, `-m` (also `-scale`) and `-f` are stack.sh's: they name a stack,
which appears as `local` and is the page viz.sh prints (`?stack=local`); `-c ''` is core alone, and `-f` reads a
stack file as `stack.sh -f` does, with `-c`, `-x` and `-m` beside it each replacing its line. Apart from that first
build (`viz/node_modules`, `viz/dist`), it writes only under its output directory and the per-user config directory,
starts no stack process and opens no handle to any instance.

### Start page

![The start page, composing iw with an add-on](docs/start.png)

The start page lists what a stack can be made of:

- **Root stacks**, from the snapshots the catalog step commits (`stacks/<stack>/stack.json` or `refusal.json`): their
  components, instance count, what they expose, and whether the resolver refuses them and why.
- **Components** of the repository: name and purpose, read from each `CARD.md`.
- **Add-on repositories**: local directories you register, each searched for `component.q` (hidden directories,
  `node_modules` and `_`-prefixed directories are skipped; an add-on found in several directories, such as a
  worktree's copy, is listed once). An add-on shows its name, its repository, its directory and the purpose line
  of its `CARD.md` or `README.md`. The name is the one the resolver uses, so it is the name on the stack page too:
  the `.comp.name` its `component.q` sets, read as text (a line `.comp.name:` followed by a symbol or a string),
  else its directory's name. Listing reads text and loads no `component.q`.
- **Stack files**: those saved to the config directory, and any `<name>.stack.env` at the top of a registered
  repository.

Pick a base (a root stack, `local`, or a stack file), tick components and add-ons, set the scale, and **Open in a new
tab**. The composition gets its own URL, which names an add-on by repository and name, never by path:

```
?stack=iw&c=query-api&x=acme:probe&scale=2
?file=mine&x=acme:probe
```

Reloading the URL resolves it again, so it stays current with the sources. The stack page links back to the start
page, and **Edit composition** returns there with the same ticks set. What the resolver makes of an add-on shows when
the composition opens: one it refuses (another core major, a stale `needs.q`) is the red card described above, with
the reason and the fix. Opening a composition with an add-on runs its `component.q` in the resolver, the trust
`stack.sh -x` asks for.

Register a repository on the page, or with `viz.sh -r <dir>` (`-r name=<dir>` to choose its name). It is a local
directory: nothing is cloned or fetched. Names are unique, a repository whose directory has gone is shown as missing
until you remove it, and removing one leaves its directory alone. The list is kept in `viz.json` in the per-user
config directory: `$KDBX_STACKS_CONFIG`, else `${XDG_CONFIG_HOME:-~/.config}/kdbx-stacks`.

### Commands and Save

Under a stack page's title are the command that starts the stack on screen (`core/scripts/stack.sh up ...`) and the
one that draws it (`viz/viz.sh ...`), each with a copy button; a root stack's other scale settings lead its command
(`VECTOR_HDB_COUNT=2 core/scripts/stack.sh up ...`). **Save as a stack file** writes the composition as
`<name>.stack.env` in the config directory (ADDONS.md, Stack files): the settings the stack on screen was resolved
with (the base stack file's own, then those of `viz.sh -e`, then a root stack's scale settings), and after them its
components, the add-ons' directories and the scale. The file therefore starts the stack on screen with no other
flag, `core/scripts/stack.sh up -f <file>`, which is the command shown once it is saved. Lines of the base file or
the `-e` file that set `STACK_COMPONENTS`, `STACK_ADDONS` or `STACK_SCALE` are left out, however they are indented
or exported. Add-on directories are written relative to the saved file, as a stack file reads them. A relative path
in a setting is copied as it is, since `stack.sh` runs from the repository root wherever the file is; a line that
asks where its own file is (`BASH_SOURCE`, `$0`) would mean something else in the config directory, so a
composition whose settings hold one is not saved, and the reply names the line. The name may not hold `/` or `..`,
an existing file is replaced only after you confirm, and a composition the resolver refuses is not saved. The saved
file appears on the start page.

### What the server accepts

It listens on 127.0.0.1 and refuses a request whose Host is not loopback. Files are served to GET only, from the
built app and the output directory; no file of a repository is served (sources reach the page through
`sources.json`). Registering, removing and saving are POSTs of JSON taken only with the page's own loopback Origin.
Resolving a composition (`/api/open`) and rebuilding the start page's model (`/api/start.json?refresh=1`) are GETs
that write and, for a composition, run the registered add-ons' `component.q`: they are taken only with the header
`X-Viz: 1`, which the page sends and another site's page cannot send without a preflight the server never answers,
and are refused to another site's page besides (403). A registered path must be an existing directory.
Every name is checked before it reaches a command line or a file path, and paths reach a shell only through the
environment.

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
report, and pushes both to the page over a websocket. In live mode the start page does not compose and `/api/open`
answers 409 for anything but the stack that runs: the page shows that stack, not one you compose.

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
origin's `/api/info.json` before anything is sent to it. The server and the bridge each read the token once and clear
it from their environment, so no process either runs (the resolver and the `component.q` files it loads, `stack.sh
summary`, the orchestrator's command) inherits it. It never sends a request that starts, stops or writes: GETs
of the three endpoints and the five report commands above are all it runs, and it polls only while a page is
connected. A setting that names the program an adapter runs (`VIZ_LIVE_SYSTEMCTL` and its like) is a name or a
path with no space, so it cannot add an argument. It exits when the page server does.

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

The site carries the start page read-only at `viz/index.html` (the root stacks and the repository's components; it
has no add-on repositories, no ticks and no Save) and a page per root stack, `viz/index.html?stack=<stack>`, opened
from the start page, from CATALOG.md's stack table and from each card (`stacks/<stack>.md`). They read what the
catalog step commits: `stacks/<stack>/stack.json` (or `refusal.json` for a stack the resolver refuses, which the page
draws as a refusal), `stacks/<stack>/schemas.json` (the tables the simulation moves, for a stack that resolves) and
`stacks/start.json` (the start page's model, `scripts/start.q -static 1`). `core/scripts/catalog.sh -check` fails
when any of them is stale. `scripts/gen-docs-symlinks.sh` puts the built app and these files in `docs/viz/`, building
`viz/dist` with `npm --prefix viz run build` when npm is on PATH and dist is missing or older than `viz/src` (the Pages
job builds it in a Node image first). The snapshots carry no `sources.json` and no `deploy/`, so there the code panel and
the deployment tabs report that they have nothing to show; `viz.sh` and `resolve-stacks.sh` give the full views.

## Tests

```bash
npm --prefix viz test                           # the model, view, deployment and simulation tests (after resolve-stacks.sh)
q viz/scripts/sources-test.q                    # the sources bundle, on iw
q viz/scripts/schemas-test.q                    # the schema bundle, on core, iw and dm
q viz/scripts/live-test.q                       # the bridge's rules: targets, TLS, states, the five unit reports (fixtures in test/fixtures/live)
viz/scripts/viz-sh-test.sh [port]               # viz.sh end to end: the start model, compositions, repositories, Save, --live and the bridge's refusals
viz/scripts/catalog-test.sh                     # catalog.sh -check names a stale schemas.json or start.json (on a private copy)
```
