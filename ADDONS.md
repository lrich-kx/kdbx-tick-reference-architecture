# Writing a component or an add-on

A **component** adds processes to a stack, or adds behaviour to processes that are already there. An
**add-on** is a component that lives outside this repo, attached with `-extra <dir>`. Both are written the
same way: one `component.q` of plain q tables, plus the q files it loads. You never edit the RA's files.

## The page you need

**Ten terms.** A **role** is a row in a roles table: a q script started with a port and arguments. An
**instance** is one running copy of a role. A role **provides** capabilities (symbols such as `` `tickerplant ``
or `` `rdb ``), and a **need** fills a command-line flag with the ports of whatever provides something. An
**extension** adds q files, arguments or settings to an existing role. **Expose** says who can reach an
instance. A **setting** is a named value with a default, overridden by the environment. **Scale** runs
several instances of one role. The **resolved stack** is the table of every instance with its full command
line, and a **renderer** turns it into Compose, Helm or the bash runner.

**The file.** `component.q` sets `.comp.name` (shown in `-show`), `.comp.core` (the core version it was
written against, `"1.0.0"`; a different major version is refused), and optionally `.comp.requires` (other
components it needs) and `.comp.modules` (KDB-X modules its q files `use`, checked before start-up).
`.comp.dir` is set to the component's own directory before the file loads; use it for your own paths.

**Two verbs.**
- *Add a role*: a row in `.comp.roles`.
- *Extend a role*: a row in `.comp.extend` that names the role and the q files to `\l` after its script.
  Extensions load in component order, then in row order, so a later component builds on an earlier one.

**The tables.** Each is `flip` of a column list, one row per line. Give only the columns you use; the rest
take their defaults.

