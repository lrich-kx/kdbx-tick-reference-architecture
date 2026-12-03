# Writing a component or an add-on

The manual for the stack model. An add-on author needs only the first section, **The page you need**,
and the worked example after it. The [reference](#reference) at the end is for RA maintainers: every rule
the resolver applies, its outputs, its refusals and the renderers. Why the model is shaped this way is
[RESOLVER.md](RESOLVER.md).

## The page you need

A **component** adds processes to a stack, or adds behaviour to processes that are already there. An
**add-on** is a component that lives outside this repo, attached with `-extra <dir>`. Both are written the
same way: one `component.q` of plain q tables, plus the q files it loads, whose qdoc says what each flag
needs. You never edit the RA's files.

**Terms.**

| Term | Is | Relationships |
|---|---|---|
| **Stack** | A system topology that combines components to do a job | Offers **external capabilities** to clients and has **qualities** (memory, concurrency, security); different stacks trade these differently. A stack **resolves** into instances with full command lines, which a **renderer** turns into a deployment (Compose, Helm; the bash runner runs it directly) |
| **Component** | A unit of composition | Declares roles, extensions and needs, and contributes to a stack's capabilities and qualities. An **add-on** is a component outside the repo |
| **Script** | A q program | **Implements one or more roles**: `rdb.q` implements `RDB`, `RDB_N` and `CHAINED_RDB` |
| **Role** | A named way to run a script, provided by a component | **Provides capabilities, declares needs,** and is **instantiated** once, or N times when scaled (`HDB_N` runs `HDB_0`, `HDB_1`, …) |
| **Instance** | One running process of a role, named by its `-procName` (`GW`, `HDB_1`) | Runs its role's script and every extension of that role |
| **Extension** | Added behaviour for an existing role | Changes what a role does, not what it is: same name, same capabilities. Can add needs and settings |
| **Replacement** | A role that takes an existing role's place under its name | How a component changes a role's definition |
| **Capability** | Something an instance can be relied on to do (`tickerplant`, `rdb`, `gateway`) | **Provided by roles, required by needs;** many roles may provide one. Internal between roles; external when an exposed instance offers it to clients. Instances may also announce capabilities at run time (QPs to the QR). Its meaning is written once, as an `@capability` in the qdoc of a script that provides it |
| **Need** | A role's declaration that it requires a capability | Satisfied by the instances that provide it, one or many, whose ports fill one of the role's flags |
| **Shared directory** | A directory that holds a stack's state, which outlives any one instance (the HDB root, the TP log, an index) | Named by a setting; has **writers** and **readers**. A deployment gives each one its own storage, at the same path in every instance that uses it |
| **Writer** | An instance that may write a shared directory (the HDB root, the TP log) | Every writer of one directory runs the same code, and that code decides which of them writes when: the TP promotes one RDB to save the day. Anything that may write is a writer, even if it rarely does |
| **Reader** | An instance that reads a shared directory and never writes it | Reads what the directory's writers write; a deployment lets it read only |
| **Target** | A deployment a renderer produces from a resolved stack: Compose, Helm, systemd or supervisord | Each target has its own column rules (see [the deployment columns](#renderers-and-runners)). The bash runner is the one target with no renderer |
| **Service manager** | The host's own process supervisor, used by the systemd and supervisord targets | Starts, orders, restarts and stops the instances. `install.sh` hands it the rendered files, and starts or stops instances only with `--apply` |
| **Sandbox path** | A shared directory an instance may write or read, as a systemd drop-in (`ReadWritePaths=`, `ReadOnlyPaths=`) | Enforced only where the unit also sets `ProtectSystem=`, which the systemd target does not yet |
| **Start order** | The order instances start in, from `AFTER` | Each dependent waits for its upstreams' readiness. On supervisord it is a `priority=` per program |

A flag for an instance's current state (degraded, ready, healthy) is its status, not a capability. Leadership
and end-of-day saving keep their components' own terms: the leader and follower RDBs, the writedown RDB.

**The file.** `component.q` sets `.comp.name` (shown in `-show`), `.comp.core` (the core version it was
written against, `"1.0.0"`; a different major version is refused), and optionally `.comp.requires` (a
symbol list of other components it needs: `` enlist `$"dual-mode" ``) and `.comp.modules` (KDB-X modules
its q files `use`, checked before start-up). `.comp.dir` is set to the component's own directory before the
file loads; use it for your own paths. `component.q` is read only by the resolver: nothing it defines
reaches a process, so put the tables and functions your processes use in the q files you `load`.

**Two verbs.**
- *Add a role*: a row in `.comp.roles`. A row with `replace` set is a replacement for an existing role.
- *Extend a role*: a row in `.comp.extend` that names the role and the q files to `\l` after its script.
  Extensions load in component order, then in row order, so a later component builds on an earlier one.

**A role declares what it provides; a script declares what it needs.** `provides` is a column of the role's
row. A need is an `@needs` line in the qdoc header of the script or extension file that reads the flag,
right below that flag's `@param`, so an extension's needs come with its file:

```q
// @param -tpPort {long} the tickerplant to subscribe to
// @needs tickerplant
// @param [-idbPort] {long} the intraday database, when the stack has one
// @needs idb
// @param -rdbPort {long} my worker set's own RDB
// @needs rdb-replica pair
```

**The tables.** Each is `flip` of a column list, one row per line. Give only the columns you use; the rest
take their defaults.

| `.comp.roles` | |
|---|---|
| `name` | The role's name, and the instance's `-procName`. A scaled role's name ends in `_N` |
| `script` | The q script, relative to the repo root, or absolute |
| `port` | A setting name (`` `GW_PORT ``), or a literal token (`"rp,$REST_PORT"`). A scaled role gives `` (`BASE;stride;offset) ``: port = BASE + stride×index + offset |
| `args` | Argument tokens, each one argument. `"$VAR"` expands a setting. A conditional argument is `` .res.when[`SETTING;tokens] `` |
| `provides` | The capabilities this role provides, as symbols (`` `tickerplant ``, `` `rdb ``) |
| `expose` | `` `internal `` (default), `` `loopback `` (127.0.0.1 on the host), or `` `public `` |
| `scale` | The setting holding the instance count, for a role named `…_N` |
| `writes` | Settings naming the shared directories this role may write, even if it rarely does (a follower RDB writes the HDB once promoted). Every writer of one directory must run the same code: writers with different scripts or extension files are refused. Each is a setting ending `_DIR` |
| `reads` | Settings naming the shared directories this role reads and never writes (an RDB replays the TP log, `TPLOG_DIR`). A directory no instance in the stack writes can't be read: it is refused |
| `mounts`, `ready`, `env` | Deployment: files made available (`SRC[=DEST][:rw]`), a readiness check (`` (`q;expr) ``, `` (`http;path) `` or `` (`cmd;line) ``), process environment (`` `NAME!"value" ``) |
| `image` | The container image, as a setting (`"$PYKX_IMAGE"`), when the instance needs more than q. Default: the renderer's `-image` |
| `replace` | `1b` makes this role a replacement for an earlier role of the same name; that role's needs go with it |

| A need | |
|---|---|
| `@param -flag` | The flag the providers' ports fill, on every role whose script (or extension file) it is in. On Compose and Helm a flag ending `Port` is followed by the same flag ending `Host`, naming the instances' services (`-hdbHost hdb`) |
| `@needs <capability>` | The capability it needs, directly below the flag's `@param` |
| `[-flag]` | Optional: no match emits nothing. Without brackets, no match is refused |
| `{long[]}` | Many: every provider's port, in stack order. `{long}` takes exactly one |
| `pair` | Only the match with my index (a scaled worker and its partner) |
| `nowait` | Start without waiting for the matches. By default an instance starts after them |
| `pull`, `push`, `both`, `register` | The need's flow: which way data moves along it. `pull`, the default when none is written, from the provider to the needer (an RDB's `-tpPort`); `push` from the needer to the provider (an FH's `-tpPort`); `both` (an RTE's); `register` for a control edge that carries no data (an HDB's `-tpPort`, for end-of-day reloads). At most one |

**A file names the settings it reads.** A file that reads a setting with `getenv` says so with an `@env`
line in its header, beside the `@param`s. A container gets only the settings its files name, so a setting a
file reads without an `@env` is missing on Compose and Helm (the lint refuses it). A readiness check's script is not one of those files (see [Readiness](#readiness)). Name a setting that
something the file loads reads too, such as q itself or a Python library:

```q
// @env PROBE_COLOUR the colour every probe line is printed in
// @env HF_HUB_OFFLINE read by the transformers library this file loads: 1 uses only cached models
```

**Generate them.** After you edit an `@param`, `@needs` or `@env`, run `core/scripts/catalog.sh <your dir>`:
it writes `needs.q` beside your `component.q`, and the resolver refuses a stale one.

**Need or registration.** A need is fixed when the stack resolves; a process that can join a running stack registers itself instead (see [Registration](#registration)).

| `.comp.extend` | |
|---|---|
| `role` | A role name (`` `GW ``, `` `HDB_N ``), a list of them, or `"$SETTING"` holding instance names |
| `load` | q files loaded into the instance after its script, in order |
| `args`, `env` | Added to the instance's arguments and environment |
| `writes` | Shared directories the row's files may write, added to the instance's own (intraday-writedown's `rdb-writedown.q` makes a follower RDB a writer of `IDB_DIR`) |
| `reads` | Shared directories the row's files read, added to the instance's own |
| `when` | A setting name: the row applies only when that setting is set and not `0` |
| `mounts`, `ready`, `expose`, `resources`, `placement`, `image` | Change the instance's deployment. Two rows changing the same one on an instance are refused |

**Settings.** `.comp.defaults` is a dictionary of setting names to string defaults (`$VAR` expands one
already known). A default may be a niladic function that reads settings with `.res.env`, computed once all
plain defaults are known. That is the only place for logic: a lambda in a table is refused, so a row names
a computed setting instead (in `when`, or a `role` of `"$SETTING"`). The environment overrides any default,
and `-show settings` prints each value and where it came from. The first component to declare a setting owns its
default, so an add-on can't change core's `ANALYTIC_DIR`, say, by declaring it again: set it in the
environment of whatever runs the resolver. `.comp.serviceDefaults`, a dictionary of some of those names to
strings, replaces their defaults when the stack resolves for containers (`-hostMode service`): core's puts
`DATA_DIR`, under which every shared directory defaults, at `/data`, and sends logs to stdout
only (`LOG_STDOUT=1`, `LOG_FILE=0`).

**Catalog files.** `.comp.catalog` lists q files every q process loads (tables, tiers, validators).
**Schemas.** `.comp.schemas` lists directories of table schemas, joined onto `SCHEMA_DIR` whoever set it.
**Processes set themselves up**: a process creates the directories and links it needs when it starts.

**Inside an extension file.** It runs in the instance's process after the role's script, so the role's
functions already exist; on the GW, so do the analytics `-analyticsDir` loaded. Read your own arguments
with `.Q.opt .z.x`, and your settings with `getenv`, each named by an `@env`. To wrap a function of any rank, so that a check runs
before it, make the wrapper variadic with `(')[f;enlist]`; write it that way round, because an expression
starting `'[` parses as a signal:

```q
.my.guard:{[f;a] .my.check[]; f . a};      / a: the call's arguments, as a list
.gw.query:(')[.my.guard .gw.query;enlist];
```

**Names an extension leaves alone.** `tick.q` loads the TP's extensions before `.u.tick` boots, and the boot
assigns the TP's state: `.u.i`, `.u.j`, `.u.L`, `.u.l`, `.u.d`, `.u.t` and `.u.w`. Anything an extension defines
under those names is replaced, so put its own names under a namespace the component owns (query-scaling's
are under `.u.qs`). The RDB-to-TP protocol is the core's: wrap `.u.regRDB`, `.u.rdbReady` and `.u.eodAck`,
and never redefine them or the RDB's `.u.endAs`. In any process, never assign `.z.ts`, `.z.pc` or a root
`upd`: add to `.timer.funcs` and `.hooks.pc`, and subscribe with `.sub.add` (`core/utils/sub.q`).

**Seeing the result.** `q core/scripts/resolve.q -show -components a,b -extra <dir>,…` prints the resolved
stack: one row per instance, with its port, exposure, contributing components, loaded files and command
line. With no arguments it prints its usage. Every renderer reads the same table, and every refusal names
the component and row at fault and what to change. Core is always included; `-extra` directories load
after every `-components` entry. Run `-show` without your add-on first: it lists the role names, flags and
exposures you can extend. `-show capabilities` prints the stack's wiring: each capability, what it means, the
instances that provide it and the instances that need it, by flag.

**Read the cards first.** Every component has a generated `CARD.md` beside its `component.q`
([CATALOG.md](CATALOG.md) lists them): its purpose, and for each role the script's overview, its flags with
what each means and needs, what it provides and the command line it resolves to; its extensions; the
capabilities it provides; its settings with their comments. Each root stack has one in `stacks/`, with its
capability map. A card answers what the role you extend reads, needs and provides without opening its
script, README or ARCHITECTURE.md, and `core/scripts/catalog.sh <your dir>` writes your add-on's.

**Readiness.** An instance reports its own readiness in `ready`; `stack.sh up` waits for every check, and Compose and Helm run it as a healthcheck and a readiness probe (see [Readiness](#readiness)).

**Scaling a running stack.** `stack.sh scale RA_SCALE=4` re-resolves and applies; on Compose and Helm, re-render and apply (see [Scaling](#scaling-a-running-stack)).

**Where things run. `loopback` means 127.0.0.1 on Compose, and cluster-internal on Helm; on the bash
runner a process binds whatever its script binds. A component's directory is made available, at the same
path, to every instance that refers to it, so don't list it in `mounts`. A file outside it (a policy file
kept elsewhere, say) needs a `mounts` entry.

**Other processes.** The RA renders q processes only. An add-on that needs a proxy, an identity provider or
anything else ships its own Compose file that `include`s the rendered project (`components/mcp/compose.yaml` is the in-repo example). The rendered `compose.yaml` reads `RA_REPO`
and `QLIC`, the licence directory (default `~/.kx`, mounted at the images' `/run/secrets/kx`), from a `.env` beside it. The same file can merge small overrides over a rendered
service, such as `user:` when a process must run as the host's uid; the RA itself sets no uid. On Helm, an add-on's own
files reach pods as ConfigMaps (up to about 1 MB each): every `-extra` directory an instance refers to, at its
own path, and every `mounts` source, at its destination, read-only. Files whose names start with `.` stay
behind. A larger add-on builds an image `FROM` the RA app image (`core/scripts/render/docker`, target `app`),
copying each of those sources to the same path, and renders with `-image <it> -filesInImage 1`:

```dockerfile
FROM kdbx-ra:app
COPY --chown=kx:kx . /abs/path/of/my-addon/
```

**Images.** An instance needing more than q sets `image`: `app-pykx` or `app-cuvs`, or for KX Dashboards an `app-dashboards` it builds.

## Worked example: a probe

An add-on that adds one process and extends the gateway. Its directory holds `component.q`, `probe.q`
and `probe-gw.q`, and the `needs.q` that `core/scripts/catalog.sh tests/resolver/fixtures/probe` generates.

```q
/ component.q
.comp.name:`probe; .comp.core:"1.0.0";
.comp.defaults:`PROBE_PORT`PROBE_INTERVAL!("5040";"5000");
.comp.roles:flip `name`script`port`args!flip enlist
  (`PROBE; .comp.dir,"/probe.q"; `PROBE_PORT; ("-interval";"$PROBE_INTERVAL"));
.comp.extend:flip `role`load!flip enlist
  (`GW; enlist .comp.dir,"/probe-gw.q");
```

```q
// @kind extension
// @name tests/resolver/fixtures/probe/probe-gw.q
// @fileoverview Adds .probe.ping to the gateway, which answers `pong.

.probe.ping:{[] `pong};
```

```q
// @kind script
// @name tests/resolver/fixtures/probe/probe.q
// @fileoverview Calls the gateway's .probe.ping every -interval ms and prints the answer.
// @param -gwPort {long} the gateway's port
// @needs gateway
// @param [-gwHost] {string} the gateway's host; empty on the bash runner
// @param -interval {long} the interval, in milliseconds

o:.Q.opt .z.x; h:hopen `$":",(raze o`gwHost),":",first o`gwPort;
.z.ts:{-1 string h(`.probe.ping;::)}; system "t ",first o`interval;
```

`-show` then lists one new instance, `PROBE`, internal, with `-gwPort` filled from the GW's port, and the
GW loading `probe-gw.q` after the RA's own extensions. Nothing else changes. This add-on is
[`tests/resolver/fixtures/probe/`](tests/resolver/fixtures/probe/), and `tests/resolver/compose-live.sh iw
tests/resolver/fixtures/probe` (or `helm-live.sh`, the same) deploys it and asks the GW for `.probe.ping[]`.

## Reference

For RA maintainers. An author never needs this section; it adds what the resolver does with the tables
above. [CATALOG.md](CATALOG.md) indexes the generated cards, as a lookup.

### Running it

```
q core/scripts/resolve.q [-show [settings|capabilities]] [-out <dir>] [-components c,...|all] [-extra dir,...]
                         [-scale n] [-hostMode local|service] [-contract <dir>]
```

The resolver loads `core/component.q`, then each `-components` entry through its `.comp.requires`
(dependency order, each once), then each `-extra` dir (its requires first, a relative path made
absolute); `.comp.core`'s major must equal `core/VERSION`'s, and its generated `needs.q` must be current (see
[Needs from the source](#needs-from-the-source)). It composes the settings, unions every `.comp.roles`,
`.comp.needs` (from `needs.q`) and `.comp.extend` in that order, applies replacements, expands instances,
fills needs, binds extensions, validates and writes its outputs. It starts nothing. The flags are not
`-c`/`-m`/`-e`/`-x` because q reserves those: `core/scripts/stack.sh` takes the short forms, and its
`-e <file>` sources the file (`set -a`) first, as its `-f <file>` does a [stack file](#stack-files); the resolver reads no settings files (`-env` is refused).
`-scale` sets `RA_SCALE` (default 1). `.comp.version` is read only by `tests/test_components.py`.

### Stack files

A stack file names a whole stack in one file, so a stack such as tick + auth + dashboards is shared as a file
and not as a command line: `core/scripts/stack.sh up -f <file>` starts it, and every other action takes `-f` too.
It is a settings file, as `-e` takes (shell `NAME=value` lines, with or without `export`), in which three names
are the composition:

| Name | Is | As |
|---|---|---|
| `STACK_COMPONENTS` | the repository's components | `-c` (comma or space separated; `all`) |
| `STACK_ADDONS` | add-on directories; a relative one is relative to the file's directory, so the file travels with a checkout | `-x` |
| `STACK_SCALE` | the scale | `-m` |

Every other line is a setting of the stack. [`config/sample.stack.env`](config/sample.stack.env) is one; the
name `<stack>.stack.env` is the convention a tool lists them by.

The format is the `-e` file's because that file already was most of a stack: the stack's settings, in the one
format the bash runner, `monitor.sh` and the tools beside a stack read. A second format would have needed its
own parser in bash and in q, and a stack would still have been two files, its composition and its settings.

Precedence, lowest first: the caller's environment; the stack file; the `-e` file; the flags.

- `-c`, `-x` and `-m` beside `-f` each **replace** the file's `STACK_COMPONENTS`, `STACK_ADDONS` or `STACK_SCALE`
  (`-c ""` is core alone, `-x ""` no add-ons); they never add to it.
- The file's settings override the caller's environment, as an `-e` file's do. `-e` beside `-f` is sourced after
  it, so its settings override the file's.
- `STACK_SCALE` (or `-m`) sets `RA_SCALE`, over an `RA_SCALE` line in either file.

A file that names a component the repository does not have or that is not a component's name (letters, digits,
`_` and `-`: a path such as `../../x` is not one), an add-on directory that is missing or has no `component.q`, or
a scale that is not a positive whole number is refused before anything resolves, with the file's name in the
message (`Stack file <file>: unknown component ...`). The two lists are split without pathname expansion, so a `*`
in one is a character. `stack.sh up` records the file in `stack.args`, so `stack.sh scale` re-resolves with its
settings: it reads the file again through the same reader, and refuses, naming the file and changing nothing, when
the file has gone or no longer reads.

`core/scripts/stackfile.sh` is the one reader. A bash script sources it and calls `stackfile_load <file>`, which
exports the file's settings and leaves `SF_FILE`, `SF_COMPONENTS`, `SF_ADDONS` (absolute, comma separated) and
`SF_SCALE`; `stack.sh` does. Anything else runs `core/scripts/stackfile.sh <file>`, which prints `file=`,
`components=`, `addons=` and `scale=` lines. The resolver never reads the file: it takes `-components`, `-extra`
and `-scale`, and the settings from its environment, as before.

The Stack Visualizer reads a stack file with `viz/viz.sh -f <file>`, and its Save writes one to the per-user
config directory (`$KDBX_STACKS_CONFIG`, else `${XDG_CONFIG_HOME:-~/.config}/kdbx-stacks`), holding the settings
the stack on screen was resolved with (those of `viz.sh -e` included) and its composition last; see viz/README.md,
Start page.

### Settings

1. `RA_HOME` stays the literal `$RA_HOME` all the way to `stack.json`; the runner and renderers place it.
2. Plain defaults, in component order: the first component to declare a name wins; its value is the
   environment's if non-empty, else the string with each `$VAR` expanded against the settings known so
   far (then the environment). There is no `${...}`; a component's own paths use `.comp.dir`. With
   `-hostMode service` a name in the component's `.comp.serviceDefaults` takes that string instead (source
   `<component>:service`); a service default for a name the component doesn't declare is refused.
3. `SCHEMA_DIR` (core's default or the environment's) is joined with `:` to each component's
   `.comp.schemas`, in component order, a directory already in it skipped; its source reads
   `core+dual-mode` or `env+dual-mode`. A relative directory is under `$RA_HOME`; one that is not a
   directory is refused.
4. `RA_SCALE`, `S_FLAG` (0) and `RA_COMPONENTS` (the stack's components, core excluded).
5. Computed defaults, in component order then key order: unless the environment set the name, the
   function's string replaces any earlier default. Examples: core's `NO_PERSIST`, dual-mode's
   `DM_VECTOR_HDBS`, gpu's `GPU_DESIGNATED_HDBS` and `GPU_LD_LIBRARY_PATH`.

Every declared name is a runtime setting, written with its value to `stack.env` and `stack.json`'s `env`
when non-empty. `-show settings` prints `setting value source` (`env`, a component, `-scale`, `resolver`).
Most settings only fill command lines (`"$HDB_DIR"`), which the resolver expands; a process reads few
itself. An instance's `settings` are those it reads: the `@env` of its script, its extension files, every
catalog file and core's common files (`.comp.common`, the files `core/utils/main.q` loads), kept when set.
Compose and Helm give a container only these (about 12 of the 50-odd in a stack), plus its own `env`. The
bash runner's processes inherit the whole `stack.env`, as the tools beside a stack do (`stack.sh env`).

### Rules beyond the column tables

- **Roles.** A duplicate name without `replace`, or a `replace` with nothing to replace, is refused. A
  replacement keeps the original's position; the needs earlier components declared for it are dropped,
  their extensions stay. A literal port token's port is the digits after its last comma; `rp,` ports are
  exempt from the duplicate-port check. `resources` and `placement` exist only on extension rows. `image` is a
  string, `$VAR` expanded in `stack.json` (a symbol `` `S `` means `"$S"`); empty, or a setting that is
  empty, means the renderer's `-image`.
- **Needs** match every other instance that provides the capability, in stack order. An extension file's
  `@needs` is a need of every role its row names (intraday-writedown's `-idbPort` on the GW). A row whose
  role is a `"$SETTING"`, or that has a `when`, may not load a file with `@needs`: a need has no condition.
- **Extensions.** `` `HDB_N `` covers every `HDB_i`; a `"$SETTING"` role holds names separated by spaces
  or commas. A role naming nothing in the stack is not an error (dual-mode's `BATCH` row), and its `load`
  files still reach `stack.env` as `RA_EXT_<NAME>`. `load` files go to the instance's `RA_EXT_<NAME>`, which
  the role's script loads at `.ra.extend[]`; `.comp.catalog` files go to `RA_EXT_ALL`. An override column
  replaces the role row's value, it doesn't merge.
- **Arg items** are string tokens (one argument each, `$VAR` expanded, spaces kept) or
  `.res.when[SETTING;tokens]`. No cell of a table may hold a function at any depth.
- **Command line**: `q $RA_HOME/<script> -p <port> <args> <needs> <extension args> -s $S_FLAG
  [-E $TLS_MODE] -procName <name>`, with `-E` when `TLS_MODE` is set and not `0`.
- **Host mode.** `local` (the bash runner) emits no host flags. `service` (Compose, Helm) names each
  instance's host by its service name, `name` lower-cased with `_` → `-` (`chained-rdb`).
- **Order.** Stack order is component order, then row order; scaled roles expand index-major at the first
  row with their scale setting, across every row with it (`RDB_0 HDB_0 QP_0 RDB_1 …`). Start order is
  topological over `wait`, stack order breaking ties.
- **Processes set themselves up**: the HDB and IDB create the HDB root, the TP its log directory, the
  writedown RDB `IDB_DIR`, a dual-mode reader HDB its index link. `writes` creates nothing.
- **Shared directories.** A shared directory is a setting ending `_DIR` in a `writes` or `reads` cell; any other
  name there is refused. An instance's reads are its role's and its extension rows' `reads`, less what it writes.
  Every directory an instance reads must be written by some instance in the stack (by value), or it is refused: a
  shared directory is state the stack produces, so files a stack only ships (`SCHEMA_DIR`) are not one.
- **Writers.** An instance's writes are its role's `writes` and those of every extension row applied to it.
  Every writer of one directory (by value: two settings naming one path count as one) runs the same code: the
  same script and the same extension files, in any order. Keeping several writers safe is that code's job: an
  RDB saves the day only while its `MAIN_FLAG` is set, and the TP sets it on one at a time. Writers running
  different code are refused, naming the two instances and their files.

### Registration

A need fills a command line once, so it can't name an instance added later. Anything that can join a running
stack registers itself with the process that must know about it, over a connection it opens and keeps:
- **HDBs with the TP.** Core's `HDB` and query-scaling's `HDB_N` need the `tickerplant` as `-tpPort` (with
  `wait`), and `hdb.q` sends `.u.registerHdb[`procName`host`port!…]` at start-up, retrying briefly and then
  on its housekeeping timer, which is also how it registers again after the TP restarts. `host` is the HDB's
  service name when it was given `-*Host` flags (Compose, Helm), else `localhost`. The TP keeps `.u.hdbs`,
  keyed by that connection; a closed connection leaves it. Whichever RDB owns the end-of-day save (the leader,
  intraday-writedown's replacement, or a follower the TP promoted) calls `.rdb.reloadHdbs[]` after it, which
  reads `.u.hdbList[]` from the TP and reloads each HDB; doc-ingest reads the same list. A component that
  replaces the RDB calls `.rdb.reloadHdbs[]` from its own `.rdb.eod`; another HDB role running `hdb.q` gets
  `hdb.q`'s `-tpPort` need with the script.
- **QPs with the QR.** `qp.q` sends `.qr.register` once it has its database peers, and again when it
  reconnects or its capabilities change; the QR keys `WORKERS` by the connection.

### End of day

The TP rolls the day over by arrival time: the first message or timer tick after midnight sends `.u.end` to
every subscriber and opens the next day's log. A published table's `time` is a timespan with no date, and
the TP keeps a `time` the publisher sends. So a role that publishes derived rows, such as bars, can't publish
the day's last interval after midnight: it arrives in the next day's log and the next day's RDB, stamped as
the end of that day, and a subscriber that replays the log on reconnect reads the day as already done. Such a
role finishes the day's last interval in its own `.u.end` and writes it into the date `.u.end` receives,
never through the TP.

### Outputs

`-show` prints one row per instance in start order: `name role port expose from load cmd`, where `from` is
the declaring component, then every component whose needs or extensions changed the instance. `-out <dir>`
writes the same rows, TAB-separated, with lists separated by `\x1f`:

- `stack.tsv`: `NAME PORT AFTER ENV CMD READY` in start order, `ENV` holding `RA_EXT_<NAME>`, `RA_EXT_ALL` and
  the instance's env, `READY` the `ready` check's kind and value. The bash runner reads it.
- `stack.env`: `K=V` for every runtime setting. `stack.modules`: the declared KDB-X modules.
- `stack.json`: `instances`, `env`, `capabilities`, `hostMode`, `components`, `modules`, `extras`, `addons`. Each instance
  has `name role port token svc expose from load after env cmd`, `index` and `host` where they apply, and
  `settings provides writes reads mounts ready resources placement` when set (`settings`: the names of the stack's
  settings it reads, whose values are in `env`). Renderers read only this.
  `capabilities` is the capability map, one entry per capability: `capability providers neededBy flow
  external meaning note`. `neededBy` is `INSTANCE -flag`; `flow`, one per `neededBy` entry, is that need's
  flow: `pull` (data from the provider to the needer, the default), `push`, `both` or `register`;
  `external` is true when an exposed (loopback or public)
  instance provides it; `meaning` is the `@capability` in a providing role's file, read from its header in
  plain q; `note` says where a replacement changed the provider (intraday-writedown's `RDB` no longer
  provides `rdb`, so `CHAINED_RDB` does). `-show capabilities` prints the same.
  `components` is the stack's components in order, core excluded, add-ons last. `addons` says which of them are
  add-ons and where each came from: an object from the add-on's name to its directory (absolute), `{}` when the
  stack has none; a component is an add-on exactly when it is a key of it, and an instance is an add-on's when
  the first name in its `from` is. Every other component's directory is `$RA_HOME/components/<name>`. `extras`
  is the `-extra` directories as given (absolute), kept for the readers that have it; an add-on refused as it
  loaded is in `extras` and not in `addons`.

On refusal, with `-out <dir>`, the resolver writes `<dir>/refusal.json` (and no `stack.json`, `stack.tsv` or
`stack.env`); a stack that resolves removes a stale one, and the exit status and message are unchanged. It holds `kind`
(`writers`, `unmet`, `ambiguous`, `cycle`, `reader`, `port`, `requires`, `pin`, `stale`, `missing`, or `other`),
`message` (the text after `resolve: `), the facts that apply (`instances`, `setting`, `capability`, `flag`,
`component`, `addon`, `dir`, `fix`, `componentCore`, `core`, `note`), and `stack`: the `stack.json` object
as far as it was resolved, which for the writer rule is every instance. In `stack.json`, an instance whose role replaces
an earlier component's carries `replaces`, that component's name.

A refusal raised while a `component.q` loads names that component: `component` (its name), `dir` (its directory:
absolute for an add-on, `$RA_HOME/components/<name>` otherwise) and `addon` (true when it came from `-extra`).
Three kinds are its own:

| `kind` | Refused because | Also holds |
|---|---|---|
| `pin` | its `.comp.core` is of another major than this core | `componentCore` (the core it was written against) and `core` (this one). No `fix`: the add-on has to be updated |
| `stale` | its `needs.q` is out of date, or missing though its files declare `@needs` or `@env` | `fix`, the command that regenerates it: `core/scripts/catalog.sh <dir>` for an add-on, `core/scripts/catalog.sh` otherwise, run from the repository root |
| `missing` | an `-extra` directory has no `component.q` | `component` is the directory's name |

Any other refusal at load (a table that is not one, a lambda, a bad default) keeps the kind `other` and gains
`component`, `dir` and `addon`. `fix` is always a command line, present only where a command is the fix.

When the component is an add-on, the resolver leaves it out and resolves the rest before it refuses, so `stack`
is the whole stack without that add-on (its directory is still in `stack.extras`, and it is not in
`stack.addons` or `stack.components`): a reader draws the rest and marks the add-on with `message` and `fix`. The
first refused add-on is the record, in place of any refusal after it, which its absence may have caused (a need
only it provided). The message and exit status are those of the add-on's refusal. An internal error after an add-on
was refused (a fault of the resolver, not a refusal) does not replace the record either, but it is not hidden: it is
printed to stderr as `resolve: internal error: <error>` on the line after the add-on's message, and the record carries it as
`note` (`internal error: <error>`), with `stack` as far as the resolver got. A repository component refused
at load still stops the resolver there, with an empty `stack`. The catalog step (`-contract`) stops at the first
refused add-on, as before.

`render.q` also writes `units.json` beside every target's files: what it made of each instance and each shared
directory, so a reader such as the Stack Visualizer's deployment view places an instance without knowing the naming
rules. `units` has one entry per instance, in `stack.json`'s order: `instance`, `unit` (the Compose service, the Helm
Deployment, the systemd unit `<project>-<svc>.service`, the supervisord program `<project>-<svc>`), `kind` (`service`,
`Deployment`, `unit`, `program`), `group` (the Compose project, the Helm release, the systemd target; none on
supervisord), `image` (Compose and Helm), `ports` (published to the host on Compose, the Service's on Helm, the
instance's own on systemd and supervisord), `expose`, and on Helm `serviceType` and `replicas`. `volumes` has one entry
per shared directory: `name`, `setting`, `path`, `kind` (`named`, `pvc`, `host`), `writers` and `readers`, and on Helm
the PVC's `claim`, `accessMode`, `storageClass` and `size` from the chart's own `values.yaml` (a values file given to
`helm` is not seen).

`-contract <dir>` saves the unioned tables and manifests to `<dir>/contract` (`core/scripts/catalog.q`),
reading no `needs.q`, for the catalog step and the qdoc lint.

### Needs from the source

`core/scripts/catalog.sh [-check] [add-on-dir ...]` is the catalog step. It saves the contract, then
`core/scripts/generate.q` reads the qdoc header of every role's script and extension file with a qdoc parser
(`core/scripts/qdoc.q`: the pure-q parser when it is on the module path, else `kx.ax`'s qdoc; `RA_QDOC=qdocparser`
or `RA_QDOC=ax` forces one, and the catalog step prints which module it used), and of every catalog file and common
file, and writes what they declare to `needs.q` beside each `component.q`:
`.comp.needs`, the table the resolver reads; `.comp.env`, each of the component's own files that names
settings with `@env`, with those settings; and `.comp.needsFrom`, the files they came from with an md5 of
each one's header. A component whose files declare neither has no `needs.q`. With no directory it covers every
component in the repo; with directories, those add-ons. `-check` writes nothing and fails when anything
differs. The rows come in role order, each role's script then its extension files in row order, each file's
`@needs` in its order. A need belongs to a role, so a component that borrows another's script records that
script's `@needs` as its own; a file's settings are the same whoever loads it, so only the component whose
directory holds the file records its `@env`. A catalog or common file belongs to no role and may not declare
`@needs`.

The pure-q parser is `kx.ax.qdoc.parser`, which ships inside kx.ax as a sub-module of qdoc (`ax/qdoc/parser.q`),
or, where that isn't installed, the standalone `kx.qdocparser`; the first found wins. `kx.ax.qdoc.parser` is in
review as a draft merge request on ax-modules, where kx.ax's qdoc is maintained:
https://gitlab.com/kxdev/kdbx/modules/ax-modules/-/merge_requests/25. Until a kx.ax release includes it, an
installed kx.ax gives the catalog step its qdoc, which reads the same headers, more slowly and with PCRE2.

The resolver never parses: it loads `needs.q` and refuses it when a recorded file is no longer the
component's, when a header's md5 differs, or when another of its files declares `@needs` (or, in its own
directory, `@env`), naming the component and saying to run the catalog step. A component.q that sets
`.comp.needs` or `.comp.env` itself is refused, as is one other than core that sets `.comp.common`.
`core/scripts/needs.q` holds the reading (`.needs.build`, which takes the parser as an argument), the
rendering and the check, in plain q.

### Cards

After the needs, `core/scripts/catalog.sh` resolves each root stack (`STACKS` in `tests/resolver/stacks.sh`, with
its scale) and each component on its own, in a clean environment, and `core/scripts/cards.q` writes the cards:

- `CARD.md` beside each `component.q`: the README's `## In a stack`; per role, its script's `@fileoverview`
  (once per card, and only on the card of the component that owns the script), its `@param` flags with their
  `@needs`, its contract row's facts (provides, replace, scale, exposure, writes) and the command line it
  resolves to in the smallest root stack that has it (else the component's own stack, or its refusal); per
  extension row, what it adds and its files' qdoc; each capability it provides with its `@capability`; and
  its settings, grouped by the comment above them in `component.q`, each with its trailing comment.
- `stacks/<stack>.md` per root stack: its instances and its capability map (as `-show capabilities`), and a link to
  its page in the Stack Visualizer.
- `stacks/<stack>/stack.json` per root stack, as the resolver wrote it, or `stacks/<stack>/refusal.json` for a root
  stack it refuses (the other file is removed). These snapshots are what the Stack Visualizer draws on the
  documentation site: `scripts/gen-docs-symlinks.sh` copies them with the built app (`viz/dist`) to `docs/viz/`, and
  the cards' and CATALOG.md's `viz/index.html?stack=<stack>` links open them. A refused root stack gets a snapshot
  but no card, and the catalog step exits 1 after writing the snapshots, naming it.
- `CATALOG.md`: the index, with every capability and the roles on each side.

Paths are from the repo root, and an add-on's own directory reads `<dir>`, so a card is the same on every
machine. `tests/resolver/catalog.sh` fails when any card or snapshot is stale.

### Script qdoc

Each role's script, and each extension file, says what it is in a qdoc header: the comment block it starts
with, followed by a blank line (a block directly above a definition documents that definition). The wiring
stays in the contract, so a header has no usage line and doesn't say who connects to whom.

| Tag | |
|---|---|
| `@kind script` | On a role's script; `@kind extension` on an extension file |
| `@name` | The file's path in the repo (an add-on outside it: its path in the add-on): qdoc attaches a block to the next definition, so the name is explicit |
| `@fileoverview` | What the role does, seen from outside; on an extension file, what the extension adds to the role |
| `@param -flag {type} meaning` | One per flag the file reads; `[-flag]` when it is optional, `{type[]}` for a list |
| `@needs <capability> [pair] [nowait] [pull\|push\|both\|register]` | Directly below the `@param` of a flag that providers' ports fill (see [the page you need](#the-page-you-need)); a flow word, `pull` when none is written (see the table there). The lint refuses any other word, and two flows |
| `@capability <name> <meaning>` | What a capability the role provides means, written once in the repo |
| `@env <SETTING> <meaning>` | A setting the file reads from the environment, or that something it loads reads (q's `SSL_*`, a Python library's variables). Also in the headers of catalog files and core's common files, which have no `@kind`. No default: that is the setting's `.comp.defaults` |
| `@see` | A file in the repo, or a q name |

An extension point gets standard qdoc on its definition (`@kind function` or `data`, `@name`, `@fileoverview`,
`@param`, `@returns`) and `@category extension-point`. `core/scripts/doclint.q` parses the comments with the same
qdoc parser, at catalog time only, and checks every component, and every test fixture: every flag their rows pass
to a role, through its args, needs or extension rows, has an `@param` in the role's script or one of its
extension files; every `@param` flag is read by its file (a `-<tier>Port` or `-<tier>Host` may be read by a name
the file builds); every `@see` names something that exists; every capability in their `provides` has an
`@capability` in a file of a role that provides it; every `@needs` is directly below a flag's `@param` and well
formed; every capability an `@needs` names is provided by some role; in each script, extension file, catalog
file and common file that calls `getenv`, every declared setting its code names (`` `NAME ``) has an `@env`, and
every `@env` names a declared setting (an `@env` the code doesn't visibly read is allowed, for q's and a
library's own variables). q's one-letter options and `-procName` need no `@param`.

Each component's README opens with a fixed section, its first `##` heading, which the lint also checks and the
component cards read:

```markdown
## In a stack

- **Purpose:** the job the component does in a stack, in a line or two.
- **External capabilities:** what a client of the stack can call that it could not before, or "none".
- **Qualities:** the qualities it changes (memory, concurrency, durability, security, ...), and how.
```

`tests/resolver/doclint/` holds a case for each rule.

### Refusals

The resolver stops at the first problem, printing `resolve: <message>` and exiting 1. Each message names
the component and row (`component <c>, .comp.<table> row <i> (<name>)`), or the instances, and says what
to change. It refuses: an unknown column; a table that is not a table; a lambda in a table; a
`.comp.defaults` that is not a dictionary, a default that is neither a string nor a function, or a function
that fails or returns no string; a `.comp.serviceDefaults` that is not a dictionary of strings, or that names a setting the component does not declare; a `.comp.schemas` entry that is not a directory; a `.comp.core` of another major; a duplicate role without `replace`; a
`replace` with no original; a bad `expose`; a scaled role without `_N` or the reverse; a scale setting that
is not a number; a bad `port`; a hand-written `.comp.needs` or `.comp.env`; a `.comp.common` outside core; a stale `needs.q`; an `-extra` directory with no `component.q`; a need without `arg` or
`provides`; a need nothing provides (not optional); several matches for a need that takes one; two extensions setting one column on one instance; two instances on one
port; writers of one directory that run different code; a `writes` or `reads` setting not ending `_DIR`; a reader of a directory no instance writes; a `wait` cycle; `-env`. `tests/resolver/negative/` holds a case
for each.

### Renderers and runners

`q core/scripts/render.q -in <dir> -target compose|helm|systemd|supervisord -out <dir> [-project kdbx-tick] [-image I] [-raHome /opt/ra]
[-filesInImage 1]` reads `stack.json`: resolved with `-hostMode service` for Compose and Helm, or `-hostMode local` for systemd and supervisord (each refuses the other's). Each shared directory an instance writes or reads is a volume named after
its setting (`HDB_DIR` → `hdb`, `TPLOG_DIR` → `tplog`; one path, one volume), mounted at the setting's path,
read-write in its writers and read-only in its readers. `-project` names the
Compose project and the Helm release. `-image` is the image of every instance that names none: by default
`kdbx-ra:dev` on Compose and `kdbx-ra:app` on Helm (below).

| Target | Output |
|---|---|
| Bash runner | No renderer: `core/scripts/stack.sh up -c <components> [-m N] [-x dirs] [-e file]`, or `up -f <stack file>` ([Stack files](#stack-files)), resolves and runs `stack.tsv` (then `status`, `summary`, `print`, `restart NAME`, `scale SETTING=n`, `down`, `env`). `summary` is a table of every instance: port, pid, up or DEAD, uptime and what it starts after, then the count; it exits with the number dead. `down`, `restart` and `scale` stop an instance with SIGTERM, then SIGKILL if it is still running after `RA_STOP_TIMEOUT` seconds (10), reporting it Stopped or Killed; `--force` sends SIGKILL at once |
| `compose` | `compose.yaml`: one service per instance; `command` from CMD; `environment` from the instance's `settings` (their values from `env`) and its own `env`; `depends_on` from AFTER; `ports` for `public`, on 127.0.0.1 for `loopback`; `volumes` from `mounts` and each `-extra` directory the instance refers to; a `healthcheck` from `ready` (each form; see Readiness); `deploy.resources` from `resources` (the table below); `image` from the instance's, else `-image`; the repo, the licence directory (`${QLIC:-~/.kx}` at `/run/secrets/kx`, read-only, as kdbx-docker mounts it) and its shared directories' volumes; a one-shot `ra-volumes` service, run as root, makes every volume kx's (uid 10001) first, since a new named volume at a path the image lacks comes up root-owned, and each instance with a volume `depends_on` it completing |
| `helm` | `values.json` for the generic chart, `core/scripts/render/helm/`: a Deployment and, with a port, a Service per instance; a `wait-for-deps` init container from AFTER; each container's `env` from its `settings`, looked up in `values.json`'s `env`, then its own `env`; readiness from `ready`; each Deployment's image from the instance's, else `-image`; the licence from the Secret `licenseSecret` (default `kx-license`), mounted as the directory `/run/secrets/kx` and required, so a pod without it waits rather than starting q unlicensed; a PersistentVolumeClaim per shared directory (`<release>-<volume>`, `helm.sh/resource-policy: keep`, so `helm uninstall` keeps the data), mounted read-write in writers and read-only in readers, sized by `volumeSize` or `volumes.<name>.size`, or an `existingClaim`; `strategy: Recreate` on every writer's Deployment, so an upgrade never runs two writers; required pod affinity on the node, so a release's pods share one node as node-local volumes need, and the stack's placements merged into one `nodeSelector` every pod gets (two that disagree are refused). Add-on files reach pods as ConfigMaps, one per source, read-only, dotfiles left out, in-repo sources skipped (the app image has the repo); a source over 1 MB is refused |
| `systemd` | Units for one host, `-hostMode local`: `<project>.target`, which wants `<project>-ready.service` (a oneshot that runs after every service and waits for each one's readiness) and starts after it, and a `<project>-<svc>.service` per instance: `Type=simple`, its command line, `EnvironmentFile=` for its environment, `Wants=` and `After=` from AFTER, an `ExecStartPre=` readiness wait for each upstream (with a `TimeoutStartSec=` long enough for all of them), `Restart=on-failure`, `CPUQuota=` and `MemoryMax=` from `resources`, `PartOf=` the target (so stopping or restarting the target does each instance), and output to the journal. The renderer also writes each instance's environment, single-quoted (`$RA_HOME` left literal; a value with a single quote is refused), with `LOG_STDOUT=1` and `LOG_FILE=0`, since the service manager keeps the output, and its sandbox paths. `install.sh` (below) writes the environment files with `$RA_HOME` expanded, a drop-in per service with the account, the working directory and the sandbox paths, copies the units into `/etc/systemd/system` and creates the shared directories. With `--boot` it enables the target, so the stack starts at boot; boot then completes only once the stack is ready, and a stack that cannot get ready holds boot for its units' `TimeoutStartSec=`, so it is off unless asked. It starts nothing unless given `--apply`. A request and a GPU are refused |
| `supervisord` | `<project>.conf` for one host, `-hostMode local`: one `[program:]` per instance and no group (supervisor restarts every program of a group when any one changes, so a scale or a one-instance change would restart the stack), `priority=` from the start order (sources first, the gateway last), `autorestart=unexpected` (as `Restart=on-failure`: a clean exit stays down), and a `command=` that sources the environment files, waits for each upstream's readiness, then `exec`s q. Output goes to a rotated file per instance under `/var/log/<project>` (q logs to the console only, as on systemd). supervisord counts a program `RUNNING` once its shell is up, while it may still be waiting for an upstream, so `supervisorctl status` does not show readiness; with no group, the stack is stopped by naming its programs, which `install.sh` prints in reverse start order. `install.sh` adds `user=` (the service account) to each program and copies the config where the host's `supervisord.conf` includes it (`/etc/supervisord.d/<project>.ini` with EPEL's package on RHEL and Rocky, `/etc/supervisor/conf.d/<project>.conf` on Debian and Ubuntu), creates the log and shared directories, and runs `supervisorctl reread`. It starts nothing unless given `--apply`. `cpu` and `memory` are written as a comment saying they are not enforced; a GPU is refused |

`install.sh` (in `core/scripts/render/systemd/`, shared by both targets) runs from the rendered directory with `--ra-home`, `--qhome`, `--user` and `--root`. The first run needs `--ra-home`; the account defaults to `kx`, and q to the recorded one, else `$QHOME/bin/q`, else the q on PATH; later runs use the recorded values. systemd will not run a variable as a unit's program, so `install.sh` writes that q into each unit's `ExecStart=`; everything else in a unit stays as rendered. It refuses to overwrite a unit, drop-in, config or environment file it did not render (each carries the renderer's first line) and shows a diff when an environment file changes. Every run prints a plan, comparing what is installed with what was rendered: `start` (instances the render adds, in the start order the renderer wrote to `<project>.order`), `stop` (instances it drops, last started first), `restart` (instances whose unit, drop-in, environment or program block changed, or all of them when the project environment changed) and `untouched`. Without `--apply` the files are installed and the plan is only printed; `--dry-run` prints it and changes nothing; `--apply` carries it out with the service manager (systemd: `stop`, `restart` and `start` per instance, then the ready unit; supervisord: `stop` the dropped ones, then `update`, which starts the new programs and restarts those whose program block changed, then `restart` for those whose environment alone changed; then, on systemd, the target). `--root DIR` installs under a temporary tree for tests, the shared directories included, and `SYSTEMCTL` or `SUPERVISORCTL` name a stand-in service manager to test `--apply` against.

**The deployment columns, per target.** A renderer renders a column wherever its target has the concept, and the
table says "n/a" where it doesn't; nothing is dropped silently.

| Column | Bash runner | Compose | Helm | systemd | supervisord |
|---|---|---|---|---|---|
| `writes`, `reads` | n/a: one host's directories (the single-writer rule still applies) | a volume per shared directory, read-only in readers; `ra-volumes` makes them kx's | a PVC per shared directory, read-only in readers; writers `Recreate` | a drop-in per service: `ReadWritePaths=` for writers, `ReadOnlyPaths=` for readers. Enforced only once the unit sets `ProtectSystem=`, which it does not yet (open, ticket 61) | n/a: no sandboxing; `install.sh` still creates the directories |
| `mounts` | n/a: every file is on the host | a bind mount, read-only unless `:rw` | a ConfigMap per source, read-only | n/a: every file is on the host | n/a: every file is on the host |
| `ready` `` (`q) `` / `` (`cmd) `` / `` (`http) `` | `ready.q` / `sh -c` / `curl`, waited for by `stack.sh up` | a `healthcheck`: `ready.q` / `CMD-SHELL` / `curl` | a readiness probe: `exec` `ready.q` / `exec` `sh -c` / `httpGet` | `wait-ready.sh` as an `ExecStartPre=` of each dependent (`q` / `cmd` / `http`) | `wait-ready.sh`, run by the program's shell before q starts |
| `expose` `internal` / `loopback` / `public` | n/a: a process binds what its script binds | no port / `127.0.0.1:port` / every interface | `ClusterIP` / `ClusterIP` / `LoadBalancer` | n/a: a process binds what its script binds | n/a: a process binds what its script binds |
| `start order` (`after`) | `stack.sh up` starts in order, waiting on each | `depends_on`, with `service_healthy` where the upstream has a check | a `wait-for-deps` init container | `Wants=` and `After=` each upstream | `priority=`, from the dependency level |
| `resources` | n/a | `deploy.resources`: limits and reservations (`cpu` → `cpus`, `500m` → `0.5`; `memory` → `memory`, `Gi` → `g`), and `nvidia.com/gpu` as an nvidia device reservation; any other key is refused | the container's `resources`, as written | `CPUQuota=` (`cpu`, `500m` → 50%) and `MemoryMax=` (`memory`); a GPU request is refused | `cpu` and `memory` are written as a comment that they are not enforced; a GPU request is refused |
| `placement` | n/a | n/a: one host | `nodeSelector`: the stack's placements merged onto every pod, since a release shares one node; two that disagree are refused | n/a: one host | n/a: one host |
| `image` | n/a: the host's q | the service's `image`, else `-image` | the container's `image`, else `-image` | n/a: the host's q (`RA_USER` and `QBIN` in the environment) | n/a: the host's q |

Images: `docker build --target runtime -t kdbx-ra:dev -f core/scripts/render/docker/Dockerfile .` for
Compose (the repo is mounted), `--target app -t kdbx-ra:app` for Helm (the repo is in the image). The
kdbx-docker base tags are the Dockerfile's `Q_IMAGE`, `PYKX_IMAGE` and `CUVS_IMAGE` arguments, and nowhere else.
Every pod of a release runs on one node, so `ReadWriteOnce`, node-local storage is enough; layer a values file after
`values.json` to size the volumes or pick the node (`nodeSelector`).

**A local cluster** (k3d, as `tests/resolver/helm-live.sh` makes one; on macOS through colima):
```bash
k3d cluster create ra --k3s-arg "--disable=traefik@server:0" -p "5013:5013@loadbalancer" \
  --k3s-arg "--kubelet-arg=eviction-hard=nodefs.available<200Mi,imagefs.available<200Mi@server:0" \
  --k3s-arg "--kubelet-arg=image-gc-high-threshold=100@server:0" --k3s-arg "--kubelet-arg=image-gc-low-threshold=99@server:0" \
  --kubeconfig-update-default=false --kubeconfig-switch-context=false --wait
k3d kubeconfig write ra --output ./kubeconfig && export KUBECONFIG=$PWD/kubeconfig   # ~/.kube/config untouched
k3d image import kdbx-ra:app -c ra                                                   # nothing is pulled
kubectl create secret generic kx-license --from-file=kc.lic="$HOME/.kx/kc.lic"
```
- **Disk.** The kubelet's default eviction (under 5% free) taints the node with disk-pressure, and every pod
  stays Pending; on colima the Docker disk is the VM's and fills with images. The two kubelet arguments evict
  only below 200Mi and collect images only when the disk is full. `eviction-minimum-reclaim=0%` is rejected
  and hangs `--wait`.
- **Ports.** A `public` instance gets a `LoadBalancer` Service, which k3d's load balancer maps to the host
  with `-p port:port@loadbalancer`; a mapping needs the load balancer, so not with `--no-lb`. A `loopback` or
  `internal` instance (the GW by default) is a `ClusterIP`: reach it with
  `kubectl port-forward svc/gw 5013:5013` (each Service is named after its instance), as `helm-live.sh` does.
- **Images.** Each pod's image must be in the cluster: `k3d image import` every `image` the stack names.

Per-instance images are the Dockerfile's other targets, each a kdbx-docker standard image (pinned rocky9
tags) with the `app` layout on top: the core's two modules, `/data` owned by kx, the repo at `/opt/ra`
(which Compose's mount shadows, so one image serves both targets). The bash runner ignores `image`.

| Target | `FROM` | Setting (default) | Used by |
|---|---|---|---|
| `app-pykx` | `kdbx-pykx:5.0.20260723-pykx4.0-python3.12-rocky9-r1` | `PYKX_IMAGE` (`kdbx-ra:app-pykx`) | doc-ingest's INGEST |
| `app-cuvs` | `kdbx-q-cuvs:5.0.20260723-cuvs1.0.0-cuda13-rocky9-r1`, amd64 only | `GPU_IMAGE` (`kdbx-ra:app-cuvs`) | gpu's designated HDBs |

kdbx-docker's README documents no `kdbx-q-cuvs` tag: that one follows its build script, and is not yet on
`portal.dl.kx.com`. There is no `app-dashboards` target, since `kdbx-q-dashboards` is not on the portal
either: an add-on that runs Dashboards builds one `FROM` it with the same layout and sets `image` to it.
With `-filesInImage 1`, an instance on its own image gets no ConfigMaps either, so that image must hold the
add-on's files too.

### Readiness

An instance is ready when its own `ready` check passes; one with no check is ready once it listens. Each process
reports about itself, and never on a peer reaching it: the QR's readiness is that it listens, because the QPs
reach it through its Service, and gating it on its workers would deadlock on Kubernetes (`core/utils/metrics.q`).
A QP is ready once the QR has acknowledged its registration (`.qr.register` replies `.qp.ack`, which sets
`.qp.registered`), so query-scaling's `QP_N` row has `` (`q;".qp.registered") ``; when dual-mode is scaled, its
vector workers' QPs (`DM_VECTOR_QPS`) also need `vectorCapable` in the capabilities the QR acknowledged.

| Form | Bash runner | Compose | Helm | systemd | supervisord |
|---|---|---|---|---|---|
| `` (`q;expr) `` | `q core/scripts/ready.q -port P -expr expr` | that command, as a `healthcheck` | that command, as an `exec` readiness probe | `wait-ready.sh q expr port` as `ExecStartPre=` of each dependent | `wait-ready.sh q expr port`, in the program's shell |
| `` (`cmd;line) `` | `sh -c line`, with the instance's environment | `CMD-SHELL line` | `sh -c line` | `wait-ready.sh cmd line`, as above | the same, in the program's shell |
| `` (`http;path) `` | `curl` on the instance's port | `curl` on its own port, as a `healthcheck` | an `httpGet` probe | `wait-ready.sh http path port`, as above | the same, in the program's shell |

A check's line is not one of the instance's files, so the resolver reads no `@env` from a script the check runs,
and the container gets no setting for it. Put what the check needs on its line as `$SETTING`, which the resolver
expands: `` (`cmd;"q checks/ready.q -q -port $GW_PORT -creds $CREDS_FILE") ``.

`core/scripts/ready.q` asks the instance on its own port for `expr` and exits 0 only on `1b`. `stack.sh up`
starts every instance, then waits until each passes its check or dies, `RA_READY_TIMEOUT` seconds (120) in all,
and prints `[OK]`, `[NOT READY]` or `[DEAD]` for each; it exits 1 unless all are OK. `scale` waits the same way for
what it started. `status` reports only whether each process is alive, as `monitor.sh` restarts it. On Compose a
dependant of an instance with a check waits for it to be healthy (`service_healthy`). On systemd and supervisord, `core/scripts/render/wait-ready.sh` polls each upstream before the dependent's q starts, for up to `-readyTimeout` seconds (render.q's option, 300); a timeout fails the dependent, and its restart policy retries it.

### Scaling a running stack

Scaling is re-resolve and apply, for any scaled role (`RA_SCALE` for query-scaling's workers, `REST_GW_COUNT`
for its REST adapters, or an add-on's own setting). Running processes learn of new peers by registration, so
nothing that keeps running is restarted unless its own row changed.

| Target | Scale |
|---|---|
| Bash runner | `stack.sh scale RA_SCALE=4 [-e file]`: re-resolves the installed stack (the options `up` was given, recorded in its `stack.args`, plus earlier `scale` values) with the new value, installs it, stops the instances it no longer has (last started first), restarts those whose `stack.tsv` row changed, and starts the new ones in start order. `--dry-run` prints those three lists, and each started instance's command line, and changes nothing |
| Compose | Resolve with the new value, render, `docker compose up -d --remove-orphans`: Compose starts the new services, removes the old ones and recreates any whose definition changed |
| Helm | Resolve with the new value, render, `helm upgrade <release> core/scripts/render/helm -f values.json`: Deployments added and deleted, unchanged pods left running |
| systemd, supervisord | Resolve with the new value and render (anywhere: the host needs no resolver), copy the output to the host, run `install.sh --apply` (`--dry-run` first prints the plan): instances the render adds are started in start order, each waiting for its upstreams' readiness; ones it drops are stopped, last started first, and their files removed; only instances whose definition changed are restarted |

A container's environment holds only the settings its files read (`@env`), and `RA_SCALE` and the settings
computed from it (dual-mode's `DM_VECTOR_HDBS`) are read by the resolver, not by a process, so scaling iw-qs3-dm
from 2 to 3 adds three services on Compose and changes none of the 16 already there; the bash runner, likewise,
restarts only instances whose own row changed. When a worker goes away, the QR puts the request it was executing back
on its queue for another worker. `tests/resolver/scale-live.sh bash|compose|helm` scales iw-qs2 from 2 to 3
and back to 1 under a query load and checks the registrations and an end of day.

### Tests

`tests/resolver/run.sh` compares 7 stacks' `stack.tsv` with the stored references in
`tests/resolver/golden/` (per instance; `ENV` as dicts; `CMD` after dropping `$RA_HOME/`, order-insensitive
between flags). `negative.sh` runs the refusals (and that a refused add-on is named in `refusal.json`, with the stack without it), `stack-file.sh` the stack file (`stack.sh -f`, its precedence and refusals, and `stack.json`'s `addons`), `addons.sh` the fixtures and this page's worked example,
`catalog.sh` the generated files (every `needs.q` and card, CATALOG.md) and the qdoc lint, `render-check.sh` and `render-real.sh` validate the renderers' output with `docker compose config`,
`helm lint` and kubeconform, and `compose-live.sh` and `helm-live.sh` deploy a stack and probe it. `promote-live.sh` runs iw-qs2 on the bash runner with one-minute flushes, stops the writedown RDB mid-day and checks that the promoted follower flushes on from the watermark and that end of day leaves every row in the HDB once. `bash-runner-live.sh` runs the core stack and checks `summary`, a graceful
`down`, an instance whose `.z.exit` hangs (killed after `RA_STOP_TIMEOUT`) and `down --force`.

A component's pure functions have q unit suites, `*-test.q` under `tests/unit/` or `components/<name>/tests/unit/`,
written against `.ut` (`tests/unit/run-unit.q` documents it). `q tests/unit/run-unit.q -q` runs every suite, each in its own
q process under a time budget, and writes `tests/unit/results/junit.xml`. CI runs them in the `unit` job
(`.gitlab-ci.yml`) on a runner tagged `kdbx`, which exists only once the CI/CD variable `KDBX_RUNNER` is `1`
([tests/unit/README.md](tests/unit/README.md)).

The systemd and supervisord targets have five checks of their own, which `render-check.sh` runs:
`tests/resolver/wait-ready.sh` (the wait script's exit codes; needs a q on `$QBIN` or `~/.kx/bin/q`),
`install-systemd.sh` (installs under a temporary root and checks the files, messages and refusals; needs q on PATH),
`install-scale.sh` (the plan and `--apply` for both targets, against a stand-in service manager that logs its calls:
what is started, stopped and restarted, in what order), `systemd-check.sh` (`systemd-analyze verify` on every unit in
a Rocky 9 container) and `supervisord-check.sh` (supervisor's own parser loads the config in a Python container). The
last two need docker. Both targets have been run in a Rocky 9 VM (systemd 252; EPEL's supervisor 4.2.5): install and start, the start order
and readiness gate, a killed instance restarted, a clean stop (each q exits 0 on SIGTERM), and `install.sh --apply`
scaling query-scaling 2 → 3 → 1 with every untouched instance keeping its pid. The units' sandbox is still open
(ticket 61): with `ProtectSystem=strict`, every HDB and the IDB fail at load (`pwd. OS reports: Read-only file system`).
