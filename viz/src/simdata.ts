// The simulation's rows: what a stack's tables are and how a synthetic row of one is made. No DOM.
//
// A stack's tables come from schemas.json (viz/scripts/schemas.q: SCHEMA_DIR's tables with the deployment catalog's
// placement). A column's value follows its q type; a general-list column (`any`) has no type to follow, so its name
// decides (a vector, a token bag, a chunk of text, an id). Everything is drawn from a seeded generator, so a run is
// the same every time.

export interface SchemaColumn { name: string; type: string; }
export interface SchemaTable {
  name: string;
  file: string;
  columns: SchemaColumn[];
  tiers: string[];
  streaming: boolean;      // the RDB subscribes to it and holds it in memory
  partitioned: boolean;    // written as date partitions
  staging: boolean;        // an empty placement: rides the tickerplant only, consumed by the real-time engine
  cataloged: boolean;
}
export interface Schemas { tiers: string[]; tables: SchemaTable[]; generic?: boolean; }

export type Cell = string | number | boolean | number[];
export type Row = Record<string, Cell>;

/** What a stack gets when it has no schemas.json (the documentation site's snapshots carry none): one made-up table. */
export function genericSchemas(): Schemas {
  return {
    generic: true, tiers: ['rdb', 'hdb'],
    tables: [{
      name: 'events', file: '', tiers: ['rdb', 'hdb'], streaming: true, partitioned: true, staging: false, cataloged: true,
      columns: [{ name: 'time', type: 'timespan' }, { name: 'sym', type: 'symbol' }, { name: 'value', type: 'float' }],
    }],
  };
}

export function parseSchemas(x: unknown): Schemas | null {
  const s = x as Schemas | null;
  return s && Array.isArray(s.tables) && s.tables.every(t => typeof t.name === 'string' && Array.isArray(t.columns)) ? s : null;
}

// ---- the generator ---------------------------------------------------------------------------------------------

