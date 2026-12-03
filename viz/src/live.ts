// The live layer's logic, apart from the page so it can be tested: Prometheus text -> values, successive samples ->
// events and rates, and what a card and an edge show of them. liveui.ts holds the socket and the drawing.
//
// The bridge (viz/scripts/bridge.q) sends three messages:
//   hello   { runner, intervalMs, prefix, instances, tls, notes }                       once, after the token
//   units   { runner, target, error, units: { <instance>: { status, ok, detail } } }    when the report changes
//   sample  { t, instances: { <instance>: { state, detail, metrics } } }                every poll; metrics is the
//           instance's /metrics body ("" when it served none)

export type State = 'ready' | 'starting' | 'busy' | 'dead' | 'nometrics' | 'unreachable' | 'unknown';
export interface Hello { type: 'hello'; runner: string; intervalMs: number; prefix: string; instances: string[]; tls: boolean; notes: string[]; }
export interface UnitStatus { status: string; ok: boolean; detail: string; }
export interface UnitsMsg { type: 'units'; runner: string; target: string; error: string; units: Record<string, UnitStatus>; }
export interface SampleMsg { type: 'sample'; t: number; instances: Record<string, { state: State; detail: string; metrics: string }>; }
export type LiveMsg = Hello | UnitsMsg | SampleMsg;

/** One instance at one poll. `metrics` is null when it served none. */
export interface Sample { t: number; state: State; detail: string; metrics: Metrics | null; }
/** A metric's value by its key: the name without the prefix, then its labels other than the scrape's (proc, and what
 *  Prometheus adds), sorted: `rdb_rows{table="trade"}`. */
export type Metrics = Map<string, number>;

// labels that say where a series was scraped, not what it measures
const SCRAPE_LABELS = new Set(['proc', 'instance', 'job', 'namespace', 'pod', 'container', 'service', 'endpoint', 'node', 'prometheus']);

function parseLabels(s: string): [string, string][] {
  const out: [string, string][] = [];
  let i = 0;
  while (i < s.length) {
    const eq = s.indexOf('=', i);
    if (eq < 0 || s[eq + 1] !== '"') break;
    const k = s.slice(i, eq).trim();
    let j = eq + 2, v = '';
    for (; j < s.length && s[j] !== '"'; j++) {
      if (s[j] === '\\' && j + 1 < s.length) { j++; v += s[j] === 'n' ? '\n' : s[j]; } else v += s[j];
    }
    out.push([k, v]);
    i = j + 1;
    while (i < s.length && (s[i] === ',' || s[i] === ' ')) i++;
  }
  return out;
}

const num = (s: string) => (s === '+Inf' || s === 'Inf' ? Infinity : s === '-Inf' ? -Infinity : Number(s));

/** Prometheus text exposition -> values. Comment lines, blank lines, samples that do not parse and NaN are
 *  skipped; a trailing timestamp is ignored. */
export function parseProm(text: string, prefix = 'kdbx_tick_'): Metrics {
  const m: Metrics = new Map();
  for (const raw of text.split('\n')) {
    const line = raw.trim();
    if (!line || line[0] === '#') continue;
    const brace = line.indexOf('{');
    let name: string, labels: [string, string][] = [], rest: string;
    if (brace >= 0 && brace < (line.indexOf(' ') < 0 ? Infinity : line.indexOf(' '))) {
      const close = closing(line, brace);
      if (close < 0) continue;
      name = line.slice(0, brace);
      labels = parseLabels(line.slice(brace + 1, close));
      rest = line.slice(close + 1).trim();
    } else {
      const sp = line.search(/\s/);
      if (sp < 0) continue;
      name = line.slice(0, sp);
      rest = line.slice(sp).trim();
    }
    if (!/^[a-zA-Z_:][a-zA-Z0-9_:]*$/.test(name)) continue;
    const v = num(rest.split(/\s+/)[0] ?? '');
    if (Number.isNaN(v)) continue;
    if (prefix && name.startsWith(prefix)) name = name.slice(prefix.length);
    const keep = labels.filter(([k]) => !SCRAPE_LABELS.has(k)).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0));
    m.set(keep.length ? `${name}{${keep.map(([k, x]) => `${k}="${x.replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/\n/g, '\\n')}"`).join(',')}}` : name, v);
  }
  return m;
}

// the index of the } that closes the label set opened at `open`, skipping quoted values
function closing(line: string, open: number): number {
  let q = false;
  for (let i = open + 1; i < line.length; i++) {
    if (q) { if (line[i] === '\\') i++; else if (line[i] === '"') q = false; }
    else if (line[i] === '"') q = true;
    else if (line[i] === '}') return i;
  }
  return -1;
}

