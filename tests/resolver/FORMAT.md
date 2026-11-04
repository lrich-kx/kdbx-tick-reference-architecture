# Stack resolver — the contract format (working spec)

Shared spec for everyone building the prototype. `RESOLVER.md` will absorb it at the end. If something
here is ambiguous, pick the simplest reading and note it in your report; do not invent new keys.

## 1. Files

| File | Who writes it | What it holds |
|---|---|---|
| `core/roles.q` | (done) | The six core roles |
| `components/<name>/roles.q` | per component | Roles, replacements, groups, extension contributions, setting appends, prepare steps |
| `<any dir>/roles.q` | out-of-repo components (fixtures) | Same format, loaded via `-extra` |
| `core/scripts/resolve.q` | resolver | Defines the `.res.*` API below, loads the roles files, resolves, validates, writes the outputs |

A `roles.q` file is **plain q that only calls `.res.*` registration functions with dict arguments**.
It has no side effects beyond registration, and it must not read the env itself (use `$VAR` tokens or
the `.res.env*` helpers inside lambdas, which run at resolve time). The roles files' own directory is
`.res.dir` while they load. `component.env` and `hooks.sh` are not modified; `component.q` gets one fix
(§1b).

```
q core/scripts/resolve.q -out <dir> [-components c,...|all] [-scale n] [-env file] [-extra dir,...]
                                    [-hostMode local|service|env]
```

The resolver needs no shell setup. In order, it:
1. expands `-components` through each `component.q`'s `.comp.requires` (dependency order, each once),
   refusing a `.comp.core` whose major differs from `core/VERSION`'s, and collects `.comp.modules`;
2. composes the settings (§1a);
3. loads `core/roles.q`, each `components/<c>/roles.q`, then `<dir>/roles.q` for each `-extra` dir. A
   component with no `roles.q` is an error.

`-scale` sets `RA_SCALE` (default 1). The flags are not `-c`/`-m`/`-e`/`-x` because q reserves those;
`stack.sh` takes the short forms and passes these.

## 1a. Settings: the env files, read by the resolver

The files, in order: `-env` (the user's), `samples/env/core.env`, each `components/<c>/component.env`
in dependency order, each `<dir>/component.env`. A missing component.env declares nothing.

- A line is blank, a `#` comment, or `export NAME=VALUE`. VALUE is `"double-quoted"`, `'single-quoted'`
  (literal) or a bare word, optionally followed by a `# comment`. Anything else is refused with
  `file:line`.
- **`"${NAME:-default}"` on its own name fills a gap:** an earlier file, or the caller's environment,
  wins, as in bash. `${NAME-default}` is read the same way: q's `getenv` cannot tell unset from empty.
  Any other value assigns.
- Values expand as each line is read (`$VAR`, `${VAR}`, `${VAR:-d}`), **except `$RA_HOME`, which stays
  symbolic** all the way to `stack.json`; the runner and renderers place it. `$(pwd)` means `$RA_HOME`
  (the launcher runs from there). `$COMPONENT_DIR` is the file's own directory.
- Any other `$(...)` is shell, which the resolver does not run. In a default it is deferred: the
  component's `roles.q` must supply it with `.res.default` (gpu's `CAGRA_INDEX_HOME`), or the resolve
  fails naming the line. Outside a default it is refused.
- Every name a file declares is a **runtime setting**: written, with its value, to `stack.env` and
  `stack.json`'s `env`, so a target that inherits no shell (a container) still gets what q reads with
  `getenv`.

`roles.q` files complete the settings with two functions:
- `.res.default[name;{[] ...}]` fills `name` if it is still empty (and declares it);
- `.res.derive[name;{[] ...}]` always computes it. `core/roles.q` derives `TLS_FLAG` from `TLS_MODE`
  and `PERSIST_FLAG` from `REALTIME_PERSIST`, as `ra_env_compose` does.

## 1b. `component.q` is loaded as q

The resolver loads each manifest with `\l` and reads `.comp.requires`, `.comp.core` and `.comp.modules`.
On Nick's branch eight of the nine manifests did not load: `` `dual-mode `` is `` `dual `` minus `mode`.
His readers (`ra_manifest_field`'s sed, `tests/test_components.py`'s regexes) never noticed, because
they read the files as text. The fix quotes hyphenated names (`` `$"dual-mode" ``,
`` `$("query-api";"batch-ingest") ``), and both readers now also drop `$`, quotes and parentheses. His
launcher's golden output is byte-identical after the change.

