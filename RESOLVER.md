# The stack resolver: design note

Why the stack model is shaped the way it is. How to use it is [ADDONS.md](ADDONS.md), the manual; its
terms are defined there.

## What it is

A stack is the union of its components' tables. `core/scripts/resolve.q` reads every chosen
`component.q`, resolves the tables into one row per instance with its full command line, and writes that
one resolved stack. The bash runner runs it, and `render.q` turns it into Compose or Helm. Nothing else
composes a stack, so every target runs the same command lines.

## Why contracts

The stack used to be put together by bash at launch time, and that had four costs:
- **Components changed shared variables.** They set `RDB_ROLE`, `GW_RDB_PORT` or `GW_NO_REST` and
  appended arguments by process name; the last writer won, and nothing noticed two components touching the
  same one.
- **Components branched on each other** (`case " $RA_COMPONENTS " in *" query-scaling "*`), so each new
  component meant editing the others.
- **Every non-bash target re-derived the composition:** Compose ran the bash in each container, and Helm
  kept a 426-line copy in `_helpers.tpl`.
- **Nobody could see a stack without running it.**

A contract fixes the command line once and names the capabilities it needs, never which instance: `-tpPort`
is "whatever provides `tickerplant`". A component then adds a role, replaces one or extends one, and never names another
component. intraday-writedown's RDB replaces core's and stops providing `rdb`, so the GW's `-rdbPort`
finds the chained RDB with no rewiring. Conflicts are refusals, not load-order accidents: writers of
one directory running different code, two extensions setting one column, a need nothing provides.

## Why tables

The first contracts were nested dictionaries built by twelve `.res.*` functions, with lambdas for ports,
conditions and predicates. They worked, but reading one meant reading code, and nobody could see a stack
at a glance. Tables are what a q developer expects:
- **One file, two tables, and needs in the source.** `.comp.roles` and `.comp.extend`, one row per line,
  plus a defaults dictionary and a list of catalog files. The third table, `.comp.needs`, is generated into
  `needs.q` from the `@needs` in the scripts' qdoc (see below), with `.comp.env` from their `@env`.
- **Two verbs.** Add a role (a row), or extend one (a row naming it, whose files load after its script, in
  component order). The GW has five extensions from different components, and their order matters, so
  order is the rule, not stages.
- **Contracts are data.** A condition is a setting name; logic lives in a computed default. A table can be
  printed, diffed and checked, and a refusal can name the row.
- **Settings are environment variables** with defaults in q, read with `getenv`, as any q script does.
- **Processes set themselves up**: each creates its own directories and links at start-up.

## Why capabilities

A role provides capabilities and a need requires one, so a need names a capability, never a role
or a component. A capability is a plain symbol in `provides` and in a need, not an interface: an
interface would bundle capabilities, and nothing needs that yet. There is no capability table and no
check of the q names a capability promises; its meaning is written once, as an
`@capability` in the qdoc of a script that provides it, and `tests/resolver/catalog.sh` checks that every
capability in a `provides` has one. The QR's worker capabilities are the same idea, announced at run time. An
extension changes what a role does, not what it is, so it keeps the role's name and capabilities; a
new definition under the same name is a replacement. A stack's non-functional properties (memory,
concurrency, security) are its qualities, not capabilities.

## Needs in the source

**A script declares what it needs; a role declares what it provides; a capability's meaning is written once**
(`@capability`). What a role provides depends on the role, not its script: `rdb.q` provides `rdb`, nothing,
`rdb` or `rdb-replica` depending on the role, so `provides` stays in the contract. But every need was the
same wherever its script ran (`-tpPort` is always `tickerplant`), and the needs an extension adds come from
the code in its extension file. So a need is an `@needs` line right below the `@param` of the flag it fills,
and it can't drift from the code that reads the flag. There is no contract override for a need: a stack that
needs a flag wired differently uses another script or an extension.

