# Stacks: the application model

> **Out of date.** Contracts are now plain q tables in each `component.q` (`.comp.roles`, `.comp.needs`,
> `.comp.extend`, `.comp.catalog`): no `roles.q`, `.res.role`/`.res.group`/`.res.ext`, selectors, stages,
> `kind`/`tier`/`capability`, `set` or groups. [ADDONS.md](ADDONS.md) is the model and
> [tests/resolver/FORMAT.md](tests/resolver/FORMAT.md) the resolver's working spec; this page is merged into
> them later.

A stack is described once, as **contracts**: what each process runs, which settings it reads, and what
it needs from the rest of the stack. The **resolver** turns a choice of components into a **resolved
stack**: every instance's command line, environment and start order. **Renderers** turn that one
resolved stack into each deployment: the bash runner, Docker Compose, Helm, systemd and supervisord.
None of them composes anything, so every target runs the same stack.

Three companion files:
- [CATALOG.md](CATALOG.md): **what exists now**. Every role, its needs, the vocabulary of names
  that needs and selectors use, the extensions, and every setting with its default. Generated from
  the contracts. Read it before writing a contract, and reuse its names.
- [tests/resolver/FORMAT.md](tests/resolver/FORMAT.md): **the full format**. Every key, the settings
  grammar, and the output files. Open it when a key or rule you need isn't shown below.
- [RESOLVER.md](RESOLVER.md): why the model is shaped this way, and the evidence behind it.

## 1. The model

| Term | Meaning |
|---|---|
| **Component** | A directory under `components/` (or anywhere, as an add-on) with `component.q` (the manifest: `requires`, `core`, `modules`), `component.env` (its settings) and `roles.q` (its contracts). `core/` is the component every stack has. |
| **Role** | What a process does: `TP`, `RDB`, `GW`. Declared once with `.res.role`. Its **kind** is `q` (a q script), `command` (any program, such as Envoy) or `external` (an address only, such as an IdP). |
| **Instance** | One running copy of a role. Most roles have one instance; a **group** has one per index. |
| **Group** | Roles that scale together, declared with `.res.group`: query-scaling's worker group is `RDB_<i>`, `HDB_<i>` and `QP_<i>`, repeated `RA_SCALE` times. |
| **Contract** | A role's fixed command line: its script, port, fixed args and needs. Components never edit another component's contract; they extend it. |
| **Need** | An argument filled from the stack: `-tpPort` is "whatever provides `tickerplant`". A need names *what*, never *which instance*. It may be `many`, optional, limited to the same group, or delivered as an env var. |
| **Provides / tier / capability** | The names needs and selectors match. **Provides** is a service a role offers (`tickerplant`, `hdb-store`). A **tier** is a GW query tier (`rdb`, `hdb`, `idb`). A **capability** is a trait an extension can target (`gpu-runtime`). |
| **Replacement** | A role redeclared with `replace 1b`: intraday-writedown's `RDB` replaces core's and stops providing the `rdb` tier. |
| **Extension** | `.res.ext`: files, args, needs, env or deployment keys added to every instance a **selector** matches (by name, role, kind, provides, tier or capability), optionally only when a **predicate** `{[i;s] …}` holds. This is how components change roles they don't own. |
| **Setting** | A variable an env file declares: `export X="${X:-default}"`. The resolver reads the files; the caller's environment overrides. `$RA_HOME` stays symbolic until a target places the repo. |
| **Prepare step** | `.res.prepare`: a `mkdir`, `link`, `rm` or `unlink` that must happen before anything starts. |
| **Host mode** | How instances find each other: `local` (one host), `service` (Compose and Kubernetes service names; the resolver adds `-<x>Host` beside every `-<x>Port`), `env` (a host variable per role). |
| **Resolved stack** | The output: `stack.json` (for renderers), `stack.tsv` (for the bash runner), `stack.env`, `stack.prepare` and `stack.modules`. |

The rules the resolver enforces are in §5. They are what make a stack correct by construction: one writer
per directory, one producer per derived table, no unmet needs, no port clashes, no cycles.

## 2. Compose and deploy a stack

A stack is a choice, not code. Pick components; the resolver pulls in what they require.

1. **Resolve.**
   ```sh
   q core/scripts/resolve.q -components intraday-writedown,query-scaling -scale 2 -out /tmp/stack
   ```
   Options: `-extra <dir>,…` (add-ons outside `components/`), `-hostMode local|service` (use
   `service` for Compose and Helm). Settings come from the environment, which overrides every
   component's `.comp.defaults`: `HDB_DIR=/data/hdb q core/scripts/resolve.q …`, or source an
   `export` file first (`stack.sh -e <file>` does). `-show settings` lists each value and its source.
   Done when it exits 0; on a refusal, see §5.
