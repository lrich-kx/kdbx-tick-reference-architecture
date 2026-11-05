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

A contract fixes the command line once and names what it needs, never which instance: `-tpPort` is
"whatever provides `tickerplant`". A component then adds a role or extends one and never names another
component. intraday-writedown's RDB replaces core's and stops providing `rdb`, so the GW's `-rdbPort`
finds the chained RDB with no rewiring. Conflicts are refusals, not load-order accidents: two writers of
one directory, two extensions setting one column, a need nothing provides.

## Why tables

The first contracts were nested dictionaries built by twelve `.res.*` functions, with lambdas for ports,
conditions and predicates. They worked, but reading one meant reading code, and nobody could see a stack
at a glance. Tables are what a q developer expects:
- **One file, three tables.** `.comp.roles`, `.comp.needs` and `.comp.extend`, one row per line, plus a
  defaults dictionary and a list of catalog files.
- **Two verbs.** Add a role (a row), or extend one (a row naming it, whose files load after its script, in
  component order). The GW has five extensions from different components, and their order matters, so
  order is the rule, not stages.
- **Contracts are data.** A condition is a setting name; logic lives in a computed default. A table can be
  printed, diffed and checked, and a refusal can name the row.
- **Settings are environment variables** with defaults in q, read with `getenv`, as any q script does.
- **Processes set themselves up**: each creates its own directories and links at start-up.

## What was retired, and why

| Retired | Replaced by | Why |
|---|---|---|
| The bash launcher (`launch.sh`), each component's `hooks.sh`, `run-proc.sh`, the hand-kept Compose file and Helm chart | The resolver, the bash runner (`stack.sh`) and two renderers | One composition system, so a command line changes in one place |
| `component.env` files and the env-file parser | `.comp.defaults`, overridden by the environment | One settings mechanism, in q |
| `roles.q` and the `.res.role`, `.res.group`, `.res.ext`, `.res.default`, `.res.derive`, `.res.append`, `.res.prepare` builders | The three tables in `component.q` | A stack you can read as data |
| Selectors by `kind`, `tier`, `capability` and `provides` on extensions | Needs match by `provides`; extensions by name | One matching rule each |
| Extension stages (`early`, `process`, `all`) | Load order; `.comp.catalog` for files every process loads | Order already said what stages said |
| `set`, `produces`, groups and their `count` lambda | Override columns, `writes`, a `scale` column with `_N` and `pair` | Fewer forms, each checked |
| The prepare step, its script and its Kubernetes Job | Processes that set themselves up | No step that must run first on every target |
| `command` and `external` roles (Envoy, Keycloak), jobs and cron | q roles only; an add-on brings its own Compose file | The RA models what it runs |
| The systemd and supervisord renderers, and per-instance image baking | Compose and Helm; ConfigMaps for add-on files; an `image` column naming one of a few prebuilt standard images | No targets nobody runs, and no image built per instance |
| Bash-style word-splitting of a `$VAR` token | A token is one argument | The command line is what the row says |

## Evidence

The rewrite kept every command line: `tests/resolver/run.sh` compares 7 stacks (6 to 19 instances) with
the command lines captured from the bash launcher before it was deleted, now stored in
`tests/resolver/golden/`. Each refusal has a negative case. The probe add-on in
[ADDONS.md](ADDONS.md) is deployed live on Compose, on Helm through k3d, and on the bash runner. A fresh
agent given only the manual and the probe wrote the Envoy demo's auth add-on with 31% fewer tokens than on
the old model and no wrong turns on the model.

## Known gaps

These are limits of the q application or of the model's scope:
- **doc-ingest's INGEST and the RDB both write `HDB_DIR`**, so the single-writer rule refuses a doc-ingest
  stack until one owns it.
- **No shard routing in the GW, and `qp.q` takes one `-gwPort`.**
- **`components/gpu` bundles the GPU runtime with the CAGRA index**; the `gpu-runtime` fixture shows the
  split.
- **Scaling is static:** change `RA_SCALE` and restart. Elastic registration with the GW is out of scope.
- **Not started by the stack:** the MCP server (not q; `mcp.sh start`) and the batch loader
  (`batch-load.sh`, run on demand).
