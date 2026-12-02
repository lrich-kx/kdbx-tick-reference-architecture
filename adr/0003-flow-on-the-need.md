# 0003: A need's flow is written on the need, not on the capability

**Status:** Proposed, 2026-12-02. Implemented in PR #9.

## Context

A need says which instance depends on which: `RDB -tpPort` needs `tickerplant`, so the RDB depends on the TP.
It does not say which way data moves along it. The Stack Visualizer draws a stack's needs as its data paths,
so it needs that direction.

In most needs, data moves from the provider to the needer: the TP publishes to the RDBs, and the HDB, RDB and
IDB answer the GW's queries. The exceptions depend on who needs the capability, not on the capability itself.
`tickerplant` is pulled by the RDB, pushed into by the FH (it publishes), used both ways by the RTE (it
subscribes, then publishes derived rows back), and carries no data at all for the HDB, which only registers
for end-of-day reloads. The same holds for other capabilities: a QP pushes results to the `gateway` that a REST
adapter pulls answers from, and the writedown RDB pushes into the `idb` it signals after each flush.

## Decision

A need carries a flow, written as the last word of its `@needs` line: `pull` (the default, written or not),
`push`, `both` or `register` (a control edge with no data). The catalog step compiles it into `needs.q` with
the rest of the need, the lint refuses any other word and two flows on one line, and `stack.json` lists it
beside each `neededBy` entry (`capabilities[].flow`).

## Alternatives considered

- **A flow on the capability** (`@flow` beside `@capability`). One tag per capability instead of one per need,
  but wrong for `tickerplant`, `gateway` and `idb`, which flow differently for different needers.
- **A mapping inside the visualizer.** No change to the framework, but a second description of the wiring,
  kept apart from the code that reads the flag, which is the drift `@needs` exists to prevent.
- **No direction: data always flows to the needer.** True for most needs, and the default, but it draws the
  FH's publish backwards and shows the HDB's registration as data.

## Consequences

- The direction sits beside the flag in the script that uses it, so it changes in the same diff as the code.
- Only the exceptions carry a word. `push`: `fh.q`'s `-tpPort`, query-scaling's `qp.q -gwPort` and
  `gw-ext.q -qrPort`, and the writedown RDB's `-idbPort`. `both`: `rte.q`'s `-tpPort`. `register`: `hdb.q`'s
  and doc-ingest's `-tpPort`.
- The resolver ignores the flow: it changes no command line, no start order and no refusal. It is read by
  `stack.json`'s readers only.
