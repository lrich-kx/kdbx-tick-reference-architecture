# Stack resolver — the contract format (working spec)

The resolver's working spec. [ADDONS.md](../../ADDONS.md) is the model for authors; this page adds what the
resolver does with it. If something here is ambiguous, pick the simplest reading and note it in your report;
do not invent new columns.

## 1. Files

| File | What it holds |
|---|---|
| `core/component.q` | The six core roles and their needs |
| `components/<name>/component.q` | Nick's manifest fields, then the component's tables |
| `<any dir>/component.q` | An out-of-repo component (an add-on), loaded with `-extra` |
| `core/scripts/resolve.q` | The resolver: loads the files, resolves, validates, writes the outputs |

A `component.q` is **plain q**: it sets `.comp.*` values and defines any helper functions its computed
defaults use. `.comp.dir` is the component's own directory while it loads (`$RA_HOME/components/<c>` in the
repo, the absolute path for `-extra`). It must not read the environment at load time; computed defaults run
at resolve time and read settings with `.res.env`.

```
q core/scripts/resolve.q [-show [settings]] [-out <dir>] [-components c,...|all] [-extra dir,...]
                         [-scale n] [-hostMode local|service]
```

In order, the resolver:
1. loads `core/component.q`, then each `-components` entry through its `.comp.requires` (dependency order,
   each once), then each `-extra` dir (its requires first). `.comp.core`'s major must equal `core/VERSION`'s;
2. composes the settings (§1a);
3. unions every component's `.comp.roles`, `.comp.needs` and `.comp.extend` in that order, applies
   replacements, expands instances, fills needs, binds extensions, validates, and writes the outputs (§5).

`-scale` sets `RA_SCALE` (default 1). The flags are not `-c`/`-m`/`-e`/`-x` because q reserves those;
`stack.sh` takes the short forms and passes these; its `-e <file>` sources the file (with `set -a`) before
calling the resolver, which reads no files of settings itself (`-env` is refused). `-show` prints the
resolved stack (§5), `-show settings` the settings (§1a); `-out` writes it.

## 1a. Settings: `.comp.defaults`, overridden by the environment

Each component's `.comp.defaults` is a dictionary of setting name to default: a string, or a niladic
function. Anything else is refused, naming the component and setting. The resolver composes them:

1. `RA_HOME` is `$RA_HOME`, **symbolic** all the way to `stack.json`; the runner and renderers place it.
2. **Plain defaults**, in component order: a name already known is skipped (the first component to
   declare it wins); otherwise the environment's value if it is non-empty, else the string with each `$VAR`
   expanded against the settings known so far (falling back to the environment). There is no `${...}`.
   A component writes its own paths with `.comp.dir` or `$RA_HOME`; there is no `$(pwd)` or `$COMPONENT_DIR`.
3. `RA_SCALE` (`-scale`, else the environment, else 1), `S_FLAG` (0) and `RA_COMPONENTS` (the stack's
   components, space-separated, core excluded).
4. **Computed defaults**, in component order, then key order: unless the environment set the name, the
   function's result (a string) is its value, replacing any earlier default. Functions read settings with
   `.res.env`. Core's `TLS_FLAG` and `PERSIST_FLAG`, dual-mode's `SCHEMA_DIR` (core's value, `:`, its own
   schemas), gpu's `CAGRA_INDEX_HOME` and `CUVS_LIB_DIR`. A function that fails, or returns no string, is
   refused, naming the component and setting.

Every name a `.comp.defaults` declares is a **runtime setting**: written, with its value, to `stack.env` and
`stack.json`'s `env` when non-empty. `-show settings` prints `setting value source`, `source` being `env`,
the component whose default it is, `-scale`, or `resolver`.

`components/<c>/component.env` and `samples/env/core.env` are copies kept for the bash launcher until it
is retired; the resolver does not read them, and `tests/test_components.py` checks each name they export
has a default.

## 1b. Nick's manifest fields

`.comp.name`, `.comp.requires`, `.comp.core`, `.comp.modules`, `.comp.version` and the descriptive
`.comp.processes`, `.comp.overrides`, `.comp.extends`, `.comp.env` and `.comp.tiers` stay, one per line:
`core/scripts/lib/launch.sh` reads `requires`, `core` and `modules` as text, and `tests/test_components.py`
reads every one. The resolver reads only `name`, `requires`, `core` and `modules`.

## 2. The tables

Each is `flip` of a column list, one row per line; give only the columns you use. An unknown column is
refused, naming the component, the table and its first row. Every refusal says `component <c>, .comp.<table>
row <i> (<name>)`.

### 2.1 `.comp.roles`

