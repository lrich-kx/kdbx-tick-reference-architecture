import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { buildGraph } from '../src/model';
import { DAY_LEN, FLUSH_EVERY, TICK, Simulation, type Snap } from '../src/sim';
import { genericSchemas, parseSchemas, type Schemas } from '../src/simdata';
import type { StackJson } from '../src/types';

const file = (s: string, f: string) => new URL(`../public/stacks/${s}/${f}`, import.meta.url);
const load = (s: string): StackJson => JSON.parse(readFileSync(file(s, 'stack.json'), 'utf8'));
const schemasOf = (s: string): Schemas => parseSchemas(JSON.parse(readFileSync(file(s, 'schemas.json'), 'utf8')))!;
const sim = (s: string, stack: StackJson = load(s), schemas: Schemas = schemasOf(s)) => new Simulation(buildGraph(stack), schemas);

const node = (s: Snap, n: string) => s.nodes.find(x => x.name === n)!;
const dir = (s: Snap, setting: string) => s.dirs.find(d => d.title === setting)!;
const today = (s: Snap, setting: string) => dir(s, setting).parts.find(p => p.today)!;
const tables = (s: Snap, setting: string) => Object.fromEntries(today(s, setting).tables.map(t => [t.table, t.rows]));

describe('core', () => {
  it('appends to the TP log, fills the RDB, leaves the HDB alone and answers the gateway', () => {
    const s = sim('core');
    s.step(20);
    const a = s.snapshot();
    expect(a.emitted).toBeGreaterThan(50);
    expect(dir(a, 'TPLOG_DIR').kind).toBe('log');
    expect(dir(a, 'TPLOG_DIR').rows).toBeGreaterThan(50);
    expect(dir(a, 'TPLOG_DIR').log.length).toBeGreaterThan(0);
    expect(node(a, 'RDB').heldRows).toBeGreaterThan(20);
    expect(node(a, 'HDB').in).toBe(0);                      // it only registers with the tickerplant
    expect(dir(a, 'HDB_DIR').rows).toBe(0);                 // nothing is written until the RDB drains
    expect(node(a, 'GW').in).toBeGreaterThan(0);            // replies
    expect(node(a, 'RDB').queries + node(a, 'HDB').queries).toBeGreaterThan(0);
  });

  it('holds only what the catalog streams, and gets energy from the RTE, not from the feed', () => {
    const s = sim('core');
    s.step(40);
    const a = s.snapshot();
    const held = node(a, 'RDB').held.map(h => h.table).sort();
    expect(held).toEqual(['energy', 'weather', 'weatherHeatIndex']);                 // never the staging table
    const log = new Set(dir(a, 'TPLOG_DIR').parts.flatMap(p => p.tables.map(t => t.table)));
    expect(log.has('energyRaw')).toBe(true);
    expect(log.has('energy')).toBe(true);                                            // journalled when the RTE sent it back
    expect(node(a, 'RTE').in).toBeGreaterThan(0);
    expect(node(a, 'RTE').heldRows).toBe(0);
  });

  it('write down now drains the RDB into today\'s HDB partition', () => {
    const s = sim('core');
    s.step(20);
    const before = s.snapshot();
    const held = node(before, 'RDB').heldRows;
    expect(held).toBeGreaterThan(0);
    s.writeDownNow();
    const after = s.snapshot();
    expect(node(after, 'RDB').heldRows).toBe(0);
    expect(today(after, 'HDB_DIR').rows).toBe(held);
    expect(today(after, 'HDB_DIR').today).toBe(true);
    expect(after.flushes).toBe(1);
  });
});

