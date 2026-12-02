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
- **Panels**: an instance's command line (each flag linked to its edge), its files in load order, the settings it
  reads and its readiness check; a file opens in the code panel, its source beside its own qdoc.
- **Deployment view**: Compose, Helm, systemd or supervisord, as `render.q` rendered the stack (its `units.json`):
  each instance in its unit, each shared directory as its volume, what is published, framed by the project, release
  or target.
- **Refusals**: a stack the resolver refuses is drawn from its `refusal.json`, the rows resolved before the refusal,
  with what it refused marked in red (the writers of one directory, or an unmet need as a dangling edge).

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
(`scripts/sources.q`: each instance's files and their parsed qdoc) and `deploy/<target>/` (`scripts/render-stacks.sh`:
the stack resolved for the target's host mode, and `render.q`'s `units.json`).

## Seeing your own stack

```bash
viz/viz.sh -c intraday-writedown [-x <addon-dir>[,...]] [-scale N] [-port 5180] [-e envfile] [-o outdir]
```

Resolves the stack you name (stack.sh's flags; `-c ''` is core alone) and serves the app with it at
http://localhost:5180/, building `viz/dist` first when it is missing and npm is on PATH. The stack appears as `local`,
and the Components box re-resolves it when you tick a component; add-ons given with `-x` stay attached. Apart from that first
build (`viz/node_modules`, `viz/dist`), it writes only under its output directory, starts no stack process, opens no handle to any instance, and listens on 127.0.0.1 only.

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
npm --prefix viz test                           # the model, view and deployment tests (after resolve-stacks.sh)
q viz/scripts/sources-test.q                    # the sources bundle, on iw
viz/scripts/viz-sh-test.sh                      # viz.sh end to end
```