/** mulberry32: small, seedable, the same sequence everywhere. */
export function rng(seed: number): () => number {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

export interface RowCtx {
  next: () => number;                 // uniform [0, 1)
  date: string;                       // YYYY-MM-DD
  tod: number;                        // seconds into the day
  ids: Map<string, number>;           // a counter per id column name
}

const pad = (n: number, w = 2) => String(Math.floor(n)).padStart(w, '0');
export const hms = (tod: number, ms = true) => {
  const s = Math.floor(tod), f = Math.floor((tod - s) * 1000);
  return `${pad(s / 3600)}:${pad((s % 3600) / 60)}:${pad(s % 60)}${ms ? `.${pad(f, 3)}` : ''}`;
};

const SYMS = ['BLOWER78', 'BLOWER79', 'STN-NYC', 'STN-LON'];
const KINDS = ['pdf', 'html', 'text'];
const SENTENCES = [
  'Total energy supply fell for the third year running.',
  'Gas remained the largest single source of electricity.',
  'Wind generation set a new monthly record in the winter quarter.',
  'Demand peaked at the start of the evening in all regions.',
  'Imports covered a larger share of supply than a year earlier.',
  'Industrial use accounted for a quarter of final consumption.',
];
// a float column's range by a word in its name (the sample tables' columns); anything else is 0..100
const RANGES: [RegExp, number, number][] = [
  [/temp/i, -5, 32], [/humid/i, 20, 95], [/precip/i, 0, 12], [/wind/i, 0, 25], [/heat/i, -8, 40], [/consum/i, 80, 480],
  [/price|px/i, 90, 110], [/size|qty|vol/i, 1, 500],
];

function pick<T>(next: () => number, xs: T[]): T { return xs[Math.min(xs.length - 1, Math.floor(next() * xs.length))]; }
const round = (x: number, d = 2) => Math.round(x * 10 ** d) / 10 ** d;
const idOf = (c: RowCtx, key: string) => { const n = (c.ids.get(key) ?? 0) + 1; c.ids.set(key, n); return n; };

/** A cell of a column. A general list has no type to follow, so its name decides. */
export function cellFor(col: SchemaColumn, c: RowCtx): Cell {
  const name = col.name, lower = name.toLowerCase();
  switch (col.type) {
    case 'timespan': case 'time': return hms(c.tod);
    case 'timestamp': return `${c.date}D${hms(c.tod)}`;
    case 'datetime': return `${c.date}T${hms(c.tod)}`;
    case 'date': return c.date;
    case 'month': return c.date.slice(0, 7);
    case 'minute': return hms(c.tod, false).slice(0, 5);
    case 'second': return hms(c.tod, false);
    case 'symbol':
      if (lower === 'sym') return pick(c.next, SYMS);
      if (/model/.test(lower)) return 'minilm-l6';
      if (/type/.test(lower)) return pick(c.next, KINDS);
      return pick(c.next, ['alpha', 'beta', 'gamma']);
    case 'float': case 'real': {
      const r = RANGES.find(([re]) => re.test(name));
      const [lo, hi] = r ? [r[1], r[2]] : [0, 100];
      return round(lo + c.next() * (hi - lo));
    }
    case 'long': case 'int': case 'short':
      return /page/.test(lower) ? 1 + Math.floor(c.next() * 40) : /id$/.test(lower) ? idOf(c, name) : Math.floor(c.next() * 1000);
    case 'boolean': return c.next() < 0.5;
    case 'byte': case 'char': return String.fromCharCode(97 + Math.floor(c.next() * 26));
    case 'guid': return `${pad(c.next() * 1e8, 8)}-0000-4000-8000-${pad(c.next() * 1e8, 12)}`;
    case 'string': return pick(c.next, SENTENCES);
    case 'any': return anyCell(name, lower, c);
    default:
      if (col.type.endsWith('[]')) return Array.from({ length: 4 }, () => round(c.next() * 2 - 1));
      return round(c.next() * 100);
  }
}

function anyCell(name: string, lower: string, c: RowCtx): Cell {
  if (/vector|embed/.test(lower)) return Array.from({ length: 6 }, () => round(c.next() * 2 - 1));      // a few of the dimensions
  if (/token/.test(lower)) return `{${[1, 2, 3].map(() => `${Math.floor(c.next() * 30000)}:${1 + Math.floor(c.next() * 4)}`).join(', ')}}`;
  if (/content|text|body/.test(lower)) return pick(c.next, SENTENCES);
  if (/uri|path|url/.test(lower)) return `file:///corpus/doc-${pad(c.next() * 40, 3)}.pdf`;
  if (/meta/.test(lower)) return '{"lang":"en"}';
  if (/id$/.test(lower)) return `${name.replace(/ID$/i, '').toLowerCase() || 'id'}-${pad(idOf(c, name), 4)}`;
  return pick(c.next, SENTENCES).split(' ')[0].toLowerCase();
}

export function rowFor(t: SchemaTable, c: RowCtx): Row {
  const r: Row = {};
  for (const col of t.columns) r[col.name] = cellFor(col, c);
  return r;
}

// ---- what a stack's tables do in the simulation ----------------------------------------------------------------

/** The table a staging table becomes in flight, by the catalog's convention (energyRaw -> energy), or null. */
export function derivedOf(t: SchemaTable, schemas: Schemas): SchemaTable | null {
  if (!t.staging || !/Raw$/.test(t.name)) return null;
  const d = schemas.tables.find(x => x.name === t.name.replace(/Raw$/, ''));
  return d && !d.staging ? d : null;
}

/** Row for a derived table: the columns it shares with its source row carry over, the others are drawn. */
export function deriveRow(from: Row, to: SchemaTable, c: RowCtx): Row {
  const r = rowFor(to, c);
  for (const col of to.columns) if (col.name in from) r[col.name] = from[col.name];
  return r;
}

/** The tables a feed emits, with a weight: what rides the tickerplant (streaming and staging tables) and what is loaded
 *  in batches (partitioned, never streamed: content and vectors), less the tables the real-time engine derives. Batch
 *  tables are slower. */
export function carried(schemas: Schemas): { table: SchemaTable; weight: number }[] {
  const names = new Set(schemas.tables.map(t => t.name));
  const derived = new Set(schemas.tables.filter(t => t.staging && derivedOf(t, schemas)).map(t => t.name.replace(/Raw$/, '')));
  return schemas.tables
    .filter(t => t.cataloged && !derived.has(t.name) && names.has(t.name))
    .flatMap(t => t.staging || t.streaming ? [{ table: t, weight: 4 }] : t.partitioned ? [{ table: t, weight: 1 }] : []);
}

/** A cell as the data panel shows it. */
export function show(c: Cell): string {
  if (Array.isArray(c)) return `[${c.slice(0, 3).join(', ')}, …]`;
  return String(c);
}