2. **Inspect.** `stack.json` lists every instance in start order with its `cmd`, `env` and `after`.
   On bare metal, `core/scripts/stack.sh print -c <components>` shows the same as a table.
3. **Deploy**, with one of:

   | Target | Command |
   |---|---|
   | Bare metal | `core/scripts/stack.sh up -c intraday-writedown -m 2` (then `status`, `down`) |
   | Compose | `q core/scripts/render.q -in /tmp/stack -target compose -out /tmp/stack -image kdbx-ra:dev`, then `RA_REPO=$PWD docker compose -f /tmp/stack/compose.yaml up -d` |
   | Helm | `-target helm -image kdbx-ra:app`, then `helm install <name> core/scripts/render/helm -f /tmp/stack/values.json` |
   | systemd | `-target systemd`: one unit per instance plus `<prefix>.target` |
   | supervisord | `-target supervisord`: one program per instance in one group |

   Images: `docker build --target runtime -t kdbx-ra:dev -f core/scripts/render/docker/Dockerfile .`
   for Compose (the repo is mounted), `--target app -t kdbx-ra:app` for Helm (the repo is baked in).
   Done when the target's own check passes: `stack.sh status` exits 0, `compose up --wait`, or
   `helm install --wait`.

`tests/resolver/compose-live.sh <stack>` and `tests/resolver/helm-live.sh <stack>` do steps 1 to 3 and
then probe the running stack: the GW's tiers, data flowing from the feed to the GW, REST, and clean logs.

## 3. Recipes

Each recipe ends on a check. A contract is right when the resolver accepts it **and** the stack runs:
the resolver checks the wiring, but only the q script knows what arguments it really parses.

### 3.1 Add a role to a component

1. Read the role's q script for the arguments it parses (`.Q.opt .z.x`, `CLI_ARGS`) and the settings it
   reads (`getenv`).
