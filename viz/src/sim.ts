// The simulation engine: synthetic rows moving through a stack that is not running. No DOM; the page steps it.
//
// What moves where comes from the graph alone, never from a role's name:
//
//   channels   a need edge carries rows the way its flow says: pull from the provider to the needer, push from the
//              needer to the provider, both ways for both, nothing for register. Needs of an exposed instance
//              (expose is not `internal`) are queries, not data: pulses run along them, out and back.
//   feeds      an instance rows leave and none arrive at. It emits the tables the catalog says ride the tickerplant
//              and the batch tables (simdata.carried), sent along its outgoing channels.
//   hubs       an instance rows arrive at through a push (it is the provider of a push or both channel). It journals
//              what arrives in the directories it writes (a log) and relays it along its channels to its needers.
//   holders    an instance rows reach as a needer that writes a directory or is queried by an exposed instance. It
//              holds the streaming tables in memory and writes the batch tables through to its directory. A
//              staging table (empty placement) is consumed by whoever receives it over a both channel, which sends
//              its derived table (energyRaw -> energy) back along that channel.
//   writedown  a holder drains into the directories it writes. When it writes more than one and some readers of one
//              read another too (an overlay: the IDB's directory is read by those that also read the HDB's), the
//              overlay is the flush target and the other is the end-of-day target; a push channel to a reader of
//              the overlay carries the flushed rows. With no overlay, a flush and end of day both drain to what it
//              writes. A clock of whole days: end of day drains what is held, folds each overlay into the day's
//              partition and starts the next day.
//
// A run is deterministic: a seeded generator, a fixed tick. step() takes any span of simulated seconds.

import type { Graph } from './model';
import type { Flow } from './types';
import { carried, derivedOf, deriveRow, hms, rng, rowFor, type Row, type RowCtx, type SchemaTable, type Schemas } from './simdata';

export const DAY_LEN = 120;           // a simulated day, in simulated seconds
export const TICK = 0.5;
export const ROWS_PER_SEC = 6;        // what a feed emits, in all its tables
export const FLUSH_EVERY = 30;        // an overlay writer flushes this often
export const QUERY_EVERY = 3;         // one query pulse (round-robin along the exposed instances' needs)
export const TRANSIT = { rows: 1, write: 0.5, query: 0.8 };
export const SPEEDS = [1, 3, 10] as const;
const START_DATE = Date.UTC(2026, 0, 5);
const RECENT_HELD = 6, RECENT_PART = 3, LOG_MAX = 30;

export type PacketKind = 'rows' | 'flush' | 'write' | 'query' | 'reply';
/** Something in flight: along a need edge (`edge`), or from an instance to a directory it writes (`dir`). */
export interface Packet {
  id: number;
  kind: PacketKind;
  edge?: string;       // the need edge's id
  dir?: string;        // the directory's id (a write)
  from: string;        // instance; for a need edge, the end it leaves
  to: string;          // instance, or the directory's id
  table?: string;
  rows: number;
  t0: number;
  t1: number;
}

interface Channel { edge: string; from: string; to: string; flow: Flow; toIsProvider: boolean; }
interface Mem { count: number; recent: Row[]; }
interface Pending extends Packet { ch?: Channel; payload?: Row[]; seen?: string[]; }
interface Node {
  name: string; role: string; exposed: boolean;
  in: number; out: number; queries: number;
  held: Map<string, Mem>;
}
interface DirState {
  id: string; title: string; kind: 'log' | 'partitioned';
  parts: Map<string, Map<string, Mem>>;
  log: { seq: number; table: string; row: Row }[];
  seq: number;
}

export interface NodeSnap { name: string; role: string; in: number; out: number; queries: number; heldRows: number; held: { table: string; rows: number; recent: Row[] }[]; }
export interface PartSnap { date: string; today: boolean; rows: number; tables: { table: string; rows: number; recent: Row[] }[]; }
export interface DirSnap { id: string; title: string; kind: 'log' | 'partitioned'; rows: number; parts: PartSnap[]; log: { seq: number; table: string; row: Row }[]; }
export interface Snap {
  t: number; day: number; date: string; clock: string;
  emitted: number; flushes: number; endOfDays: number; queries: number;
  nodes: NodeSnap[]; dirs: DirSnap[];
}

