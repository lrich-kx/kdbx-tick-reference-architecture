# A stack resolver for core + components

> **Out of date.** Contracts are now plain q tables in each `component.q` (`.comp.roles`, `.comp.needs`,
> `.comp.extend`, `.comp.catalog`): no `roles.q`, `.res.role`/`.res.group`/`.res.ext`, selectors, stages,
> `kind`/`tier`/`capability`, `set` or groups. [ADDONS.md](ADDONS.md) is the model and
> [tests/resolver/FORMAT.md](tests/resolver/FORMAT.md) the resolver's working spec; this page is merged into
> them later.

Status: a working prototype on branch `proto/stack-resolver`, built on top of
`architecture-decomposition-by-component` (commit `2fdb6bf`).
- It is **additive but for one fix**: Nick's `component.q` manifests didn't load as q, so ten lines
  quote their hyphenated names and his two text readers accept the quoting (finding 7). His launcher's
  output is byte-identical, `tests/test_components.py` still passes, and `startup.sh` works as before.
- **The resolver needs no shell.** It reads the manifests and the env files itself, so
  `q core/scripts/resolve.q -components intraday-writedown -out <dir>` is the whole call.
- It reproduces the current launcher **exactly** for 7 real stacks.
- It drives every deployment target from one resolved stack, and has been **deployed live** with the
  bash runner, with Docker Compose (8 and 16 containers) and with Helm on Kubernetes (8 and 16 pods).

Terms are defined in the [glossary](#10-glossary) at the end. How to use the model (compose a stack,
write a contract, add an add-on or a target) is [STACKS.md](STACKS.md), and what exists now is
[CATALOG.md](CATALOG.md), generated from the contracts.

The q layer of the core + components design (`-ext` / `RA_EXT_<PROC>`, `.hooks.pc`, the GW tier
registry, swappable dispatch, `.u.regShed`) is not touched and doesn't need to be. This proposal is
only about **how a stack's command lines are put together**.

## 1. The problem

Today a stack is assembled by bash at launch time.

- **The core command lines are hard-coded** in `core_args` (`core/scripts/lib/launch.sh`).
- **Components change them by mutating shared launch variables:** `RDB_ROLE=writedown`,
  `GW_RDB_PORT=$CHAINED_RDB_PORT`, `RDB_HDB_PORTS`, `GW_NO_REST`, `SCHEMA_DIR`. They also append
  arguments by process name (`comp_<n>_core_args`). The last writer wins, and nothing detects two
  components touching the same variable.
- **Components branch on each other.** dual-mode, gpu and doc-ingest each contain
  `case " $RA_COMPONENTS " in *" query-scaling "*`. intraday-writedown's `core_args` injects
  `-idbPort` into query-scaling's `QP_[0-9]*` processes, and doc-ingest calls
  `comp_query_scaling_i_hdb_ports`.
- **The manifest is mostly documentation.** The launcher reads only `core`, `modules` and `requires`
  from `component.q`, with `sed`. `processes`, `overrides`, `extends` and `tiers` are checked only
  for presence (`tests/test_components.py`), and `processes` is written a second time in each
  `comp_*_processes` hook.
- **Every target that isn't bash re-derives the composition.**
  - Compose avoids this by running the bash inside each container (`run-proc.sh`).
  - Helm keeps a hand-maintained copy in `_helpers.tpl` (426 lines).
  - systemd and supervisord would each need another copy.
- **You can't see a stack without running it.** No artifact says what
  `-c intraday-writedown,query-scaling -m 2` resolves to.

## 2. The model

**A role is a q script with a fixed argument contract.** Its dependency arguments name *what* they
need, never *which instance*:

```q
// core/roles.q — the leader RDB
.res.role `name`script`port`args`needs`tiers`writes!(
  `RDB; "core/src/rdb.q"; `RDB_PORT;
  ("-T";"$QUERY_TIMEOUT";"-tplogDir";"$TPLOG_DIR";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR";
   "-role";"leader";.res.when[`NO_PERSIST;("-noPersist";"1")]);
  (`arg`provides!("-tpPort";`tickerplant);
   `arg`provides`many`wait!("-hdbPort";`$"hdb-store";1b;0b));   // every HDB on the shared root
  enlist `rdb; enlist `HDB_DIR);
```

**A component is a set of contract changes. It never edits another role's command line, and never
names another component:**

| Concept | Example |
|---|---|
| **New role** | intraday-writedown adds `IDB` (serves tier `idb`) and `CHAINED_RDB` (serves tier `rdb`) |
| **Replacement**: an evolved role replaces the original | intraday-writedown's `RDB` is the writedown variant. It needs tier `idb`, writes `IDB_DIR`, and no longer serves tier `rdb`, so the GW's `-rdbPort` resolves to the chained RDB **with no rewiring** |
| **Group**: a scaled set of roles | query-scaling's `worker` group `{RDB_i, HDB_i, QP_i}` ×`RA_SCALE`. Ports are lambdas of the instance (`PARALLEL_PORT_RANGE_START + 3*i`) |
| **Extension contribution**: q files, plus *the extension's own* argument contract, bound to a selector | `gw-ext.q` from intraday-writedown carries the need `-idbPort` (tier `idb`), because `-idbPort` is read by that extension, not by `gw.q` |
| **Predicate** `{[i;s]}`: sees the instance and the resolved stack | dual-mode: the vector writer is the first worker HDB if any exist, otherwise the core HDB. One rule covers dual-mode with and without query triplets |
| **Setting append** | dual-mode appends its schemas to `SCHEMA_DIR` |
| **Prepare step** | dual-mode's reader index links, one per vector reader |

**Why no merging is needed:**
- **Every cross-component interaction is a need resolved by what's provided.**
  - The QP's `-idbPort` is the QP's own *optional* need on tier `idb`: present when anything serves
    `idb`, absent otherwise.
  - The leader RDB's widened `-hdbPort` is "every `hdb-store`".
  - The GW's `-noRest 1` is the core GW's own rule: "if something provides `rest-adapter`, I don't
    serve REST".
- **No component knows any other exists.**

Role kinds are `q`, `command` (any executable, e.g. Envoy) and `external` (only an address, e.g. a
corporate Keycloak). Lifecycles are `service`, `job` and `cron`. A role script can be instantiated
more than once with different settings: `RTE` and `RTE_GPU` are two instances of `rte.q`.

The precise format is in [`tests/resolver/FORMAT.md`](tests/resolver/FORMAT.md).

## 3. Desk-check: does the model extend to the obvious next topologies?

| Topology | Result |
|---|---|
| **kx-auth Envoy add-on**, out of repo | **Works (stack 7).** It's an extension on whatever provides `gateway` (the auth `.q`, settings, files to mount, the GW set to internal), plus Envoy and Keycloak as `command` roles; Envoy's need on `gateway` is delivered by env (`KX_GATEWAY_ADDR=gw:5013` in service mode). Rendered for Compose, that is the demo's whole Compose project. `gw.q` loads analytics *before* `.ra.extend[]`, so `protect`-wrapped analytics need `kx.auth` first: the add-on loads the modules in an `early`-stage file (`RA_EXT_EARLY_GW`), which core loads before the GW defines anything (`tests/resolver/early-live.sh`). |
| **dual-mode without query triplets** | **Works (stack 8, parity).** The same predicate as with triplets |
| **dual-mode + gpu on query triplets** | **Works (stacks 5-6, parity):** vector subset, writer, GPU-designated subset, per-process OMP / `LD_LIBRARY_PATH` env, reader links |
| **A GPU RTE in any topology** | **Works (stack 9):** one more instance of `rte.q` requesting a `gpu-runtime` capability. Adding it to core or to iw-qs2 **adds exactly one row and changes no other instance's line**. A second RTE producing an existing table is refused. **Structural gap:** today `components/gpu` bundles the GPU runtime (env, resources) with dual-mode's CAGRA index (`requires dual-mode`); the runtime should be a capability of its own, as the fixture shows. |
| **Elastic HDB scale-out** | Static N: groups plus `many` needs (GW tier list; RDB and INGEST `hdb-store`). Run-time N: re-resolve and restart consumers. Later, contracts can name the run-time add calls that already exist (`.rdb.addHdb`, `.kxgw.addTier`). |
| **Sharding** | `group same` needs wire each writer to its own IDB and HDB, and a shard attribute travels with ports. **App gap:** GW and catalog have no shard routing. |
| **Multi-host bare metal** | `-hostMode env`. Every `-<x>Port` already has a `-<x>Host` twin in the role scripts, and the resolver derives it. |
| **Several GWs** | A group plus `gateway many` for the proxy. **App gap:** `qp.q -gwPort` is single-valued. |
| **Jobs and cron** (batch loads) | `lifecycle`. Renderers emit Jobs/CronJobs and one-shot units; the runner skips them. |
| **intraday-writedown + query-scaling replicas** | Reproduced as today, including the known double count after the first flush. Needs a combination rule ("with an `idb` tier present, replicas become chained"); the resolver can refuse until one exists. |

## 4. Implementation

| File | Lines | What |
|---|---|---|
| `core/roles.q`, `components/*/roles.q` | 170 in total | Contracts for core and the 7 components. They replace 332 lines of `hooks.sh` composition. |
| `core/scripts/resolve.q` | 559 | The resolver (pure; writes files, starts nothing). About 90 of those lines read the manifests and env files, which bash did before |
| `core/scripts/stack.sh` | 122 | The bash runner: `up`, `down`, `status`, `print` |
| `core/scripts/render.q` + `core/scripts/render/helm/` | 127 + 216 | Renderers: compose, systemd, supervisord, helm. No role names, no wiring |
| `core/scripts/render/docker/Dockerfile` | — | Two targets. `runtime` (Compose, which mounts the repo): the official `kdbx-q` image, plus `kx.log` and `printf` vendored as on `main`'s tick-x Dockerfile, plus `/data` owned by `kx`. `app` (Helm): `runtime` plus `core/`, `components/`, `config/` and `samples/` at `/opt/ra` |
| `core/scripts/catalog.q` | — | Writes `CATALOG.md` from the declarations as written: components, roles, the vocabulary of names, extensions, settings (`resolve.q -catalog`) |
| `STACKS.md`, `CATALOG.md` | — | The agent-facing manual for the model, and the generated catalogue it points at |
| `tests/resolver/*` | — | Golden capture, parity, negative tests, add-ons, render validation (section 5) |

(Lines exclude comments and blanks.)

**Resolver steps:**
1. Expand `-components` through each `component.q`'s `requires`, checking the core contract, and
   compose the settings from the env files (`-env`, `core.env`, each `component.env`, each extra's),
   with bash's `${X:-default}` layering. `$RA_HOME` stays symbolic. The format is in
   `tests/resolver/FORMAT.md` §1a.
2. Load `core/roles.q`, each `components/<c>/roles.q` in dependency order, then each `-extra` dir.
3. Apply replacements in place and setting appends.
4. Expand groups.
5. Bind extension contributions by selector and predicate.
6. Resolve needs from the settings, by host mode:
   - `local`: none;
   - `service`: `-<x>Host` with service names;
   - `env`: per-role host variables.
7. Validate:
   - unmet or ambiguous needs;
   - duplicate ports;
   - single writer per directory;
   - single producer per derived table;
   - cycles;
   - unknown keys or selectors;
   - orphan replacements.
8. Order topologically by `after` and `wait` edges, breaking ties by stack order.

**Outputs:**
- `stack.tsv`: TAB columns with `\x1f` lists; this is the bash contract.
- `stack.json`: everything, for the renderers.
- `stack.env`: every runtime setting the env files declare, plus the appended ones.
- `stack.prepare`: the filesystem steps.
- `stack.modules`: the KDB-X modules the components declare.

**The runner** calls the resolver and keeps only `launch.sh`'s run-time helpers: `ra_init`,
`ra_ensure_dirs`, `ra_wait_port`, `ra_kill`, `ra_proc_alive` and `ra_module_present`. It exports
`stack.env`, checks `stack.modules` on the host it runs on, and drops the hook calls. Composition
(`ra_resolve_components`, `ra_env_compose`) is no longer bash's job. `down` and `status` read the same
`stack.tsv`, so they know exactly what was started.

**Renderers** read only `stack.json`:

| Target | Resolved with | Produces |
|---|---|---|
| Compose | `service` mode | One service per instance; `$RA_HOME` rewritten to the container path; ports only for `expose: public` |
| Helm | `service` mode | A **generic chart**; its values file is `stack.json` plus the image, the in-container `raHome` and the prepare command (`values.json`; JSON is YAML) |
| systemd | `local` mode | One unit per instance plus a target |
| supervisord | `local` mode | One program per instance, with priority from the start order |

How `run-proc.sh` would become trivial: "find my row in `stack.tsv` and `exec` it".

**What a container target needed beyond the command lines.** All three are generic and come from the
resolved stack:
1. **Settings travel in the stack.** On bare metal every variable that `core.env` and `component.env`
   export reaches every process, and q reads several of them itself (`PROCESS_LOG_DIR`, `LOG_LEVEL`,
   `CATALOG_FILE`, …). A container inherits nothing. The resolver reads the env files, so it knows
   exactly which names they declare, and writes their values into `stack.env` and the `env` of
   `stack.json`.
2. **Paths are relocatable.** `$RA_HOME` is never expanded by the resolver. Renderers rewrite it to the
   in-container path (`/opt/ra`) and the bash runner to the checkout, so no host path reaches a
   container.
3. **Data directories are created before anything starts.** The renderer emits a one-shot `prepare`
   service, and every other service waits for it to complete. It runs `mkdir -p` for the directories
   rows declare in `writes`, plus the log directory, plus the stack's prepare steps. Ownership is
   solved in the image: Docker seeds a new named volume from the image's contents at the mount
   point, ownership included, and the image creates `/data` owned by `kx`. The volume therefore
   comes up writable with no `chown` at run time.

## 5. Evidence

| Check | Result |
|---|---|
| **Parity with today's launcher** (`tests/resolver/run.sh`). `golden.sh` dry-runs the real `launch.sh` and hooks with `launch_q` recording argv; nothing starts. Each instance is compared on argv (flag-normalised) and on `RA_EXT_<NAME>`, `RA_EXT_ALL` and per-process env. | **7/7 identical**: core (6 instances), iw (8), qs2 (14), iw-qs2 (16), iw-qs3-dm (19), iw-qs3-dm-gpu (19), dm (6) |
| **Refusals** (`negative.sh`) | **10/10** refused with a message naming the rule and instance |
| **Add-ons** (`addons.sh`) | Stack 7 (auth: its `early` file reaches `RA_EXT_EARLY_GW` on the GW only; it adds ENVOY and KEYCLOAK and changes only the GW and REST_GW_0, every other instance byte-identical) and stack 9 (GPU RTE, exactly one added row on core and on iw-qs2, duplicate producer refused) **all pass** |
| **Add-on rendered for Compose** (`render-addon.sh`): stack 7 rendered, read back with `docker compose config` | **PASS**: the add-on's `files` are mounts, its directory is mounted at its own path where referenced, `ready` is a healthcheck that Envoy waits on, `user`/`extraPorts`/`loopback` are rendered, `command` roles carry none of the q containers' mounts, and q instances are unchanged (byte-identical renders of the existing fixtures) |
| **Early stage, live** (`early-live.sh`): a GW started with `RA_EXT_EARLY_GW` and an analytic that reads a name only the early file defines | **PASS**: load order is early, analytics, process. With `main.q`'s early load removed, the analytic fails to load and the GW exits |
| **Every deployment target** (`render-real.sh`): real resolver output for iw, iw-qs2, iw-qs3-dm-gpu, the auth add-on and the GPU RTE, in both host modes, rendered to all four targets and validated with each target's own tooling: `docker compose config`; `helm lint` + `helm template` + kubeconform `-strict` (K8s 1.30); `systemd-analyze verify` in Rocky 9; supervisor's config loader | **40/40 PASS** |
| **Live, bash runner**: `stack.sh up -c intraday-writedown` on local q | All 8 processes up. The GW registered tiers `rdb`, `hdb` and `idb`, REST `/energy/meta` returned 200, and feed rows reached the `rdb` tier. `down` left no processes. |
| **Live, Docker Compose** (`tests/resolver/compose-live.sh`): build the image, resolve in service mode, render, `docker compose up --wait`, probe from the host, `down -v` | **iw: 8 containers, PASS. iw-qs2: 16 containers (QR, 2 worker groups, REST adapter), PASS.** Every service started and matched the resolved stack. `prepare` exited 0. The data volume was owned by `kx`. The published GW answered qIPC with tiers `rdb`, `hdb` and `idb`. Feed rows flowed TP → RDB tier → GW. REST returned 200 on the GW (iw) and on the REST adapter (iw-qs2). No container logged an error. There were zero host paths in `compose.yaml`, and wiring was by service name (`-tpHost tp`, `-rdbHost chained-rdb`, `IDB=[:idb:5015]`). |
| **Live, Helm on Kubernetes** (`tests/resolver/helm-live.sh`): build the `app` image, resolve in service mode, render `values.json`, a throwaway k3d cluster, `helm install --wait --wait-for-jobs`, probe through port-forwards, delete the cluster | **iw: 8 pods, PASS. iw-qs2: 16 pods, PASS.** Every Deployment was ready and matched the resolved stack, and the `prepare` Job completed. Every pod ran the `app` image with nothing mounted from the host. The GW answered qIPC with tiers `rdb`, `hdb` and `idb`. Feed rows reached the GW, REST returned 200 (on the REST adapter for iw-qs2), and no pod logged an error. The run found one gap, fixed: the image needed `config/` (the catalog) as well as `core/`, `components/` and `samples/`. |
| **The manifest fix is safe** (finding 7) | `golden.sh` re-run against the fixed manifests: Nick's launcher output is byte-identical. `ra_manifest_field` returns the same words. `tests/test_components.py` OK. |
| **The resolver alone composes the stack** | After moving composition into q: parity 7/7, refusals 9/9 and add-ons still pass; the bash runner and the Compose run (iw) pass live again. `-env`, `-components all` and a resolve from another directory with no environment work. |

## 6. Findings in the current branch

These came from writing the contracts, and are worth fixing whatever happens to this proposal.

1. **doc-ingest and the RDB both write `HDB_DIR`.** INGEST splays content and vectors into it and
   writes `ingestState`. The single-writer rule refuses any doc-ingest stack. That's correct, but it
   needs a decision: partition ownership, or a declared shared writer.
2. **Hidden ordering in bash.** The IDB and QR are started in `pre_core` because other processes dial
   them at start-up. In contracts these become explicit `wait` needs.
3. **`GW_NO_REST=1` is unconditional under query-scaling**, so with `REST_GW_COUNT=0` the stack has no
   REST at all. The contract emits `-noRest 1` only when a REST adapter exists.
4. **`components/gpu` couples the GPU runtime to the CAGRA index.** See the desk-check.
5. **The analytics load order** blocks a clean auth add-on. See the desk-check.
6. **query-scaling adds a second ingress.** With query-scaling attached, REST is served by the REST
   adapters, not the GW. A fronting proxy that hides only the GW would leave REST reachable around
   it. The resolver caught this: "only Envoy is public" failed once the adapters became `public`.
   The fixture closes the adapters and gives Envoy an optional need on them. The real routing belongs
   to the kx-auth demo update (KXI-74945).
7. **Eight of the nine `component.q` manifests weren't valid q.** `` .comp.name:`dual-mode; `` is
   `` `dual `` minus an undefined `mode`. Nothing noticed, because `ra_manifest_field` reads them with
   sed and `tests/test_components.py` with regexes. Fixed here: hyphenated names are quoted
   (`` `$"dual-mode" ``, `` `$("query-api";"batch-ingest") ``) and both readers drop the quoting.
8. **Two default forms in the env files.** 14 lines use `${X-default}` and the rest `${X:-default}`.
   They differ only for a variable exported empty on purpose, and q's `getenv` can't tell empty from
   unset, so the resolver reads both as `:-`. Proposed: rewrite the 14 to `:-`.
9. **One default is shell.** gpu's `CAGRA_INDEX_HOME` defaults to `$(dirname "${HDB_DIR%/}")/cagra`.
   The resolver doesn't run shell, so `components/gpu/roles.q` gives the same rule in q
   (`.res.default`).
10. **batch-ingest's loader has no contract yet.** In the launcher, dual-mode's hook registers
    `batch-ext.q` as `RA_EXT_BATCH` in the topology file, and the operator-run `batch-load.sh` reads
    it from there. The prototype transcribed batch-ingest as contributing nothing, so dual-mode's
    extension on role `BATCH` matches no instance; the catalogue flags it. The fix is a contract:
    `BATCH` as a `job`-lifecycle role, which every target then renders (Compose's `jobs` profile, a
    Kubernetes Job, a oneshot unit).

## 7. What this prototype does not do yet

- **Kubernetes has run on one node only.** The chart's data volume is a single PVC that every pod
  mounts. `ReadWriteOnce` works when every pod lands on one node; a multi-node cluster needs
  `ReadWriteMany` storage (`dataAccessMode`, or `dataClaim` for an existing claim). Every `helm
  upgrade` restarts every pod, because each waits for that revision's `prepare` Job.
- **The runner doesn't act on `ready` checks or `prepare` for containers.** `ready` passes through to
  Helm's readiness probe only; `prepare` runs only in the bash runner.
- **Run-time scaling:** the resolver reads `RA_SCALE`, not the topology file `scale.sh` maintains.
- **Combination rules** (section 3) are recorded, not implemented.
- **Cron schedules** aren't mapped to systemd timers.
- **The resolver's edge cases:**
  - a `-e` user env file isn't exercised by the tests;
  - q may collapse single-character strings inside lists of equal-length strings.

## 8. Migration path

Each step is shippable on its own:

1. **Land the resolver beside the launcher.** `run.sh` keeps them in step: any change to
   `hooks.sh` or `launch.sh` that alters a command line fails parity until the contract matches.
2. **Point `run-proc.sh` at `stack.tsv`**, so Compose stops running bash composition in each
   container.
3. **Render Helm from `stack.json`** through the generic chart, retiring `_helpers.tpl`. Add systemd
   and supervisord, which were never built in the bash model.
4. **Retire `hooks.sh` hook by hook.** `env`, `core_args`, `core_env`, `start_one`, `processes`,
   `port` and `owns` are all data now. Keep `verify` as an escape hatch until `ready` replaces it.
5. **Make `startup.sh` call `stack.sh`.**

All five are done. The launcher, every `hooks.sh`, `run-proc.sh`, the hand-written Compose file and Helm
chart, and the `component.env` files are deleted; `startup.sh`, `shutdown.sh` and `restart.sh` are thin
wrappers over `stack.sh`. The launcher's captured command lines are kept as the stored references in
`tests/resolver/golden/`, which `run.sh` compares against. Sections above that describe the launcher
describe the history of this branch.

## 9. Open questions

- **The manifest:** fold `roles.q` into `component.q`? Both are q now. They're separate only so the
  prototype barely touches Nick's files.
- **Settings in q?** The resolver reads `component.env`, and `.comp.env` already lists each file's
  names. Declaring the defaults in `roles.q` (as `.res.default` already does for one) would retire the
  env-file format. During migration that duplicates what the launcher still reads.
- **Registration with the GW** (a process says "I serve tier X" at start-up) as a later alternative
  to static needs, for elastic scale. The `-<x>Port` / `-<x>Host` contracts stay valid either way.

## 10. Glossary

| Term | Meaning |
|---|---|
| **Role** | A kind of process with a fixed argument contract: TP, RDB, the writedown RDB, IDB, GW, QP_N, Envoy. A role is the unit a component declares. |
| **Instance** | One running process of a role, named by its `-procName` (`RDB`, `HDB_1`, `REST_GW_0`). A role in a group has several instances. |
| **Contract** | A role's declaration in `roles.q`: script or command, port, fixed args, needs, what it provides, what it writes and produces. The contract never changes because of what else is in the stack. |
| **Need** | A dependency argument, such as `-hdbPort`, filled with the ports (and in service mode the hosts) of the instances that provide what it names. It can be required or optional, one or `many`, and `group same`; it can be delivered as an argument or an env var. |
| **Provides** | A capability an instance offers to needs: `tickerplant`, `hdb-store`, `gateway`, `router`, `rest-adapter`. |
| **Tier** | A GW query tier an instance serves (`rdb`, `idb`, `hdb`). A need can name a tier instead of a capability. |
| **Capability** | A feature a role *requests* (e.g. `gpu-runtime`), which an extension contribution can attach to. It is the opposite direction to *provides*. |
| **Selector** | A filter over instances by `name`, `role`, `kind`, `tier`, `provides` or `capability`, used by needs, extensions and `after`. |
| **Replacement** | An evolved role that takes the place of an earlier one under the same name, in the same position: intraday-writedown's writedown `RDB`. |
| **Group** | A set of roles instantiated N times together, e.g. query-scaling's `worker` group (`RDB_i`, `HDB_i`, `QP_i`). Instances carry `index` and `group` attributes. |
| **Extension contribution** | q files attached to every instance a selector matches, plus that extension's own args, needs and env. They reach the process through `RA_EXT_<NAME>` / `RA_EXT_ALL`, which Nick's core already loads. |
| **Predicate** | A `when {[i;s]}` lambda over an instance and the resolved stack. It decides whether an arg, extension or prepare step applies, so a rule never has to ask which components are attached. |
| **Setting append** | A component extending a list-valued setting (dual-mode adds its schemas to `SCHEMA_DIR`). |
| **Prepare step** | A filesystem step (`mkdir`, `link`, `rm`, `unlink`) performed before anything starts: by the runner on bare metal, by the `prepare` service in Compose. |
| **Kind** | `q` (a q script), `command` (any executable, e.g. Envoy) or `external` (not launched; only an address, e.g. a corporate Keycloak). |
| **Lifecycle** | `service` (long-running), `job` (one-shot) or `cron` (scheduled). |
| **Expose** | `public` (published to the host or ingress) or `internal`. |
| **Host mode** | How instances address each other. `local`: no host arguments, as the launcher does today. `service`: every instance's host is its service name, for Compose and Kubernetes. `env`: per-role host variables, for multi-host bare metal. |
| **Service name** | An instance name lower-cased with `_` → `-` (`CHAINED_RDB` → `chained-rdb`). The resolver and renderers use the same rule. |
| **Resolver** | `resolve.q`: turns the manifests, the env files and the contracts into a resolved stack. It is pure: it starts nothing. |
| **Resolved stack** | The output of the resolver: `stack.tsv`, `stack.json`, `stack.env` and `stack.prepare`. These hold every instance's exact command line, env, port and start order, plus the stack's settings. It is the single artifact every target consumes. |
| **Runtime settings** | The variables the env files declare, which q reads with `getenv`. The resolver reads them from the files and they travel in the resolved stack, so targets that inherit no shell (containers) still get them. |
| **Runner** | `stack.sh`: the bash target. It starts, stops and reports on the instances in `stack.tsv`. |
| **Renderer** | `render.q`: writes a target's artifacts (`compose.yaml`, a Helm values file for the generic chart, systemd units, a supervisord config) from `stack.json`. It contains no composition logic. |
| **Golden** | The expected output captured from Nick's own launcher by dry-running it (`golden.sh`). |
| **Parity** | The resolver's output equals the golden for every instance: argv (flag-normalised), `RA_EXT_*` and per-process env. |
| **Single writer / single producer** | Validation rules: no two instances write the same directory, and no two produce the same derived table. |
| **Combination rule** | Not yet implemented. A rule for when two components together change behaviour, not just wiring (intraday-writedown replicas must be chained). Without one, the resolver should refuse the combination. |