A need records who depends on whom, not which way data moves, and the direction belongs to the needer, not
the capability: `tickerplant` is pulled by the RDB, pushed to by the FH, and both by the RTE. So the
direction goes on the `@needs` line too. With no word the flow is `pull`, from the provider to the needer, which
most needs are, so only the exceptions carry one: `push` (the FH's `-tpPort`, a query worker's results to the gateway, the writedown RDB's reload
signal to the IDB), `both` (the RTE's `-tpPort`), or `register` for a control edge that carries no data (an
HDB's `-tpPort`, doc-ingest reading `.u.hdbList`). Disk flows are not needs: `writes` and `reads` show them.
`stack.json` carries each need's flow beside its `neededBy` entry, for drawing the stack.

The resolver doesn't parse qdoc. The catalog step (`core/scripts/catalog.sh`) parses the headers with
the pure-q parser, `kx.ax.qdoc.parser` or `kx.qdocparser` (or `kx.ax`'s qdoc, when neither is on the module path) and writes `needs.q`, the table the resolver always read, with an md5 of each header it came
from; the resolver refuses a stale one. Wiring changes show in review as a diff of `needs.q`. The reading is
one function, `.needs.build` in `core/scripts/needs.q`, given the parser as an argument, so the resolver can
call it itself once a plain-q parser is fast enough, and the generated file goes.

## Settings in the source

Every container used to get every setting: 52 of them, on each of a stack's 16 services, because nothing said
which ones a process reads. Most never reach a process as environment at all. Ports, directories and timers
fill command lines (`"$HDB_DIR"`), which the resolver expands, and `RA_SCALE` and the settings computed from
it are read only by the resolver. So a file that reads a setting says so, as `@env <SETTING> <meaning>` in
its header, the way it says which flags it reads; the catalog step compiles the lines into `needs.q` beside
the needs, and an instance's environment is the settings its files name. On iw-qs3-dm at scale 2 that is 10
to 16 settings an instance, 196 environment entries where there were 858, and scaling it no longer changes a
running service's definition.

No load graph is declared: every role's script loads `core/utils/main.q`, which loads the same utilities,
so core lists them once (`.comp.common`), and an instance's files are its script, its extension files, the
catalog files and those. The lint refuses a file that reads a declared setting without an `@env`, the one
mistake that would only show in a container; it accepts an `@env` it can't see read, for the variables q and
Python libraries read. An `@env` has no default: a setting's default is its `.comp.defaults` entry, owned by
the first component to declare it, and a second place to write one would be a second value to disagree with.

## Fixed needs, registered peers

A need is filled once, when the stack resolves, so it is for a dependency that is fixed for the stack's
life: the tickerplant, the gateway, a worker's own partner. **Anything that can join while the stack runs
registers itself** with the process that has to know about it: each QP with the QR (`.qr.register`), each
HDB with the tickerplant (`-tpPort`, `.u.registerHdb`). The newcomer needs the process it registers
with, which is fixed; that process's command line names no newcomer, so adding an instance changes and
restarts nothing that is running.

The HDBs register with the TP rather than with the end-of-day owner because the owner is not fixed: under
query-scaling the TP elects the leader by priority among the RDBs that are ready, and the followers are scaled. Making each HDB need every RDB that
could own the save (`-eodPort`, `many`) puts the scaled followers on every HDB's command line, so scaling
`RA_SCALE` restarted every HDB; on the bash runner that dropped the only worker for a few seconds (23 of 132
queries failed in `scale-live.sh`). The TP is fixed, it drives every end of day and it chooses the owner, so
the owner, whichever it is, reads the one list from it (`.rdb.reloadHdbs`). An RDB that becomes the leader
is handed nothing.

One mechanism, not two. The leader RDB and doc-ingest's INGEST used to need every `hdb-store` as well, so
the HDBs present at start-up came from their command lines and later ones from a script. Now both read the
TP's one list when they need it. Registration alone is robust where that mattered:
- **Start-up.** An HDB starts after the TP (`wait`), and a q process listens only once its script has
  loaded, so the first registration succeeds at once; a few quick retries cover a target that orders by
  start rather than by port.
- **The TP restarting.** A registration is keyed by the connection the HDB opened. When the TP restarts,
  every HDB sees that connection close and registers again on its housekeeping timer (every 5 s), long
  before an end of day. The owner itself keeps no list, so an owner restarting loses nothing.
- **An instance stopping.** Its connection closes, and it leaves the list.

## What was retired, and why

| Retired | Replaced by | Why |
|---|---|---|
| The bash launcher (`launch.sh`), each component's `hooks.sh`, `run-proc.sh`, the hand-kept Compose file and Helm chart | The resolver, the bash runner (`stack.sh`) and two renderers | One composition system, so a command line changes in one place |
| `component.env` files and the env-file parser | `.comp.defaults`, overridden by the environment | One settings mechanism, in q |
| `roles.q` and the `.res.role`, `.res.group`, `.res.ext`, `.res.default`, `.res.derive`, `.res.append`, `.res.prepare` builders | The three tables in `component.q` | A stack you can read as data |
| Extension selectors (by kind, tier, provides and more) | Needs match by capability; extensions by role name | One matching rule each |
| Extension stages (`early`, `process`, `all`) | Load order; `.comp.catalog` for files every process loads | Order already said what stages said |
| `set`, `produces`, groups and their `count` lambda | Override columns, `writes`, a `scale` column with `_N` and `pair` | Fewer forms, each checked |
| The prepare step, its script and its Kubernetes Job | Processes that set themselves up | No step that must run first on every target |
| `command` and `external` roles (Envoy, Keycloak), jobs and cron | q roles only; an add-on brings its own Compose file | The RA models what it runs |
| Per-instance image baking | An `image` column naming one of a few prebuilt standard images | No image built per instance |

The systemd and supervisord renderers were retired in this list on 2026-11-05 and reinstated on 2026-11-08: see [ADR 0001](adr/0001-reinstate-systemd-and-supervisord.md).
| Bash-style word-splitting of a `$VAR` token | A token is one argument | The command line is what the row says |

## Evidence

The rewrite kept every command line: `tests/resolver/run.sh` compares 7 stacks (6 to 19 instances) with
the command lines captured from the bash launcher before it was deleted, now stored in
`tests/resolver/golden/`. One change since was deliberate: core's RDB no longer gets `-tplogDir`, which `rdb.q`
never read (the qdoc lint found it). Each refusal has a negative case. The probe add-on in
[ADDONS.md](ADDONS.md) is deployed live on Compose, on Helm through k3d, and on the bash runner. A fresh
agent given only the manual and the probe wrote the Envoy demo's auth add-on with 31% fewer tokens than on
the old model and no wrong turns on the model.

## Known gaps

These are limits of the q application or of the model's scope:
- **doc-ingest's INGEST and the RDB both write `HDB_DIR`**, with different code, so the same-code writer rule refuses a doc-ingest
  stack until one owns it.
- **intraday-writedown with query-scaling is refused.** query-scaling's replicas (`RDB_N`) declare that they
  write `HDB_DIR`, since one may be elected to save the day. With intraday-writedown they run `rdb-chained.q`
  and never save (the writedown RDB is the only saver), but an extension row can only add writes, so the
  writer rule sees two writers of `HDB_DIR` running different code and refuses iw-qs2, iw-qs3-dm and
  iw-qs3-dm-gpu. How the contract says "this role no longer writes it" is open.
- **No shard routing in the GW, and `qp.q` takes one `-gwPort`.**
- **`components/gpu` bundles the GPU runtime with the CAGRA index**; the `gpu-runtime` fixture shows the
  split.
- **Scaling re-resolves the whole stack.** `stack.sh scale` and a re-render apply the difference: only
  instances whose row changed restart. Elastic registration with the GW is out of scope.
- **The bash runner's processes inherit the whole `stack.env`**, so a missing `@env` shows only on Compose
  and Helm; the lint is what catches it.
- **Not started by the stack:** the MCP server (not q; `mcp.sh start` on the bash runner, its own
  `compose.yaml` including the rendered project on Compose, `k8s/mcp.yaml` beside the chart) and the batch loader
  (`batch-load.sh`, run on demand).
