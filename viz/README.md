# Stack Visualizer

Draws a stack from what the resolver writes about it. It reads `stack.json` (ADDONS.md, Outputs) and never
composes, starts or stops anything.

- **Instances** are cards: name, role, port, script, and a badge when the instance is exposed.
- **Needs** are edges, one per pair of instances, coloured by the need's flow (the last word of its `@needs`,
  [ADR 0003](../adr/0003-flow-on-the-need.md)): `pull` carries data from the provider to the needer, `push`
  from the needer to the provider, `both` both ways, and `register` (dotted) no data. Arrowheads point where
  data arrives. Clicking an edge lists each need on it with its flag and the capability's meaning.
- Which provider fills a need is read from the needer's command line: the port after the need's flag.

## Running it

Needs Node 20 or later and a q with the qdoc parser on its module path.

```bash
Q=~/.kx/bin/q viz/scripts/resolve-stacks.sh     # resolve every root stack into viz/public/stacks/
npm --prefix viz install
npm --prefix viz run dev                        # http://localhost:5173/?stack=iw
npm --prefix viz test                           # the model's tests, against the resolved root stacks
npm --prefix viz run build                      # a static site in viz/dist
```

A stack the resolver refuses is shown with the resolver's message.