## 2. Registration API (what roles files call)

```q
.res.role d       / declare a role (or replace one: d`replace = 1b)
.res.group d      / declare a scaled group of roles
.res.ext d        / attach an extension contribution to every instance matching a selector
.res.append d     / append to a list-valued setting (e.g. SCHEMA_DIR)
.res.prepare d    / a filesystem step the runner performs before starting anything
```

### 2.1 Role dict (`.res.role`, and each element of a group's `roles`)

| Key | Type | Default | Meaning |
|---|---|---|---|
| `name` | symbol | required | Instance name = `-procName`. In a group, a string **prefix** such as `"RDB_"`; instances are `RDB_0`, `RDB_1`, … |
| `role` | symbol | `name` | The role identity used by selectors. Group roles use e.g. `` `RDB_N `` |
| `kind` | symbol | `` `q `` | `` `q `` (a q script), `` `command `` (any executable), `` `external `` (not launched; only an address) |
| `script` | string | — | `q`: path relative to `RA_HOME`; emitted as `$RA_HOME/<script>` |
| `command` | list of strings | — | `command`: argv tokens (same `$VAR` and `when` rules as `args`) |
| `port` | symbol, or lambda `{[i]}` | — | An env var name (`` `TICK_PORT ``), or for group roles a lambda of the instance dict returning a long. Use `.res.envj` inside lambdas. `external` roles: the address's port |
| `portToken` | string | port as string | What follows `-p` when it is not just the number, e.g. `"rp,$REST_PORT"` |
| `host` | symbol | — | An env var holding this instance's host (multi-host). Absent means local |
| `args` | list | `()` | Arg items (see 2.4) |
| `needs` | list of need dicts | `()` | Dependency arguments (see 2.3) |
| `tiers` | symbols | `()` | GW query tiers this instance serves (`` `rdb ``, `` `idb ``, `` `hdb ``) |
| `provides` | symbols | `()` | Capabilities (`` `tickerplant ``, `` `hdb-store ``, `` `router ``, `` `gateway ``, …) |
| `writes` | symbols | `()` | Env vars naming directories this instance **writes**. Single-writer check |
| `produces` | symbols | `()` | Derived tables this instance publishes. Single-producer check |
| `env` | dict sym!string | `()!()` | Per-process env, values with `$VAR` |
| `after` | list of selector dicts | `()` | Explicit start ordering, in addition to the waits implied by needs |
| `lifecycle` | symbol | `` `service `` | `` `service ``, `` `job ``, `` `cron `` (the runner starts only `service`) |
| `expose` | symbol | `` `internal `` | `` `public `` = published to the host or ingress. `` `loopback `` = published on the host's 127.0.0.1 only (Compose); `internal` elsewhere |
| `files`, `ready`, `placement`, `resources`, `image`, `capabilities` | any | — | Passed through to `stack.json` for renderers. `files` entries are `SRC[=DEST][:rw]`: SRC made available at DEST (default: the same path), read-only unless `:rw`. `ready` is ``(`q;expr)`` (a predicate string evaluated on the instance's port), ``(`http;path)``, or ``(`cmd;line)`` (a command run in the instance's container) |
| `user` | string | `""` | The uid:gid the instance runs as, with `$VAR` (Compose `user:`) |
| `extraPorts` | strings | `()` | Further ports the instance listens on, published as its `expose` says |
| `replace` | boolean | `0b` | `1b`: this dict replaces the earlier role with the same `name`. Without it, a duplicate name is an error |

### 2.2 Selector dict (used by `needs`, `.res.ext`, `after`)

Any subset of: `name`, `role`, `kind`, `tier`, `provides`, `capability` (each a symbol or symbol list;
a list means any of). `capability` matches the role's `capabilities` list. An instance matches when it matches **every** key given. `.res.where[stack;sel]` returns the
matching instance names in **stack order** (section 4).

### 2.3 Need dict