/** A labelled metric's values by one label: byLabel(m, 'rdb_rows', 'table') -> [['trade', 10], ...]. */
export function byLabel(m: Metrics, name: string, label: string): [string, number][] {
  const out: [string, number][] = [];
  const head = `${name}{`;
  for (const [k, v] of m) {
    if (!k.startsWith(head)) continue;
    const l = parseLabels(k.slice(head.length, -1)).find(([n]) => n === label);
    if (l) out.push([l[1], v]);
  }
  return out;
}

export const total = (m: Metrics, name: string, label: string) => byLabel(m, name, label).reduce((a, [, v]) => a + v, 0);

/** Whether two samples are of one run of the process: counters and gauges compare only then. */
const sameRun = (a: Metrics, b: Metrics) => a.get('start_time_seconds') === b.get('start_time_seconds');

/** A counter's rate per second between two samples, or null when it cannot be told (no earlier sample, the process
 *  restarted, the counter went back, no time passed). */
export function rate(prev: Sample | undefined, cur: Sample | undefined, key: string): number | null {
  if (!prev?.metrics || !cur?.metrics || !sameRun(prev.metrics, cur.metrics)) return null;
  const a = prev.metrics.get(key), b = cur.metrics.get(key), dt = (cur.t - prev.t) / 1000;
  if (a === undefined || b === undefined || dt <= 0 || b < a) return null;
  return (b - a) / dt;
}

export type EventKind = 'state' | 'eod' | 'flush' | 'merge' | 'idb-reload' | 'hdb-reload' | 'elected' | 'stood-down' | 'election' | 'eod-failed' | 'restarted';
export interface LiveEvent { t: number; kind: EventKind; instance: string; text: string; }

const day = (d: number) => new Date(d * 86400000).toISOString().slice(0, 10);
const STATE_TEXT: Record<State, string> = {
  ready: 'ready', starting: 'starting', busy: 'busy (not answering)', dead: 'dead', nometrics: 'up, serving no metrics', unreachable: 'unreachable', unknown: 'unknown',
};

/** What happened to one instance between two successive samples. Nothing is asked of the stack for this: each
 *  event is a change in a value the instance already serves at /metrics.
 *    state       its readiness state changed
 *    restarted   start_time_seconds changed (nothing else is compared across a restart)
 *    eod         tp_day rose: the TP closed a day (.u.end)
 *    flush       rdb_int_partitions rose: the writedown RDB wrote an int-partition for the IDB
 *    merge       rdb_int_partitions fell to 0: the end-of-day merge moved them into the HDB
 *    idb-reload  the IDB's rows (idb_rows) rose: it loaded what a flush wrote
 *    hdb-reload  hdb_partitions rose (the end-of-day save reloads an HDB with `\\l .`, and only a reload shows it a
 *                new partition), or hdb_last_refresh_time_seconds moved on (.hdb.reload / .hdb.refresh)
 *    elected / stood-down   rdb_leader went 0 -> 1 / 1 -> 0: the RDB that owns the end-of-day save
 *    election    tp_leader_epoch rose: the TP changed the saving RDB (query-scaling)
 *    eod-failed  rdb_eod_failed went 0 -> 1 */
export function deriveEvents(instance: string, prev: Sample | undefined, cur: Sample): LiveEvent[] {
  const ev: LiveEvent[] = [];
  const add = (kind: EventKind, text: string) => ev.push({ t: cur.t, kind, instance, text });
  if (!prev) return ev;
  if (prev.state !== cur.state && prev.state !== 'unknown') add('state', `${STATE_TEXT[cur.state]}${cur.detail && cur.state !== 'ready' ? `: ${cur.detail}` : ''}`);
  const a = prev.metrics, b = cur.metrics;
  if (!a || !b) return ev;
  if (!sameRun(a, b)) { add('restarted', 'restarted'); return ev; }
  const was = (k: string) => a.get(k), now = (k: string) => b.get(k);
  const rose = (k: string) => was(k) !== undefined && now(k) !== undefined && now(k)! > was(k)!;
  const flipped = (k: string, from: number, to: number) => was(k) === from && now(k) === to;

  if (rose('tp_day')) add('eod', `end of day: ${day(was('tp_day')!)} closed, now on ${day(now('tp_day')!)}`);
  if (rose('rdb_int_partitions')) add('flush', `IDB flush: int-partition ${now('rdb_int_partitions')! - 1} written`);
  if ((was('rdb_int_partitions') ?? 0) > 0 && now('rdb_int_partitions') === 0) add('merge', `end-of-day merge: ${was('rdb_int_partitions')} int-partitions moved into the HDB`);
  if (b.has('idb_int_partitions')) {
    const x = total(a, 'idb_rows', 'table'), y = total(b, 'idb_rows', 'table');
    if (y > x) add('idb-reload', `IDB reload: ${fmt(y - x)} rows loaded`);
  }
  const refreshed = now('hdb_last_refresh_time_seconds') !== undefined && (was('hdb_last_refresh_time_seconds') === undefined || rose('hdb_last_refresh_time_seconds'));
  if (refreshed || rose('hdb_partitions')) add('hdb-reload', `HDB reload${now('hdb_partitions') !== undefined ? `: ${now('hdb_partitions')} partitions` : ''}`);
  if (flipped('rdb_leader', 0, 1)) add('elected', 'elected the saving RDB');
  if (flipped('rdb_leader', 1, 0)) add('stood-down', 'no longer the saving RDB');
  if (rose('tp_leader_epoch')) add('election', `the saving RDB changed (epoch ${now('tp_leader_epoch')})`);
  if (flipped('rdb_eod_failed', 0, 1)) add('eod-failed', 'end-of-day save failed');
  return ev;
}