describe('iw', () => {
  it('flushes the RDB to the IDB on a timer, holds the rest, and the IDB gets the flush by its push edge', () => {
    const s = sim('iw');
    s.step(FLUSH_EVERY - 5);
    expect(dir(s.snapshot(), 'IDB_DIR').rows).toBe(0);
    s.step(10);
    const a = s.snapshot();
    expect(dir(a, 'IDB_DIR').rows).toBeGreaterThan(0);
    expect(dir(a, 'HDB_DIR').rows).toBe(0);                  // the HDB only gets the end of day
    expect(node(a, 'IDB').in).toBeGreaterThan(0);
    expect(node(a, 'CHAINED_RDB').heldRows).toBeGreaterThan(0);
    expect(a.flushes).toBeGreaterThan(0);
  });

  it('write down now flushes to the IDB, not the HDB', () => {
    const s = sim('iw');
    s.step(20);
    const held = node(s.snapshot(), 'RDB').heldRows;
    expect(held).toBeGreaterThan(0);
    s.writeDownNow();
    const a = s.snapshot();
    expect(node(a, 'RDB').heldRows).toBe(0);
    expect(today(a, 'IDB_DIR').rows).toBe(held);
    expect(dir(a, 'HDB_DIR').rows).toBe(0);
  });

  it('folds the IDB into the HDB at end of day and starts the next day', () => {
    const s = sim('iw');
    s.step(20); s.writeDownNow();
    const idb = dir(s.snapshot(), 'IDB_DIR').rows;
    s.step(DAY_LEN - 20 + TICK);
    const a = s.snapshot();
    expect(a.day).toBe(1);
    expect(a.endOfDays).toBe(1);
    const d0 = dir(a, 'HDB_DIR').parts.find(p => p.date === '2026-01-05')!;
    expect(d0.today).toBe(false);
    expect(d0.rows).toBeGreaterThan(idb);                    // the overlay plus what the RDB still held
    expect(today(a, 'HDB_DIR').date).toBe('2026-01-06');
    expect(dir(a, 'IDB_DIR').parts.find(p => p.date === '2026-01-05')).toBeUndefined();
    expect(dir(a, 'TPLOG_DIR').log.length).toBeLessThan(10);   // a new log file
  });
});

describe('flows, not roles', () => {
  const opaque = (s: StackJson) => {
    const map = new Map(s.instances.map((i, k) => [i.name, `n${k}`]));
    const m = (x: string) => map.get(x) ?? x;
    const r: StackJson = JSON.parse(JSON.stringify(s));
    r.instances.forEach((i, k) => { i.name = m(i.name); i.role = `r${k}`; i.svc = undefined; });
    for (const c of r.capabilities) {
      c.providers = c.providers.map(m);
      c.neededBy = c.neededBy.map(x => { const [n, f] = x.split(' '); return `${m(n)} ${f}`; });
    }
    return { stack: r, map };
  };
  const strip = (s: Snap, map?: Map<string, string>) => ({
    ...s,
    nodes: s.nodes.map(n => ({ in: n.in, out: n.out, q: n.queries, held: n.heldRows, byTable: n.held.map(h => [h.table, h.rows]), name: map?.get(n.name) ?? n.name })).sort((a, b) => a.name.localeCompare(b.name)).map(({ name: _n, ...x }) => x),
    dirs: s.dirs.map(d => ({ ...d, parts: d.parts.map(p => ({ ...p, tables: p.tables.map(t => [t.table, t.rows]) })), log: d.log.length })),
  });

  for (const name of ['core', 'iw', 'qs2', 'dm']) {
    it(`${name} animates the same with every instance and role renamed`, () => {
      const { stack, map } = opaque(load(name));
      const a = sim(name), b = sim(name, stack);
      a.step(DAY_LEN + 40); b.step(DAY_LEN + 40);
      a.writeDownNow(); b.writeDownNow();
      const x = strip(a.snapshot(), map), y = strip(b.snapshot());
      expect(y.nodes.length).toBe(x.nodes.length);
      // the nodes in name order differ after renaming; compare as multisets of counters
      const key = (n: object) => JSON.stringify(n);
      expect(y.nodes.map(key).sort()).toEqual(x.nodes.map(key).sort());
      expect(y.dirs).toEqual(x.dirs);
      expect(y.emitted).toBe(x.emitted);
    });
  }

  it('moves nothing along register edges', () => {
    for (const name of ['core', 'iw', 'qs2', 'dm']) {
      const g = buildGraph(load(name));
      const only = new Set(g.needEdges.filter(e => e.dataTo.length === 0).map(e => e.id));
      expect(only.size).toBeGreaterThan(0);
      const s = new Simulation(g, schemasOf(name));
      const seen = new Set<string>();
      for (let k = 0; k < 2 * (DAY_LEN + 10); k++) { s.step(TICK); for (const p of s.inflight()) if (p.edge) seen.add(p.edge); }
      s.writeDownNow();
      for (const e of only) expect(seen.has(e)).toBe(false);
      expect(seen.size).toBeGreaterThan(0);
    }
  });
});