| Column | Default | Meaning |
|---|---|---|
| `name` | required | The role, and the instance's `-procName`. A scaled role's name ends in `_N` |
| `script` | — | Relative to `RA_HOME` (emitted as `$RA_HOME/<script>`), or absolute |
| `port` | — | A setting name (`` `TICK_PORT ``), a literal token (`"rp,$REST_PORT"`: the port is the digits after the last comma, and `rp,` is exempt from the duplicate-port check), or for a scaled role `` (`BASE;stride;offset) ``: BASE's value + stride×index + offset |
| `args` | `()` | Arg items (§2.4) |
| `provides` | `()` | Symbols this role provides: `` `tickerplant ``, `` `rdb ``, `` `hdb ``, `` `idb ``, `` `hdb-store ``, `` `gateway ``, … (the GW's query tiers are provides too) |
| `expose` | `` `internal `` | `` `internal ``, `` `loopback `` (127.0.0.1 on the host, Compose) or `` `public `` |
| `scale` | `` ` `` | The setting holding the instance count, for a role named `X_N` (§4) |
| `writes` | `()` | Settings naming directories this role writes. Two instances writing one directory are refused |
| `mounts`, `ready`, `env` | empty | Deployment, passed to `stack.json`. `mounts` entries are `SRC[=DEST][:rw]`. `ready` is `` (`q;expr) ``, `` (`http;path) `` or `` (`cmd;line) ``. `env` is a `sym!string` dict with `$VAR` |
| `replace` | `0b` | `1b`: replaces the earlier role of this name, keeping its position. The needs earlier components declared for it are dropped; extensions stay |

A duplicate name without `replace` is refused, as is a `replace` with no earlier role.

### 2.2 `.comp.needs`

| Column | Default | Meaning |
|---|---|---|
| `role` | required | The role (or instance) whose command line gets the flag; any component's |
| `arg` | required | The flag, e.g. `"-hdbPort"` |
| `provides` | required | The symbol it needs. Matches every instance (but itself) that provides it, in stack order |
| `many` | `0b` | `1b`: every match's port. `0b`: exactly one, else refused |
| `optional` | `0b` | `1b`: no match emits nothing. `0b`: no match is refused |
| `pair` | `0b` | `1b`: only the match with this instance's index (a scaled worker and its partner) |
| `wait` | `1b` | `1b`: this instance starts after its matches, and the runner waits for their ports |

In service mode a flag ending `Port` is followed by the same flag ending `Host`, with the matches' service
names (`-hdbPort 5012 -hdbHost hdb`).

### 2.3 `.comp.extend`

| Column | Default | Meaning |
|---|---|---|
| `role` | required | A role or instance name (`` `GW ``, `` `HDB_N `` covers every `HDB_i`), a symbol list of them, or `"$SETTING"` holding names (space- or comma-separated). Naming nothing in the stack is not an error |
| `load` | `()` | q files (repo-relative or absolute) appended to the instance's `RA_EXT_<NAME>`, loaded at the role's `.ra.extend[]`: in component order, then row order |
| `args` | `()` | Arg items (§2.4), after the role's args and needs |
| `env` | `()` | A `sym!string` dict (with `$VAR`), merged after the role's env |
| `when` | `` ` `` | A setting name: the row applies only when that setting is non-empty and not `0` |
| `mounts`, `ready`, `expose`, `resources`, `placement` | unset | Override the role row's value on each matched instance. Two rows setting the same column on one instance are refused, naming both |

### 2.4 Arg items

An arg item is either:
- a **string token**: `"$VAR"` expands from the composed settings. If the whole token is a
  single `$VAR`, its value is **word-split on spaces** (bash-unquoted semantics: `$PERSIST_FLAG` =
  `"-noPersist 1"` becomes two tokens, and empty becomes no token);
- `.res.when[SETTING; tokens]`: `tokens` (a list of string tokens) when the setting is non-empty and not `0`.

### 2.5 Contracts are data

No cell of `.comp.roles`, `.comp.needs` or `.comp.extend` may hold a function, at any depth (a `.res.when`
condition, an `env` dict, a `when`): it is refused, naming the component, the table, the row and the column.
A choice that depends on the stack is a computed default (§1a) that the row names: a `when` setting, a
`.res.when` setting, or an extension `role` of `"$SETTING"`. Dual-mode's `DM_VECTOR_HDBS`,
`DM_WRITER_HDBS`, `DM_SCALED` and `DM_UNSCALED`, and gpu's `GPU_DESIGNATED_HDBS`, `CUVS_LIB_DIR` and
`GPU_LD_LIBRARY_PATH` (an `env` of `"$GPU_LD_LIBRARY_PATH"`), are computed from `RA_SCALE`,
`RA_COMPONENTS` and their own settings, and hold instance names (`HDB`, or `HDB_0 HDB_1`) or `1`/empty.
Query-scaling's GW `-noRest 1` is an extension row with `when` `` `REST_GW_COUNT ``.

### 2.6 The rest of a component

- `.comp.catalog`: q files every q process loads (`RA_EXT_ALL`), in component order.
- `.comp.defaults`: §1a.

There is no prepare step: **processes set themselves up**. Each creates the directories and links it uses
at start-up (the HDB and IDB the HDB root, the TP its log directory, the writedown RDB `IDB_DIR`, a
dual-mode reader HDB its index link), so no runner, Compose service or Kubernetes Job prepares the data.
`writes` stays only for the single-writer check. `compose-live.sh` and `helm-live.sh` check, on the running
stack, that every `writes` directory exists and that each reader's link is in place (`live_setup`).