const dateOf = (day: number) => new Date(START_DATE + day * 86400000).toISOString().slice(0, 10);

export class Simulation {
  readonly graph: Graph;
  readonly schemas: Schemas;
  readonly seed: number;

  // structure, read once from the graph
  private channels: Channel[] = [];
  private queryPairs: { edge: string; needer: string; provider: string }[] = [];
  private nodeOrder: string[];
  private writesOf = new Map<string, string[]>();     // instance -> directory ids it writes
  private overlays = new Map<string, string[]>();     // instance -> the written directories that are overlays
  private hubs = new Set<string>();
  private holders = new Set<string>();
  private feeds: string[] = [];
  private dirTitle = new Map<string, string>();
  private readersOf = new Map<string, string[]>();
  private readsOf = new Map<string, string[]>();

  // state
  private nodes = new Map<string, Node>();
  private dirs = new Map<string, DirState>();
  private pending: Pending[] = [];
  private acc = 0;
  private nextId = 1;
  private nextQuery = 0;
  private qi = 0;
  private nextFlush = FLUSH_EVERY;
  private ctx!: RowCtx;
  private feedAcc = new Map<string, number>();
  t = 0;
  day = 0;
  emitted = 0;
  flushes = 0;
  endOfDays = 0;
  queries = 0;

  constructor(graph: Graph, schemas: Schemas, seed = 1) {
    this.graph = graph; this.schemas = schemas; this.seed = seed;
    this.nodeOrder = graph.instances.map(n => n.name);
    this.structure();
    this.reset();
  }

  private structure() {
    const g = this.graph;
    const exposed = new Set(g.instances.filter(n => n.inst.expose !== 'internal').map(n => n.name));
    const seen = new Set<string>();
    const chan = (edge: string, from: string, to: string, flow: Flow, toIsProvider: boolean) => {
      const k = `${edge}|${from}|${to}|${flow}`;
      if (seen.has(k)) return; seen.add(k);
      this.channels.push({ edge, from, to, flow, toIsProvider });
    };
    for (const e of g.needEdges) for (const n of e.needs) {
      if (exposed.has(n.needer)) {
        if (!this.queryPairs.some(q => q.edge === e.id && q.needer === n.needer && q.provider === n.provider))
          this.queryPairs.push({ edge: e.id, needer: n.needer, provider: n.provider });
        continue;
      }
      if (n.flow === 'pull' || n.flow === 'both') chan(e.id, n.provider, n.needer, n.flow, false);
      if (n.flow === 'push' || n.flow === 'both') chan(e.id, n.needer, n.provider, n.flow, true);
    }
    for (const d of g.dirs) {
      this.dirTitle.set(d.id, d.settings[0]);
      this.readersOf.set(d.id, d.readers);
    }
    for (const n of g.instances) {
      const w = g.dirs.filter(d => d.writers.includes(n.name)).map(d => d.id);
      this.writesOf.set(n.name, w);
      this.readsOf.set(n.name, g.dirs.filter(d => d.readers.includes(n.name) || d.writers.includes(n.name)).map(d => d.id));
      // an overlay: a directory with readers, all of which also read another directory this writer writes
      const rd = (id: string) => new Set(g.dirs.find(d => d.id === id)!.readers);
      this.overlays.set(n.name, w.filter(id => {
        const a = rd(id);
        return a.size > 0 && w.some(o => o !== id && a.size < rd(o).size && [...a].every(x => rd(o).has(x)));
      }));
    }
    const inbound = (n: string) => this.channels.filter(c => c.to === n);
    const queried = new Set(this.queryPairs.map(q => q.provider));
    for (const n of this.nodeOrder) {
      if (inbound(n).some(c => c.toIsProvider)) this.hubs.add(n);
      if (inbound(n).some(c => !c.toIsProvider) && ((this.writesOf.get(n)!.length > 0) || queried.has(n))) this.holders.add(n);
      if (inbound(n).length === 0 && this.channels.some(c => c.from === n)) this.feeds.push(n);
    }
  }