describe('rows follow the schemas', () => {
  it('every row of the TP log has its table\'s columns', () => {
    const sc = schemasOf('core');
    const a = (() => { const s = sim('core'); s.step(60); return s.snapshot(); })();
    const log = dir(a, 'TPLOG_DIR').log;
    expect(log.length).toBeGreaterThan(5);
    for (const rec of log) {
      const t = sc.tables.find(x => x.name === rec.table)!;
      expect(Object.keys(rec.row)).toEqual(t.columns.map(c => c.name));
    }
  });

  it('dm moves documents and embeddings, written straight to the HDB, beside its sample tables', () => {
    const s = sim('dm');
    s.step(60);
    const a = s.snapshot();
    const hdb = tables(a, 'HDB_DIR');
    expect(hdb.content).toBeGreaterThan(0);
    expect(hdb.vectors).toBeGreaterThan(0);
    const vec = today(a, 'HDB_DIR').tables.find(t => t.table === 'vectors')!.recent[0];
    expect(Array.isArray(vec.denseVector)).toBe(true);
    expect(typeof today(a, 'HDB_DIR').tables.find(t => t.table === 'content')!.recent[0].content).toBe('string');
    expect(node(a, 'RDB').held.map(h => h.table)).not.toContain('content');       // never streamed
    expect(dir(a, 'TPLOG_DIR').parts.some(p => p.tables.some(t => t.table === 'content'))).toBe(true);
    expect(dir(a, 'TPLOG_DIR').parts.some(p => p.tables.some(t => t.table === 'energyRaw'))).toBe(true);
  });

  it('core does not move documents', () => {
    const s = sim('core'); s.step(60);
    const names = s.snapshot().dirs.flatMap(d => d.parts.flatMap(p => p.tables.map(t => t.table)));
    expect(names).not.toContain('content');
  });

  it('follows whatever schemas it is given', () => {
    const custom: Schemas = {
      tiers: ['rdb', 'hdb'],
      tables: [{ name: 'orders', file: '', tiers: ['rdb', 'hdb'], streaming: true, partitioned: true, staging: false, cataloged: true,
        columns: [{ name: 'time', type: 'timespan' }, { name: 'sym', type: 'symbol' }, { name: 'qty', type: 'long' }] }],
    };
    const s = sim('core', load('core'), custom);
    s.step(30);
    const a = s.snapshot();
    expect(node(a, 'RDB').held.map(h => h.table)).toEqual(['orders']);
    expect(Object.keys(dir(a, 'TPLOG_DIR').log[0].row)).toEqual(['time', 'sym', 'qty']);
  });

  it('runs on a generic table when a stack has no schemas.json', () => {
    const s = sim('core', load('core'), genericSchemas());
    s.step(30);
    expect(node(s.snapshot(), 'RDB').held.map(h => h.table)).toEqual(['events']);
  });
});

describe('the clock', () => {
  it('is deterministic and indifferent to how the span is cut', () => {
    const a = sim('iw'), b = sim('iw'), c = sim('iw');
    a.step(100);
    for (let k = 0; k < 400; k++) b.step(0.25);
    c.step(37); c.step(63);
    expect(JSON.stringify(b.snapshot())).toBe(JSON.stringify(a.snapshot()));
    expect(JSON.stringify(c.snapshot())).toBe(JSON.stringify(a.snapshot()));
  });

  it('resets to the start', () => {
    const s = sim('iw');
    const fresh = JSON.stringify(s.snapshot());
    s.step(150); s.writeDownNow();
    s.reset();
    expect(JSON.stringify(s.snapshot())).toBe(fresh);
    s.step(150);
    const again = sim('iw'); again.step(150);
    expect(JSON.stringify(s.snapshot())).toBe(JSON.stringify(again.snapshot()));
  });

  it('has packets in flight along need edges and to directories while it runs', () => {
    const s = sim('iw');
    s.step(10);
    const kinds = new Set<string>();
    for (let k = 0; k < 40; k++) { s.step(TICK); for (const p of s.inflight()) kinds.add(p.kind); }
    expect(kinds.has('rows')).toBe(true);
    expect(kinds.has('write')).toBe(true);
    expect(kinds.has('query') || kinds.has('reply')).toBe(true);
  });
});