/** 1234567 -> "1,234,567"; a fraction keeps one decimal. */
export function fmt(n: number): string {
  if (!Number.isFinite(n)) return '–';
  const r = Math.abs(n) < 100 && !Number.isInteger(n) ? n.toFixed(1) : String(Math.round(n));
  return r.replace(/\B(?=(\d{3})+(?!\d))/g, ',');
}
const perSec = (r: number | null) => (r === null ? '' : ` · ${fmt(r)}/s`);

export interface Row { label: string; value: string; }

/** The state row of a card: one instance's state, or how many of a scaled role's members are ready. */
export function stateRow(samples: (Sample | undefined)[]): Row {
  if (samples.length === 1) return { label: 'live', value: STATE_TEXT[samples[0]?.state ?? 'unknown'] };
  const n = (s: State) => samples.filter(x => (x?.state ?? 'unknown') === s).length;
  const rest = (['starting', 'busy', 'dead', 'nometrics', 'unreachable', 'unknown'] as State[]).filter(s => n(s)).map(s => `${n(s)} ${s === 'nometrics' ? 'no metrics' : s}`);
  return { label: 'live', value: [`${n('ready')}/${samples.length} ready`, ...rest].join(' · ') };
}

/** The state a card is drawn in: an instance's own, or the worst of a scaled role's members. */
export function cardState(samples: (Sample | undefined)[]): State {
  const order: State[] = ['dead', 'unreachable', 'starting', 'busy', 'nometrics', 'unknown', 'ready'];
  const have = new Set(samples.map(s => s?.state ?? 'unknown'));
  return order.find(s => have.has(s)) ?? 'unknown';
}

const MAX_TABLES = 3;
// The TP counts a message in .u.j (tp_msgs_total) when it batches on its timer and in .u.i (tp_msgs_logged_total)
// when it publishes on each upd, so the one that moves is the message count. Both are null on a -noPersist TP.
const TP_MSGS = ['tp_msgs_total', 'tp_msgs_logged_total'];

/** The counter rows of a card, from what its instances serve (summed over a scaled role's members). Which rows
 *  there are depends only on which metrics are served, so a card keeps its rows while the values move.
 *    messages, subscribers   tp_msgs_total or tp_msgs_logged_total, whichever counts (with its rate), tp_subscribers
 *    <table> rows            rdb_rows{table}, idb_rows{table}
 *    saving rdb              rdb_leader
 *    int partitions          rdb_int_partitions, idb_int_partitions
 *    partitions              hdb_partitions
 *    queries, in flight      gw_queries_total (with its rate), gw_requests_inflight
 *    queue depth, workers    qr_queue_depth, qr_workers_alive / qr_workers
 *    tp link                 fh_tp_connected, rte_tp_connected */