  reset() {
    this.t = 0; this.day = 0; this.emitted = this.flushes = this.endOfDays = this.queries = 0;
    this.acc = 0; this.nextId = 1; this.nextQuery = QUERY_EVERY; this.qi = 0; this.nextFlush = FLUSH_EVERY;
    this.pending = []; this.feedAcc = new Map();
    this.nodes = new Map(this.graph.instances.map(n => [n.name, { name: n.name, role: n.role, exposed: n.inst.expose !== 'internal', in: 0, out: 0, queries: 0, held: new Map() }]));
    const logs = new Set<string>();
    for (const h of this.hubs) for (const d of this.writesOf.get(h)!) logs.add(d);
    this.dirs = new Map(this.graph.dirs.map(d => [d.id, { id: d.id, title: d.settings[0], kind: logs.has(d.id) ? 'log' : 'partitioned', parts: new Map(), log: [], seq: 0 }]));
    this.ctx = { next: rng(this.seed), date: dateOf(0), tod: 0, ids: new Map() };
  }

  // ---- stepping ------------------------------------------------------------------------------------------------

  /** Advance `dt` simulated seconds. */
  step(dt: number) {
    this.acc += dt;
    while (this.acc >= TICK - 1e-9) { this.acc -= TICK; this.tick(); }
  }

  /** The time the page draws at: the last tick plus the part of the next one already stepped. */
  get now() { return this.t + this.acc; }

  private tick() {
    this.t = Math.round((this.t + TICK) * 1e6) / 1e6;
    this.ctx.date = dateOf(this.day);
    this.ctx.tod = (this.t - this.day * DAY_LEN) / DAY_LEN * 86400;
    const due = this.pending.filter(p => p.t1 <= this.t + 1e-9).sort((a, b) => a.t1 - b.t1 || a.id - b.id);
    this.pending = this.pending.filter(p => p.t1 > this.t + 1e-9);
    for (const p of due) this.arrive(p);
    for (const f of this.feeds) this.emit(f);
    if (this.t + 1e-9 >= this.nextFlush) { this.nextFlush += FLUSH_EVERY; this.flush(false); }
    if (this.t + 1e-9 >= this.nextQuery) { this.nextQuery += QUERY_EVERY; this.query(); }
    if (this.t + 1e-9 >= (this.day + 1) * DAY_LEN) this.endOfDay();
  }

  // ---- feeds and channels --------------------------------------------------------------------------------------

  private carries(t: SchemaTable, c: Channel): boolean {
    if (c.flow === 'pull') return !t.staging;
    if (c.flow === 'push') return true;
    return c.toIsProvider ? true : t.staging;
  }

  private send(c: Channel, t: SchemaTable, rows: Row[], seen: string[], kind: PacketKind = 'rows') {
    if (!rows.length) return;
    this.nodes.get(c.from)!.out += rows.length;
    this.pending.push({ id: this.nextId++, kind, edge: c.edge, from: c.from, to: c.to, table: t.name, rows: rows.length,
      t0: this.t, t1: this.t + TRANSIT.rows, ch: c, payload: rows, seen });
  }

  private emit(feed: string) {
    const tabs = carried(this.schemas);
    const total = tabs.reduce((s, x) => s + x.weight, 0);
    if (!total) return;
    const base = this.ctx.tod; let i = 0;
    for (const { table, weight } of tabs) {
      const key = `${feed}|${table.name}`;
      const a = (this.feedAcc.get(key) ?? 0) + ROWS_PER_SEC * TICK * weight / total;
      const n = Math.floor(a); this.feedAcc.set(key, a - n);
      if (!n) continue;
      const rows: Row[] = [];
      for (let k = 0; k < n; k++) { this.ctx.tod = base + 0.001 * i++; rows.push(rowFor(table, this.ctx)); }
      this.emitted += n;
      for (const c of this.channels) if (c.from === feed && this.carries(table, c)) this.send(c, table, rows, [feed]);
    }
  }

