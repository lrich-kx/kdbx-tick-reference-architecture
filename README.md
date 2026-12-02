# Tick-X Reference Architecture

Reference tick systems for KDB-X: a tickerplant, realtime and historical databases, an enrichment engine and a
gateway that queries both, with components you can add for intraday writedown, query scaling, a structured
query API, document and vector search, GPU search and an MCP server. One description of the stack runs on a
single host, on Docker Compose or on Kubernetes through Helm.

For KDB-X itself, its modules and tutorials, register at the [KX Developer Center](https://developer.kx.com).

## Run a stack

You need a licensed KDB-X with `q` on `PATH` and the `kx.log`, `kx.printf` and `kx.rest` modules installed.
[OPERATIONS.md](./OPERATIONS.md#prerequisites) has the checks.

```bash
./core/scripts/stack.sh up                          # core: TP, RDB, HDB, FH, RTE and GW
./core/scripts/stack.sh up -c intraday-writedown    # core plus a component; -c takes a comma-separated list
./core/scripts/stack.sh status
./core/scripts/stack.sh down
```

The gateway listens on 5013. `stack.sh print` shows every process and its command line without starting
anything, and `q core/scripts/resolve.q -show -components intraday-writedown` prints the same as a table.
`stack.sh scale RA_SCALE=3` resizes a running stack that has query scaling.

For Docker Compose or Helm, resolve the same stack in service mode and render it:

```bash
q core/scripts/resolve.q -components intraday-writedown -hostMode service -out out/iw < /dev/null
q core/scripts/render.q -in out/iw -target compose -out out/iw < /dev/null    # or -target helm
```

[ADDONS.md](./ADDONS.md#renderers-and-runners) covers the images and the Helm chart.

## Find your way around

- [CATALOG.md](./CATALOG.md) lists every component and every root stack, each with a generated card: what it is
  for, its roles and their flags, the capabilities it provides and needs, and the command lines it resolves to.
  A stack's card has its capability map, which shows how the pieces connect. Start here.
- [ADDONS.md](./ADDONS.md) is the manual for writing a component or an add-on outside this repo. Its first page
  is enough to write one; the rest is reference, including the glossary.
- [OPERATIONS.md](./OPERATIONS.md) is the operator's guide: prerequisites, ports, settings and the
  compositions that have been run.
- [ARCHITECTURE.md](./ARCHITECTURE.md) describes the design of the core and its components, and
  [RESOLVER.md](./RESOLVER.md) explains how stacks are composed and why.
- [CONTRIBUTING.md](./CONTRIBUTING.md) covers adding a component or changing the core.

Each role's script documents itself in qdoc: what the role does, each flag it reads and each capability it
provides. The cards are generated from those headers and the components' `component.q` files.
`core/scripts/catalog.sh` regenerates them, and the tests fail when one is stale.

## Layout

```
core/                 the core stack: role scripts (src/), the resolver, renderers and runners (scripts/),
                      shared q utilities (utils/), and its component.q and card
components/<name>/    one directory per component: component.q, CARD.md, README, scripts and tests
stacks/               a generated card per root stack, with its capability map
samples/              schemas, sample data, feed handlers, analytics and enrichments
config/               the deployment catalog (catalog.q)
tests/                cross-component tests; tests/resolver/ holds the resolver, render and live suites
arch/                 architecture diagrams
tick/, tick-x/        the two original stacks, kept runnable until the components replace them
app/                  run-time data: TP logs, HDB and IDB directories, process logs
```

## The original stacks

[tick](./tick/README.md) is the basic tick architecture, with some customisation beyond the
[KDB-X system architecture](https://code.kx.com/kdb-x/how_to/manage_streaming_data/architecture.html) in the
KDB-X documentation. [tick-x](./tick-x/README.md) adds an intraday database: the main RDB receives the TP's data
and flushes int-partitions to disk on a timer, a chained RDB serves `rdb` queries so the writedown never blocks
them, and an IDB serves the flushed partitions. The `intraday-writedown` component is the same design on the
core.

Copyright 2026 KX Systems, Inc
