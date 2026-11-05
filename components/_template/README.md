# <Component name>

One paragraph: what this component adds to the core tick architecture and the problem it
solves.

## In a stack

- **Purpose:** one line: the job this component does in a stack.
- **External capabilities:** what a client of the stack can call that it could not before (a q function, a tier, an endpoint, a protocol), or "none".
- **Qualities:** the qualities it changes (memory, concurrency, durability, security, ...), and in which direction.

## Value to the system

Written for a reader deciding whether to attach this component. What changes for them, what
it costs (processes, memory, I/O, configuration), and when they should not attach it.

## What it adds

| | Core alone | With this component |
| --- | --- | --- |
| Processes | | |
| Query tiers | | |
| Runtime directories | | |
| Configuration | | |

## How it attaches

- Core processes extended, and through which hooks (`.hooks.pc`, `.u.hooks.*`,
  `.rdb.hooks.*` / `-role`, `.hdb.hooks.*` / `.hdb.capabilities`, `.kxgw.addTier` /
  `.kxgw.dispatch`, `.catalog.addTier` / `.catalog.validators`).
- Processes launched, in order relative to the core.
- Settings (`.comp.defaults` in `component.q`).

```bash
./core/scripts/startup.sh -e .env -c <name>
```

## Mechanics

How it works, in enough depth to operate and debug it.

## Composed with

What changes when this component is combined with each other component (or "no
interaction").

## Trade-offs

Benefits, costs, failure modes, and when to pick it.

## Testing

```bash
python3 components/<name>/tests/run_e2e.py
```

What the suite covers and what it needs (core + declared dependencies only).

## Diagram

![<name>](../../arch/<name>.drawio.png)

Generated from `arch/fragment.drawio` by `arch/compose.sh -c <name>` (see `arch/compose.py` for the fragment format).