| Key | Default | Meaning |
|---|---|---|
| `arg` | required | The flag, e.g. `"-hdbPort"` |
| `tier` / `provides` | one required | What it needs |
| `many` | `0b` | `1b`: emit every match's port, in stack order. `0b`: exactly one match, else an error (when required) |
| `required` | `1b` | `0b`: when nothing matches, emit nothing (neither flag nor value) |
| `group` | `` `any `` | `` `same ``: only matches with the same `group` attribute as this instance |
| `hostArg` | `arg` with a trailing `Port` replaced by `Host` (`-hdbPort` → `-hdbHost`) | Emitted only when the matches have hosts (see section 3a), with their hosts parallel to the ports. `""` means the role takes no host argument |
| `wait` | `1b` | `1b`: this instance starts after its matches, and the runner waits for their ports |
| `env` | — | A symbol: instead of an argument, put `host:port` (`localhost:port` in local mode; space-joined when `many`) into this env var of the instance. For non-q roles that are configured by env or file (Envoy reads the GW address from its config). `arg` is then omitted |

**Normalisation:** a `needs` value may arrive as a q table (a list of same-keyed dicts collapses
into one), a list of dicts, or a single dict. A missing key means its default.

### 2.4 Arg items

An arg item is either:
- a **string token**: `"$VAR"` and `"${VAR}"` expand from the composed env, once per token. If the
  whole token is a single `$VAR`, its value is **word-split on spaces** (bash-unquoted semantics, e.g.
  `$PERSIST_FLAG` = `"-noPersist 1"` becomes two tokens, and empty becomes no token). A token that
  merely contains `$VAR` is expanded without splitting.
- `.res.when[cond; tokens]`: a tagged item. `cond` is an env var symbol (true when non-empty) or a
  lambda `{[i;s] …}` returning a boolean. `tokens` is a list of string tokens.

### 2.5 Instance dict (what lambdas get as `i`)

`` `name`role`index`group`host`kind `` plus the role dict's keys. `index` is `0N` outside groups.
`group` is `` ` `` outside groups, else e.g. `` `worker_1 ``.

### 2.6 Stack (what predicates get as `s`)

A table, one row per instance **before extension binding**:
`` name role index group kind tiers provides ``. Helpers:
- `.res.where[s;sel]` → names;
- `.res.has[s;sel]` → boolean;
- `.res.env`[`VAR] → string;
- `.res.envj`[`VAR] → long.

### 2.7 Group dict (`.res.group`)