| `.comp.roles` | |
|---|---|
| `name` | The role's name, and the instance's `-procName`. A scaled role's name ends in `_N` (`HDB_N` runs `HDB_0`, `HDB_1`, …) |
| `script` | The q script, relative to the repo root, or absolute |
| `port` | A setting name (`` `GW_PORT ``), or a literal token (`"rp,$REST_PORT"`). A scaled role gives `` (`BASE;stride;offset) ``: port = BASE + stride×index + offset |
| `args` | Argument tokens. `"$VAR"` expands a setting. A conditional argument is `` .res.when[`SETTING;tokens] `` |
| `provides` | Symbols this role provides |
| `expose` | `` `internal `` (default), `` `loopback `` (127.0.0.1 on the host), or `` `public `` |
| `scale` | The setting holding the instance count, for a role named `…_N` |
| `writes` | Settings naming directories this role writes. Two instances writing one directory is refused |
| `mounts`, `ready`, `env` | Deployment: files made available (`SRC[=DEST][:rw]`), a readiness check (`` (`q;expr) ``, `` (`http;path) `` or `` (`cmd;line) ``), process environment |
| `replace` | `1b` replaces an earlier role of the same name, needs included |

| `.comp.needs` | |
|---|---|
| `role` | The role (yours or another component's) whose command line gets the flag |
| `arg` | The flag, for example `"-hdbPort"`. On Compose and Helm a flag ending `Port` is followed by the same flag ending `Host`, naming the instances' services (`-hdbHost hdb`) |
| `provides` | What it needs |
| `many` | `1b`: every match's port, in stack order. Default `0b`: exactly one |
| `optional` | `1b`: no match emits nothing. Default `0b`: no match is refused |
| `pair` | `1b`: only the match with my index (a scaled worker and its partner) |
| `wait` | Default `1b`: start after the matches. `0b` when they start later |

| `.comp.extend` | |
|---|---|
| `role` | A role name (`` `GW ``, `` `HDB_N ``), a list of them, or `"$SETTING"` holding instance names |
| `load` | q files loaded into the instance after its script, in order |
| `args`, `env` | Added to the instance's arguments and environment |
| `when` | A setting name: the row applies only when that setting is set and not `0` |
| `mounts`, `ready`, `expose` | Change the instance's deployment. Two rows changing the same one on an instance are refused |

**Settings.** `.comp.defaults` is a dictionary of setting names to string defaults (`$VAR` expands one
already known). A default may be a niladic function that reads settings with `.res.env`, computed once all
plain defaults are known. That is the only place for logic: a lambda in a table is refused, so a row names
a computed setting instead (in `when`, or a `role` of `"$SETTING"`). The environment overrides any default,
and `-show settings` prints each value and where it came from.

**Catalog files.** `.comp.catalog` lists q files every q process loads (tables, tiers, validators).
**Processes set themselves up**: a process creates the directories and links it needs when it starts.

**Inside an extension file.** It runs in the instance's process after the role's script, so the role's
functions exist. Read your own arguments with `.Q.opt .z.x`, and your settings with `getenv`.

**Seeing the result.** `q core/scripts/resolve.q -show -components a,b -extra <dir>,…` prints the resolved
stack: one row per instance, with its port, exposure, contributing components, loaded files and command
line. Every renderer reads the same table, and every refusal names the component and row at fault and what
to change. Core is always included; `-extra` directories load after every `-components` entry. Run `-show`
without your add-on first: it lists the role names, flags and exposures you can extend.

**Where things run.** `loopback` means 127.0.0.1 on Compose, and cluster-internal on Helm; on the bash
runner a process binds whatever its script binds. On Compose, a component's directory is mounted into
every instance that refers to it, at the same path, so don't list it in `mounts`.

**Other processes.** The RA renders q processes only. An add-on that needs a proxy, an identity provider or
anything else ships its own Compose file that `include`s the rendered project. On Helm, an add-on's own
files reach pods as ConfigMaps (up to about 1 MB each): every `-extra` directory an instance refers to, at its
own path, and every `mounts` source, at its destination, read-only. Files whose names start with `.` stay
behind. A larger add-on builds an image `FROM` the RA app image (`core/scripts/render/docker`, target `app`),
copying each of those sources to the same path, and renders with `-image <it> -filesInImage 1`:

```dockerfile
FROM kdbx-ra:app
COPY --chown=kx:kx . /abs/path/of/my-addon/
```

## Worked example: a probe

An add-on that adds one process and extends the gateway. Its directory holds `component.q`, `probe.q`
and `probe-gw.q`.

```q
/ component.q
.comp.name:`probe; .comp.core:"1.0.0";
.comp.defaults:`PROBE_PORT`PROBE_INTERVAL!("5040";"5000");
.comp.roles:flip `name`script`port`args!flip enlist
  (`PROBE; .comp.dir,"/probe.q"; `PROBE_PORT; ("-interval";"$PROBE_INTERVAL"));
.comp.needs:flip `role`arg`provides!flip enlist
  (`PROBE; "-gwPort"; `gateway);
.comp.extend:flip `role`load!flip enlist
  (`GW; enlist .comp.dir,"/probe-gw.q");
```

```q
/ probe-gw.q — loaded into the GW after its script and the RA's GW extensions
.probe.ping:{[] `pong};
```

```q
/ probe.q — calls the GW's .probe.ping every -interval ms (-gwHost is empty on the bash runner)
o:.Q.opt .z.x; h:hopen `$":",(raze o`gwHost),":",first o`gwPort;
.z.ts:{-1 string h(`.probe.ping;::)}; system "t ",first o`interval;
```

`-show` then lists one new instance, `PROBE`, internal, with `-gwPort` filled from the GW's port, and the
GW loading `probe-gw.q` after the RA's own extensions. Nothing else changes. This add-on is
[`tests/resolver/fixtures/probe/`](tests/resolver/fixtures/probe/), and `tests/resolver/compose-live.sh iw
tests/resolver/fixtures/probe` (or `helm-live.sh`, the same) deploys it and asks the GW for `.probe.ping[]`.