## 3. Universal suffix

`q $RA_HOME/<script> -p <token> <args…> <needs…> <extension args…> -s $S_FLAG $TLS_FLAG -procName <name>`
This mirrors `launch_q` in `core/scripts/lib/launch.sh`.

## 3a. Host mode (`-hostMode`)

- `local` (default; bash runner, systemd, supervisord): no host arguments. Exact parity with Nick's launcher.
- `service` (Compose, Kubernetes): every instance's host is its **service name**, `name` lower-cased with
  `_` → `-` (`CHAINED_RDB` → `chained-rdb`), and needs emit the host flag (§2.2).

## 4. Stack order

Component order, then row order. A replacement keeps the replaced role's position. Scaled roles expand
index-major at the first row with their scale setting, across every row with that setting:
`RDB_0 HDB_0 QP_0 RDB_1 HDB_1 QP_1 …`.

## 5. Outputs

`-show` prints the resolved stack as a q table: one row per instance in start order, with `name`, `role`,
`port`, `expose`, `from` (the declaring component, then every component whose needs or extensions changed
it), `load` (its `RA_EXT_<NAME>` files) and `cmd`.

`-out <dir>` writes the same rows. Columns are separated by **TAB**; lists inside a column by **`\x1f`**.

- `stack.tsv`: one row per instance, in **start order** (topological over the `wait` edges, stack order
  breaking ties): `NAME  PORT  AFTER  ENV  CMD`. `ENV` holds `RA_EXT_<NAME>`, `RA_EXT_ALL` and the
  per-process env, as `K=V`.
- `stack.env`: `K=V` for every runtime setting, `$RA_HOME` still literal.
- `stack.modules`: the KDB-X modules the components declare, one per line; the runner checks them.
- `stack.json`: `{"instances":[…], "env":{…}, "hostMode", "components", "modules", "extras"}`.
  Each instance has `name role port token svc expose from load after env cmd`, `index` and `host` where they
  apply, and `provides writes mounts ready resources placement` when set (with `$VAR` expanded).

**Golden format** (`tests/resolver/golden/<stack>.tsv`, made by `golden.sh` from Nick's launcher):
`NAME  ENV  CMD`. **Comparison** (`compare.q`) is per instance name: the instance sets equal; `ENV` equal
as dicts; `CMD` equal after dropping `$RA_HOME/`, flag-normalised (order-insensitive between flags,
order-preserving within one).

## 6. Validation

The resolver refuses, naming the component and row (or the instances) and what to change:
an unknown column; a table that is not a table; a lambda in a table; a `.comp.defaults` that is not a
dictionary, a default that is neither a string nor a function, or a function that fails; a `.comp.core` of
another major; a duplicate role without `replace`; a `replace` with no original; a bad `expose`; a scaled
role without `_N` or vice versa; a scale setting that is not a number; a bad `port`; a need without `arg` or
`provides`; a need nothing provides (not optional); several matches without `many`; two extensions setting
one column on one instance; two instances on one port; two instances writing one directory; a `wait` cycle.
`tests/resolver/negative/` has one case for each, and `negative.sh` checks that `-env` is refused.

## 6a. Renderers (`core/scripts/render.q`)

`q core/scripts/render.q -in <dir with stack.json> -target compose|helm -out <dir> [-image I] [-raHome /opt/ra]
[-unitPrefix p] [-dataDir /data] [-filesInImage 1]`

Renderers read **only** `stack.json` (the resolved table, one row per instance), plus target flags. One
service per instance, from its row. The bash runner (`core/scripts/stack.sh`) has no renderer: it reads
`stack.tsv`, the same rows, written by the resolver. systemd and supervisord are not targets.

| Target | Resolved with | Output |
|---|---|---|
| `compose` | `service` | `compose.yaml`: `command` = CMD; `environment` = `stack.env` + ENV; `depends_on` from AFTER (`service_healthy` when the dependency has a healthcheck); `ports` for `public`, on 127.0.0.1 for `loopback`; `volumes` from `mounts`, plus each `-extra` directory the instance refers to, at its own path; `healthcheck` from `` ready (`cmd) ``; the repo, licence and data volume, and `working_dir`. No prepare service |
| `helm` | `service` | `values.json` for the generic chart (`core/scripts/render/helm/`), which loops over `instances`: a Deployment and, with a port, a Service each; `wait-for-deps` init container from AFTER; readiness from `ready`. An instance's own files reach its pod as **ConfigMaps** (`configMaps`, and each instance's `files`): each `-extra` directory it refers to (in its command, env, mounts or `ready`), at its own path, and each `mounts` `SRC[=DEST]` at DEST, read-only (`:rw` cannot be honoured), one ConfigMap per source with each file a `binaryData` key, files starting `.` left out. In-repo sources are skipped (the app image has the repo), as is a same-path mount inside a directory already mounted. A source over 1 MB is refused; build an image `FROM` the app image and pass `-filesInImage 1` (ADDONS.md). Nothing is baked per instance |