  private arrive(p: Pending) {
    const node = this.nodes.get(p.to);
    if (p.kind === 'query') {
      if (!node) return;
      node.queries++; this.queries++;
      const give = Math.min(25, this.available(p.to));
      node.out += give;
      this.pending.push({ id: this.nextId++, kind: 'reply', edge: p.edge, from: p.to, to: p.from, rows: give, t0: this.t, t1: this.t + TRANSIT.query });
      return;
    }
    if (p.kind === 'reply' || p.kind === 'flush') { if (node) node.in += p.rows; return; }
    if (p.kind === 'write' || !node || !p.ch || !p.payload) return;
    const t = this.schemas.tables.find(x => x.name === p.table);
    if (!t) return;
    const rows = p.payload, seen = [...(p.seen ?? []), p.to];
    node.in += rows.length;
    if (p.ch.toIsProvider) {                       // a hub: journal what arrives, relay it to its needers
      for (const d of this.writesOf.get(p.to)!) if (this.dirs.get(d)!.kind === 'log') this.journal(p.to, d, t, rows);
      for (const c of this.channels) if (c.from === p.to && !c.toIsProvider && !seen.includes(c.to) && this.carries(t, c)) this.send(c, t, rows, seen);
      return;
    }
    if (t.staging) {                               // consumed here, and its derived table goes back where it came from
      const d = derivedOf(t, this.schemas);
      const back = this.channels.find(c => c.from === p.to && c.to === p.from && c.toIsProvider);
      if (d && back) this.send(back, d, rows.map(r => deriveRow(r, d, this.ctx)), [p.to]);
      return;
    }
    if (!this.holders.has(p.to)) return;
    if (t.streaming) this.hold(node, t, rows);
    else if (this.writesOf.get(p.to)!.length) this.writeThrough(p.to, t, rows);
  }

  private hold(n: Node, t: SchemaTable, rows: Row[]) {
    const m = n.held.get(t.name) ?? { count: 0, recent: [] };
    m.count += rows.length; m.recent = [...m.recent, ...rows].slice(-RECENT_HELD);
    n.held.set(t.name, m);
  }

  private part(dir: DirState, date: string) {
    let p = dir.parts.get(date);
    if (!p) { p = new Map(); dir.parts.set(date, p); }
    return p;
  }
  private put(dir: DirState, date: string, t: string, count: number, recent: Row[]) {
    const p = this.part(dir, date), m = p.get(t) ?? { count: 0, recent: [] };
    m.count += count; m.recent = [...m.recent, ...recent].slice(-RECENT_PART);
    p.set(t, m);
  }
  private writePacket(from: string, dir: string, table: string, rows: number) {
    this.pending.push({ id: this.nextId++, kind: 'write', dir, from, to: dir, table, rows, t0: this.t, t1: this.t + TRANSIT.write });
  }

  private journal(by: string, dirId: string, t: SchemaTable, rows: Row[]) {
    const d = this.dirs.get(dirId)!;
    this.put(d, this.ctx.date, t.name, rows.length, rows);
    for (const r of rows) d.log.push({ seq: ++d.seq, table: t.name, row: r });
    if (d.log.length > LOG_MAX) d.log = d.log.slice(-LOG_MAX);
    this.nodes.get(by)!.out += rows.length;
    this.writePacket(by, dirId, t.name, rows.length);
  }

  private writeThrough(by: string, t: SchemaTable, rows: Row[]) {
    const w = this.writesOf.get(by)!, ov = this.overlays.get(by)!;
    const target = w.find(x => !ov.includes(x)) ?? w[0];
    this.put(this.dirs.get(target)!, this.ctx.date, t.name, rows.length, rows);
    this.nodes.get(by)!.out += rows.length;
    this.writePacket(by, target, t.name, rows.length);
  }

  // ---- write down ----------------------------------------------------------------------------------------------

  private heldRows(n: Node) { let s = 0; for (const m of n.held.values()) s += m.count; return s; }

  /** Empty what `name` holds into `targets` (today's partition), and say so along the way. */
  private drain(name: string, targets: string[], date = this.ctx.date) {
    const n = this.nodes.get(name)!;
    let moved = 0;
    for (const [table, m] of n.held) {
      for (const id of targets) { this.put(this.dirs.get(id)!, date, table, m.count, m.recent); this.writePacket(name, id, table, m.count); }
      moved += m.count;
    }
    n.held.clear();
    n.out += moved * targets.length;
    return moved;
  }