export function counterRows(cur: (Sample | undefined)[], prev: (Sample | undefined)[] = []): Row[] {
  const ms = cur.map(s => s?.metrics).filter((m): m is Metrics => !!m);
  if (!ms.length) return [];
  const has = (k: string) => ms.some(m => m.has(k));
  const sum = (k: string) => ms.reduce((a, m) => a + (m.get(k) ?? 0), 0);
  const rateOf = (k: string) => {
    const rs = cur.map((s, i) => rate(prev[i], s, k)).filter((r): r is number => r !== null);
    return rs.length ? rs.reduce((a, b) => a + b, 0) : null;
  };
  const rows: Row[] = [];
  const tables = (name: string) => {
    const by = new Map<string, number>();
    for (const m of ms) for (const [t, v] of byLabel(m, name, 'table')) by.set(t, (by.get(t) ?? 0) + v);
    const all = [...by].sort(([a], [b]) => (a < b ? -1 : 1));
    for (const [t, v] of all.slice(0, MAX_TABLES)) rows.push({ label: `${t} rows`, value: fmt(v) });
    if (all.length > MAX_TABLES) rows.push({ label: 'other tables', value: `${all.length - MAX_TABLES} more · ${fmt(all.slice(MAX_TABLES).reduce((a, [, v]) => a + v, 0))} rows` });
  };
  if (TP_MSGS.some(has)) {
    const rs = TP_MSGS.map(rateOf).filter((r): r is number => r !== null);
    rows.push({ label: 'messages', value: `${fmt(Math.max(...TP_MSGS.map(sum)))}${perSec(rs.length ? Math.max(...rs) : null)}` });
  }
  if (has('tp_subscribers')) rows.push({ label: 'subscribers', value: fmt(sum('tp_subscribers')) });
  tables('rdb_rows');
  if (has('rdb_leader')) rows.push({ label: 'saving rdb', value: ms.length === 1 ? (sum('rdb_leader') ? 'yes' : 'no') : `${sum('rdb_leader')} of ${ms.length}` });
  if (has('rdb_int_partitions')) rows.push({ label: 'int partitions', value: fmt(sum('rdb_int_partitions')) });
  tables('idb_rows');
  if (has('idb_int_partitions')) rows.push({ label: 'int partitions', value: fmt(sum('idb_int_partitions')) });
  if (has('hdb_partitions')) rows.push({ label: 'partitions', value: ms.length === 1 ? fmt(sum('hdb_partitions')) : ms.map(m => fmt(m.get('hdb_partitions') ?? 0)).join(', ') });
  if (has('gw_queries_total')) rows.push({ label: 'queries', value: `${fmt(sum('gw_queries_total'))}${perSec(rateOf('gw_queries_total'))}` });
  if (has('gw_requests_inflight')) rows.push({ label: 'in flight', value: fmt(sum('gw_requests_inflight')) });
  if (has('qr_queue_depth')) rows.push({ label: 'queue depth', value: fmt(sum('qr_queue_depth')) });
  if (has('qr_workers')) rows.push({ label: 'workers', value: `${fmt(sum('qr_workers_alive'))}/${fmt(sum('qr_workers'))} alive` });
  for (const k of ['fh_tp_connected', 'rte_tp_connected']) if (has(k)) rows.push({ label: 'tp link', value: sum(k) === ms.length ? 'connected' : 'down' });
  return rows;
}

/** The rate an edge pulses at, from the instances at its two ends: the TP's message rate when one end is a TP (it
 *  serves tp_msgs_total and tp_msgs_logged_total), else the gateway's query rate when one end is a gateway (gw_queries_total), else none.
 *  `rateOf(instance, key)` is that instance's sampled rate. */
export function edgeRate(ends: string[], rateOf: (instance: string, key: string) => number | null): number {
  const tp = ends.flatMap(e => TP_MSGS.map(k => rateOf(e, k))).filter((r): r is number => r !== null);
  if (tp.length) return Math.max(...tp);
  const gw = ends.map(e => rateOf(e, 'gw_queries_total')).filter((r): r is number => r !== null);
  return gw.length ? gw.reduce((a, b) => a + b, 0) : 0;
}

/** Seconds a pulse takes to cross one dash period at a rate (per second): faster with the rate, on a log scale, and
 *  0 (no pulse) when nothing moves. 1/s -> 2 s, 10/s -> 0.58 s, 1000/s and above -> 0.2 s. */
export function pulseSeconds(r: number): number {
  if (!(r > 0)) return 0;
  return Math.min(4, Math.max(0.2, 0.6 / Math.log10(1 + r)));
}

/** A unit's status as a card row: the orchestrator's word for it (its detail is the row's tooltip). */
export const unitRow = (us: (UnitStatus | undefined)[]): Row => {
  const have = us.filter((u): u is UnitStatus => !!u);
  if (!have.length) return { label: 'unit status', value: 'not reported' };
  if (us.length === 1) return { label: 'unit status', value: have[0].status };
  return { label: 'unit status', value: `${have.filter(u => u.ok).length}/${us.length} ${have.find(u => u.ok)?.status ?? 'up'}` };
};