2. In the component's `roles.q`, declare it. A real example, core's FH:
   ```q
   .res.role `name`script`port`args`needs!(
     `FH; "core/src/fh.q"; `FH_PORT;
     ("-fhDir";"$FH_ANALYTIC_DIR";"-fhTimer";"$FH_TIMER");
     enlist `arg`provides!("-tpPort";`tickerplant));
   ```
   Every argument that points at another process is a **need**, never a literal port. Fixed args use
   `$SETTING` tokens. Declare `writes` for each directory setting it writes and `produces` for each
   derived table it publishes, so the single-writer and single-producer rules cover it.
3. Add every new setting to the component's `component.env` as `export X="${X:-default}"`, and
   to `.comp.env` in `component.q`.
4. Done when: the stack resolves, the new instance appears in `stack.json` with the arguments the
   script expects, `UPDATE=1 bash tests/resolver/catalog.sh` has regenerated the catalogue, and the
   stack passes `tests/resolver/compose-live.sh`.

### 3.2 Add a component

1. Create `components/<name>/` with:
   - `component.q`: `.comp.name`, `.comp.requires`, `.comp.core` (a semver string whose major matches
     `core/VERSION`), `.comp.modules` (KDB-X `kx.*` modules only), and the list fields the template
     shows (`components/_template/component.q`). It must load as q: write hyphenated names as
     `` `$"dual-mode" `` and lists as `` `$("query-api";"batch-ingest") ``.
   - `component.env`: its settings (§1). Use only `export` lines; give a shell-computed default with
     `.res.default` in `roles.q` (gpu's `CAGRA_INDEX_HOME` is the example).
   - `roles.q`: its roles (§3.1) and its extensions to roles it doesn't own (below).
2. To change a role you don't own, extend it by what it **provides** rather than by name, so the
   extension follows the stack's shape. dual-mode's index arguments, applied to every `hdb-store` and
   only on the instances a predicate picks:
   ```q
   .res.ext `select`files`args!(
     (enlist `provides)!enlist `$"hdb-store";
     enlist "components/dual-mode/src/hdb-ext.q";
     (.res.when[.dm.isVec;("-buildIndex";"1")];
      .res.when[.dm.isWriter;("-vectorWriter";"1")]));
   ```
   Predicates see the instance and the resolved stack, so "the first worker HDB, else the core HDB"
   is one rule that holds with or without query-scaling. Write the rule that way, never as a test
   for which components are attached.
3. Done when: `python3 tests/test_components.py` passes, every stack that includes the component
   resolves, the catalogue shows no extension marked **(no declared role matches)**, and a live run
   of one such stack passes.

### 3.3 Add an add-on from another repository

An add-on is a component outside `components/`, attached with `-extra <dir>` (`stack.sh -x <dir>`). It
needs only `roles.q`, plus `component.env` if it has settings. While its `roles.q` loads, `.res.dir`
is its own directory, and in its `component.env`, `$COMPONENT_DIR` is.

The worked example is the kx-auth Envoy gateway, in `tests/resolver/fixtures/kx-auth-envoy/roles.q`:
- two extensions on whatever provides `gateway`: an `early`-stage file that loads the auth modules
  before the GW defines its analytics (which kx.auth wraps at definition), and a `process`-stage
  file that activates them after, with its settings and, through `set`, everything the GW's
  container needs: the modules as `files` mounts, the uid as `user`, a `ready` healthcheck;
- the same `expose internal` on whatever provides `rest-adapter`, because query-scaling serves REST
  there and a proxy is only a boundary if it is the sole way in;
- `ENVOY` and `KEYCLOAK`, `command` roles: any program in its own image, with its config as
  `files` and further listeners as `extraPorts`. Envoy's needs arrive as env vars (`KX_GATEWAY_ADDR`).

Rendered for Compose, that is the whole project: `tests/resolver/render-addon.sh` checks the mounts,
healthcheck, uid and ports Compose reads back. The add-on's directory is mounted at its own path on
the instances that refer to it, so the absolute paths the resolver wrote hold in the container.

A GPU node is the smallest add-on: one more instance of the core RTE script with its own enrichment,
carrying the `gpu-runtime` capability that a second add-on dresses with GPU env, resources and image
(`tests/resolver/fixtures/gpu-rte`, `gpu-runtime`). It changes no other instance.

Done when: the base stacks resolve with and without the add-on, adding it changes only the instances it
means to change (diff the two `stack.json` files), and `compose-live.sh <stack> <dir>` passes.

### 3.4 Add a deployment target

1. Add a renderer to `core/scripts/render.q` that reads only `stack.json`: one artifact per instance,
   from that instance's row (`name svc kind lifecycle port after env cmd expose image ready
   schedule`) and the stack's `env`, rewriting `$RA_HOME` to where the target puts the repo. A
   renderer that needs to know a role's name is composing; move that knowledge into a contract.
2. Map each row of the matrix in §4 for the new target, and record what it can't do in §4's
   differences.
3. Done when: the target's own validator accepts the output of `tests/resolver/render-real.sh`'s
   stacks (add it to `render-check.sh`), and a live run of the `iw` stack passes.

## 4. What each renderer does

| Concern | Bash runner | Compose | Helm | systemd | supervisord |
|---|---|---|---|---|---|
| Identity | `-procName` | service `svc` | Deployment and Service `svc` | `<prefix>-<svc>.service` | `[program:<svc>]` |
| Settings | exports `stack.env`, then the row's `env` | `environment:` | container `env` | `Environment=` | `environment=` |
| Wiring | `local` | `service`: service names | `service`: service names | `local` | `local` |
| Order | waits for each `after` port | `depends_on` (started) | init container waits for each `after` port | `After=`, `Wants=` | `priority` only |
| Data | host directories; runs `stack.prepare` | volume `data` at `/data`, seeded owned by `kx`; one-shot `prepare` service | one PVC at `/data`; `prepare` Job; `fsGroup` | host directories | host directories |
| Published | everything binds the host | `ports:` for `expose public`, on 127.0.0.1 for `loopback` | `LoadBalancer` for public, `ClusterIP` otherwise | everything binds the host | everything binds the host |
| Ready | port open | running | `ready` → readiness probe, else TCP | started | started |
| Restart | none | `on-failure` | `Always` | `on-failure` | `unexpected` exits |
| Jobs, cron | skipped | jobs behind profile `jobs`; cron not rendered | `Job`, `CronJob` | oneshot units; no timers | not rendered |
| Code | the checkout | repo mounted read-only (`runtime` image) | baked into the `app` image | the checkout | the checkout |
| Modules | checks `stack.modules` on this host | the image's | the image's | the host's | the host's |

Intentional differences, each with its reason:
- **supervisord orders by priority only.** It has no dependency model; processes retry their
  connections.
- **Compose has no scheduler,** so `cron` rows are listed as comments, not services.
- **Helm's data volume is one PVC.** `ReadWriteOnce` works when every pod lands on one node; across
  nodes, set `dataAccessMode: ReadWriteMany` (NFS, EFS, CephFS) or `dataClaim`.
- **Every `helm upgrade` restarts every pod,** because each pod waits for that revision's `prepare` Job.
- **The images add only `kx.log` and `printf`** to the official image, which ships `kx.ai`,
  `kx.rest`, `kx.kurl`, `kx.objstor` and `kx.pq` (5.0.20260723). A stack whose `stack.modules` lists
  anything else (gpu's `kx.cuvs` and `kx.gpu`) needs an image that has it.
- **systemd and supervisord don't run `prepare`.** Run `stack.prepare` once before starting them.

## 5. When the resolver refuses

The resolver stops at the first problem with `resolve: <message>` and exit 1. Read the message; it names
the file, role or instance. The common ones:

| Message contains | Means | Do |
|---|---|---|
| `has no match (required need unmet)` | Nothing in the stack provides what a need asks for | Add the component that provides it (see the vocabulary in CATALOG.md), or make the need optional (`required 0b`) if the role works without it |
| `matches N instances but many=0b` | A single-valued need found several providers | Narrow it (`group same`, a tier) or declare `many 1b` if the script takes a list |
| `single-writer rule` | Two instances write the same directory | Give one its own directory setting, or make one the only writer |
| `single-producer rule` | Two instances produce the same derived table | Produce a different table, or replace the other role |
| `duplicate port` | Two instances bind one port on one host | Give the role its own port setting |
| `after/wait cycle` | Instances wait for each other | Make one need `wait 0b` if it only signals later (as the RDB's EOD reload does) |
| `unknown … key` | A key outside the format | Check the spelling against FORMAT.md |
| `replacement has no original` / `duplicate role name` | `replace 1b` with nothing earlier, or a second role with a taken name | Fix the name, or load the original's component first (`requires`) |
| `<file>:<line>:` | A settings line outside the grammar | Rewrite it as `export X="${X:-default}"`; move shell to `.res.default` |
| `contract mismatch` / `lacks a semver .comp.core` | The manifest's `core` doesn't match `core/VERSION` | Fix `.comp.core` |

## 6. Writing `roles.q`

- **It is data.** A `roles.q` only calls `.res.*` functions. Read settings inside lambdas with
  `.res.env` (`.res.envj` for numbers), which run at resolve time, or as `$SETTING` tokens.
- **A list of same-keyed dicts is a table in q.** The `.res.*` functions accept either form, so write
  needs and roles naturally. Inside your own lambdas, expect the stack `s` as a table and keep any list
  of dicts you build as `(dict;::)` pairs.
- **Quote names with hyphens.** `` `hdb-store `` is `` `hdb `` minus `store`; write `` `$"hdb-store" ``.
- **Predicates take `[i;s]`:** `i` is the instance (a dict with `name`, `role`, `index`, `group`, …)
  and `s` is the stack (a table with one row per instance). Prepare steps without a selector take `[s]`.
- **Values from lambdas are not expanded.** A lambda returns final strings; build paths from
  `.res.env`.
- **Reuse names from the vocabulary** in CATALOG.md before inventing a new `provides` or tier.

## 7. Known application gaps

These are limits of the q application, not of the model:
- **No shard routing in the GW.** Sharded write groups can be declared, but the GW can't route by shard.
- **`qp.q` takes a single `-gwPort`,** so a QP can't serve several gateways.
- **doc-ingest's INGEST and the RDB both write `HDB_DIR`.** The resolver refuses any doc-ingest stack
  until one owns it.
- **`components/gpu` bundles the GPU runtime with the CAGRA index,** so the runtime can't be used alone;
  the `gpu-runtime` fixture shows the split.

Not yet transcribed into contracts:
- **`mcp`**, so it can't be resolved.
- **batch-ingest's loader.** `batch-load.sh` runs on demand and isn't a role yet, so dual-mode's
  extension on role `BATCH` has nothing to apply to (the catalogue marks it). It becomes a `job` role.

## 8. Add-ons in other repositories

| Add-on | Repository | Attaches by | Status |
|---|---|---|---|
| kx-auth Envoy gateway | gitlab `kx-auth`, `public/demos/envoy-gateway` | extensions on `gateway` and `rest-adapter`; roles `ENVOY` and `KEYCLOAK` (`command`) | Modelled as `tests/resolver/fixtures/kx-auth-envoy`, with the same contract; the demo runs on this model (KXI-74945), Compose fully rendered |