  /** The periodic flush (`all` false: only writers with an overlay) or write down now (`all`: every holder). */
  private flush(all: boolean) {
    for (const name of this.nodeOrder) {
      if (!this.holders.has(name)) continue;
      const w = this.writesOf.get(name)!, ov = this.overlays.get(name)!;
      if (!w.length || (!all && !ov.length)) continue;
      const moved = this.drain(name, ov.length ? ov : w);
      if (!moved) continue;
      this.flushes++;
      if (ov.length) {                              // the rows go to the readers of the overlay by a push channel, too
        const readers = new Set(ov.flatMap(id => this.readersOf.get(id) ?? []));
        for (const c of this.channels) if (c.from === name && c.toIsProvider && c.flow === 'push' && readers.has(c.to)) {
          this.nodes.get(name)!.out += moved;
          this.pending.push({ id: this.nextId++, kind: 'flush', edge: c.edge, from: c.from, to: c.to, rows: moved, t0: this.t, t1: this.t + TRANSIT.rows });
        }
      }
    }
  }

  /** Write down now: drain every holder that writes a directory (to its overlay when it has one). */
  writeDownNow() { this.flush(true); }

  private endOfDay() {
    const date = dateOf(this.day);
    for (const name of this.nodeOrder) {
      if (!this.holders.has(name)) continue;
      const w = this.writesOf.get(name)!, ov = this.overlays.get(name)!;
      if (!w.length) continue;
      const final = w.filter(x => !ov.includes(x));
      const end = final[0] ?? w[0];
      this.drain(name, [end], date);
      for (const id of ov) {                        // fold the overlay into the day's partition, then empty it
        const o = this.dirs.get(id)!;
        for (const p of o.parts.values()) for (const [table, m] of p) this.put(this.dirs.get(end)!, date, table, m.count, m.recent);
        o.parts.clear();
      }
    }
    for (const d of this.dirs.values()) if (d.kind === 'log') d.log = [];
    this.endOfDays++; this.day++;
    this.ctx.date = dateOf(this.day);
  }

  // ---- queries -------------------------------------------------------------------------------------------------

  private available(name: string) {
    let s = this.heldRows(this.nodes.get(name)!);
    for (const id of this.readsOf.get(name) ?? []) for (const p of this.dirs.get(id)!.parts.values()) for (const m of p.values()) s += m.count;
    return s;
  }

  private query() {
    if (!this.queryPairs.length) return;
    const q = this.queryPairs[this.qi++ % this.queryPairs.length];
    this.pending.push({ id: this.nextId++, kind: 'query', edge: q.edge, from: q.needer, to: q.provider, rows: 0, t0: this.t, t1: this.t + TRANSIT.query });
  }

  // ---- reading -------------------------------------------------------------------------------------------------

  /** What is in flight at `now` (a packet shows from its start to its arrival). */
  inflight(): Packet[] { return this.pending.filter(p => p.t0 <= this.now && p.t1 > this.now); }

  isFeed(name: string) { return this.feeds.includes(name); }
  holds(name: string) { return this.holders.has(name); }

  snapshot(): Snap {
    const date = dateOf(this.day);
    const tab = (m: Map<string, Mem>) => [...m].map(([table, x]) => ({ table, rows: x.count, recent: x.recent }));
    return {
      t: this.t, day: this.day, date, clock: hms((this.now - this.day * DAY_LEN) / DAY_LEN * 86400, false),
      emitted: this.emitted, flushes: this.flushes, endOfDays: this.endOfDays, queries: this.queries,
      nodes: this.nodeOrder.map(name => {
        const n = this.nodes.get(name)!;
        return { name, role: n.role, in: n.in, out: n.out, queries: n.queries, heldRows: this.heldRows(n), held: tab(n.held) };
      }),
      dirs: [...this.dirs.values()].map(d => {
        const dates = [...new Set([...d.parts.keys(), date])].sort();
        const parts = dates.map(dt => {
          const t = tab(d.parts.get(dt) ?? new Map());
          return { date: dt, today: dt === date, rows: t.reduce((s, x) => s + x.rows, 0), tables: t };
        });
        return { id: d.id, title: d.title, kind: d.kind, rows: parts.reduce((s, p) => s + p.rows, 0), parts, log: d.log };
      }),
    };
  }
}