| Key | Meaning |
|---|---|
| `name` | Group name symbol (`` `worker ``); instance group attr = `` `worker_<i> `` |
| `count` | Env var symbol (`` `RA_SCALE ``) or lambda `{[s]}` → long |
| `roles` | List of role dicts (name = prefix string). Expansion order: for each `i`, each role in list order (RDB_0 HDB_0 QP_0 RDB_1 …) |

### 2.8 Extension contribution (`.res.ext`)

| Key | Default | Meaning |
|---|---|---|
| `select` | required | Selector dict, matched against the stack |
| `when` | always | Lambda `{[i;s]}` filtering matched instances |
| `files` | `()` | Ext file paths (repo-relative, or absolute for out-of-repo). Appended, in registration order, to that instance's `RA_EXT_<NAME>` |
| `stage` | `` `process `` | When the files load. `` `process ``: `RA_EXT_<NAME>`, at the role script's `.ra.extend[]`, after its definitions. `` `early ``: `RA_EXT_EARLY_<NAME>`, on the matched q instances only, before the role script defines anything (for files its definitions need, such as a module its analytics use). `` `all ``: `RA_EXT_ALL`, which **every q instance** carries (select is ignored) |
| `args`, `needs`, `env` | empty | The extension's own argument contract, as in roles: added to each matched instance |
| `set` | `()!()` | Overrides for pass-through keys only (`expose`, `placement`, `resources`, `image`, `files`, `ready`, `schedule`, `user`, `extraPorts`) on the matched instances. For example, the auth add-on sets the GW's mounts, uid and healthcheck, and the GPU runtime sets `resources`/`placement`/`image`. Setting `args`, `needs`, `script` or `port` is an error |

### 2.9 `.res.append` and `.res.prepare`

- `.res.append` takes `` `var`value`sep `` (e.g. `` `SCHEMA_DIR; "$RA_HOME/components/dual-mode/schemas"; ":" ``).
  It changes the composed env value seen by every later expansion **and** is exported to every
  launched process. It is listed in `stack.env`.
- `.res.prepare` takes `` `op`when`args ``: `op` in `` `mkdir`link`rm ``, `args` tokens with `$VAR`.
  `when` is `{[s]}` (stack-level). Emitted to `stack.json` and to `stack.prepare`, one shell-safe
  line per step, which the runner executes.

## 3. Universal suffix (q kind)

`q $RA_HOME/<script> -p <portToken> <args…> <needs…> <ext args/needs…> -s $S_FLAG $TLS_FLAG -procName <name>`
This mirrors `launch_q` in `core/scripts/lib/launch.sh`. `S_FLAG` is a setting (default `0`);
`TLS_FLAG` and `PERSIST_FLAG` are derived in `core/roles.q` (§1a).

## 3a. Host mode (`-hostMode`)

- `local` (default; bash runner, systemd, supervisord on one host): no instance has a host, so no
  host arguments are emitted. This is exact parity with Nick's launcher.
- `service` (Compose, Kubernetes): every instance's host is its **service name**: `name` lower-cased
  with `_` → `-` (`CHAINED_RDB` → `chained-rdb`). Every need also emits its `hostArg` with the matched
  hosts, parallel to the ports. The renderers name services the same way.
- `env`: an instance's host comes from its role's `host` env var (multi-host bare metal), else local.

The service-name rule is exposed as `.res.svc[name]` so the renderers use the identical function.

## 4. Stack order

Declaration order: `core/roles.q`, then each component in dependency order, then each `-extra` dir. A group expands in place. A replacement keeps the replaced role's position.

## 5. Outputs (written to `-out <dir>`)

Columns are separated by **TAB**. Lists inside a column are separated by **`\x1f`** (the ASCII unit
separator), so values may contain spaces.

- `stack.tsv`: one row per instance, in **start order** (a topological order over the `after` and
  `wait` edges, with stack order breaking ties):
  `NAME  PORT  AFTER  LIFECYCLE  KIND  ENV  CMD`
  - `AFTER`: `\x1f`-joined instance names whose ports to wait on.
  - `ENV`: `\x1f`-joined `K=V`. It includes `RA_EXT_<NAME>` (space-joined file list) and `RA_EXT_ALL`
    when non-empty, plus per-process env.
  - `CMD`: `\x1f`-joined argv, starting with `q` for q kind. For `external` it is empty.
- `stack.env`: `K=V` lines for appended settings (the runner exports them).
- `stack.prepare`: one line per prepare step: `op\x1farg\x1farg…`.
- `stack.json`: `.j.j` of the full resolved instance list (every key, including the pass-throughs) and
  the prepare steps.

**Golden format** (`tests/resolver/golden/<stack>.tsv`, made by `golden.sh` from Nick's launcher):
`NAME  ENV  CMD`, with the same encodings. `ENV` holds `RA_EXT_<NAME>` and `RA_EXT_ALL` (when non-empty)
plus the per-process `core_env` words. `CMD` starts with `q`.

**Comparison** (`compare.q`) is per instance name:
- the instance sets must be equal;
- `ENV` equal as dicts;
- `CMD` equal after normalisation: drop a leading `$RA_HOME/`, take the script token, then parse the
  rest into flag → token-list (order-insensitive between flags, order-preserving within one).

## 6. Validation (the resolver refuses, with a message naming the instance and rule)

- a required need with no match;
- `many=0b` matching more than one;
- duplicate ports among non-external instances (`rp,` reuse ports are exempt);
- two instances writing the same directory value;
- two instances producing the same table;
- an `after`/`wait` cycle;
- a selector key outside 2.2;
- an unknown role key;
- a replacement with no original.

## 6a. Renderers (`core/scripts/render.q`)

`q core/scripts/render.q -in <dir with stack.json> -target compose|systemd|supervisord|helm -out <dir>`

Renderers read **only** `stack.json`, plus a few target settings passed as flags (image, `RA_HOME`
inside the container, the systemd unit prefix). They contain **no composition logic**: one service,
unit or program per `service` instance, built from its row. `job` and `cron` instances become
one-shot units or k8s `Job`/`CronJob`. `external` instances are not rendered; their address is
already in the consumers' arguments.

| Target | Resolved with | Output | Validated by |
|---|---|---|---|
| `compose` | `-hostMode service` | `compose.yaml`: services named `.res.svc`; `command` = CMD with `$RA_HOME` rewritten to the in-container path; `environment` = ENV + `stack.env`; `depends_on` from AFTER (`service_healthy` when the dependency has a healthcheck); `ports` (the port and `extraPorts`) for `expose: public`, on 127.0.0.1 for `loopback`; `volumes` from `files`, plus each `-extra` directory the instance refers to, at its own path; `healthcheck` from `` ready (`cmd) ``; `user`. A q instance also gets the repo, licence and data volume, `working_dir` and the `prepare` dependency; a `command` instance runs its own image as it is | `docker compose -f … config`; live `up` best effort |
| `helm` | `-hostMode service` | A generic chart (`core/scripts/render/helm/`) whose templates loop over `.Values.instances`. An instance's `files` (and the `-extra` directories it refers to) are baked into an image of its own, since a cluster cannot mount the build host: the renderer writes `images/<svc>/Dockerfile` and `images/build.sh`, and the row names that image. `ready (`cmd)` is an exec readiness probe, `user` is `runAsUser`/`runAsGroup`, `extraPorts` are more container and Service ports, and `loopback` is `ClusterIP`. A `command` instance gets `args` (keeping its image's entrypoint) and none of the q mounts. The values file is `values.json`: `stack.json` plus the image, `-raHome` and the prepare command (JSON is valid YAML). The chart has no composition logic | `helm lint`, `helm template … | kubectl apply --dry-run=client -f -` |
| `systemd` | `local` | One `<prefix>-<name>.service` per instance (`ExecStart` = CMD with an absolute q path, `Environment=`, `After=`/`Wants=` from AFTER, `PartOf=` the target) plus `<prefix>.target` that `Wants=` them all | `systemd-analyze verify` in a Rocky 9 container |
| `supervisord` | `local` | `[group]` plus one `[program:<name>]` per instance, with `priority` from the start order | supervisor's own config loader (`ServerOptions().realize`) in a container |

The bash runner (`stack.sh`) is the fifth consumer of `stack.tsv`, the same data.

## 7. Running the resolver

```
q core/scripts/resolve.q -out <dir> [-q]       / env already composed and exported by the caller
```

It exits 0 on success, and 1 with `resolve: <message>` on stderr when validation fails.

## 8. Additions made while building (implemented in `resolve.q`)

- **`env` may be a lambda** `{[i;s]}` returning a sym!string dict, in a role or an extension. It is
  merged after the static env and is not `$VAR`-expanded. gpu uses it for `LD_LIBRARY_PATH`, which
  needs a filesystem probe.
- **Per-instance prepare steps.** A `.res.prepare` dict may carry `select` plus `when {[i;s]}`, in
  which case the step runs once per matching instance. Its `args` may then be a lambda `{[i;s]}`
  returning tokens; lambda-returned tokens are not `$VAR`-expanded. dual-mode's reader index links
  use this.
- **Prepare ops:** `mkdir` (`mkdir -p`), `link` (`ln -sfn target linkpath`), `rm` (`rm -rf`, refusing
  empty or `/`) and `unlink` (removes the path only if it is a symlink).
- **`.res.dir`** is the absolute directory of the `roles.q` being loaded, so out-of-repo components
  can build absolute paths.
- **`$VAR` expansion** applies in pass-through strings (`image`, `files`, `placement`, `resources`,
  `ready`, `capabilities`) when writing `stack.json`.
- **`schedule`** (a cron string) is a role key, passed through for `cron` lifecycle rows.
- **`stack.json` shape:** `{"instances":[…start order…], "env":{…runtime settings…}, "prepare":[…], "hostMode":"…",
  "components":[…dependency order…], "modules":[…]}`.
  - Each row has `name`, `svc`, `kind`, `lifecycle`, `port` (number or null), `after` (always an
    array), `env` (always an object; it includes `RA_EXT_*`), `cmd` (an argv array; `[]` for
    external), `expose`, the pass-throughs, and `host`/`group`/`index` where they apply.
  - Only `$RA_HOME` may remain literal; the runner and renderers rewrite it.
- **`command`-kind rows** have CMD = the command tokens, then args, needs, and extension args and
  needs, with no `-p` and no `-s`/`-procName` suffix.
- **`stack.env`**: every runtime setting (§1a) plus the appended ones, `NAME=value`, `$RA_HOME` still
  literal.
- **`stack.modules`**: the KDB-X modules the components declare, one per line. The runner checks them on
  the host that runs the stack (`ra_module_present`), not at resolve time: a stack resolved on a laptop
  for a container must not be checked against the laptop.
- **`$RA_HOME`** is the only placeholder in any output. Renderers rewrite it to the target path
  (`-raHome`, default `/opt/ra`); the bash runner to the checkout.
- **Compose `prepare` service:** the compose renderer emits a one-shot service that runs `mkdir -p` for
  the values of every row's `writes` vars and `PROCESS_LOG_DIR`, then the prepare steps. Every
  service depends on it with `service_completed_successfully`.
