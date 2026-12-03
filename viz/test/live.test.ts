import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import {
  byLabel, cardState, counterRows, deriveEvents, edgeRate, fmt, parseProm, pulseSeconds, rate, stateRow, total, unitRow,
  type Metrics, type Sample, type State,
} from '../src/live';

// /metrics bodies recorded from an iw stack on the bash runner (METRICS_ENABLED=1)
const body = (role: string) => readFileSync(new URL(`./fixtures/live/metrics-${role}.txt`, import.meta.url), 'utf8');

const START = 1796306318;
const m = (o: Record<string, number>, start = START): Metrics => new Map(Object.entries({ start_time_seconds: start, ...o }));
const at = (t: number, o: Record<string, number> | null, state: State = 'ready', start = START): Sample =>
  ({ t, state, detail: '', metrics: o ? m(o, start) : null });
const kinds = (name: string, a: Sample | undefined, b: Sample) => deriveEvents(name, a, b).map(e => e.kind);

describe('Prometheus text -> values', () => {
  it('reads a recorded RDB body: the prefix and the proc label go, a table label stays', () => {
    const v = parseProm(body('rdb'));
    expect(v.get('up')).toBe(1);
    expect(v.get('rdb_leader')).toBe(1);
    expect(v.has('rdb_int_partitions')).toBe(true);
    expect(byLabel(v, 'rdb_rows', 'table').map(([t]) => t).sort()).toEqual(['energy', 'weather', 'weatherHeatIndex']);
    expect(total(v, 'rdb_rows', 'table')).toBe(byLabel(v, 'rdb_rows', 'table').reduce((a, [, n]) => a + n, 0));
    expect([...v.keys()].some(k => k.includes('proc='))).toBe(false);
    expect([...v.keys()].some(k => k.startsWith('kdbx_tick_'))).toBe(false);
  });
  it('reads the recorded TP, HDB, GW and IDB bodies', () => {
    const tp = parseProm(body('tp'));
    expect(tp.has('tp_msgs_logged_total')).toBe(true);
    expect(tp.get('tp_day')).toBeGreaterThan(20000);          // days since 1970
    expect(tp.has('tp_subscribers')).toBe(true);
    expect(parseProm(body('hdb')).has('hdb_partitions')).toBe(true);
    expect(parseProm(body('gw')).has('gw_queries_total')).toBe(true);
    expect(byLabel(parseProm(body('idb')), 'idb_rows', 'table').length).toBeGreaterThan(0);
  });
  it('skips comments, blank lines and what does not parse; ignores a timestamp', () => {
    const v = parseProm('# HELP x_a A.\n# TYPE x_a gauge\n\nx_a 3\nx_b{t="1"} 4 1796306318000\nnot a sample\nx_c{t="1" 5\nx_d NaN\n', 'x_');
    expect([...v]).toEqual([['a', 3], ['b{t="1"}', 4]]);
  });
  it('reads floats, exponents and infinities', () => {
    const v = parseProm('a 1.500000\nb 1e3\nc +Inf\nd -Inf\ne -2\n', '');
    expect([v.get('a'), v.get('b'), v.get('c'), v.get('d'), v.get('e')]).toEqual([1.5, 1000, Infinity, -Infinity, -2]);
  });
  it('reads quoted label values with commas, braces, escapes and spaces', () => {
    const v = parseProm('p_rows{proc="RDB",table="a,b}c"} 1\np_rows{proc="RDB", table="q\\"uo\\\\te"} 2\n', 'p_');
    expect(byLabel(v, 'rows', 'table')).toEqual([['a,b}c', 1], ['q"uo\\te', 2]]);
  });
  it('drops the labels a scrape adds, so a body read through Prometheus has the same keys', () => {
    const direct = parseProm('kdbx_tick_rdb_rows{proc="RDB",table="trade"} 7\n');
    const scraped = parseProm('kdbx_tick_rdb_rows{instance="10.0.1.23:5011",job="kubernetes-pods",namespace="tick",pod="rdb-1",proc="RDB",table="trade"} 7\n');
    expect([...scraped]).toEqual([...direct]);
    expect([...direct]).toEqual([['rdb_rows{table="trade"}', 7]]);
  });
  it('sorts the labels it keeps, and leaves a name without the prefix alone', () => {
    const v = parseProm('kdbx_tick_x{b="2",a="1"} 1\nother_y 2\n');
    expect([...v.keys()]).toEqual(['x{a="1",b="2"}', 'other_y']);
  });
  it('an empty body has no values', () => expect(parseProm('').size).toBe(0));
});

describe('rates', () => {
  it('is the counter\'s change per second', () => {
    expect(rate(at(1000, { tp_msgs_logged_total: 10 }), at(3000, { tp_msgs_logged_total: 30 }), 'tp_msgs_logged_total')).toBe(10);
  });
  it('cannot be told without an earlier sample, across a restart, when the counter went back, or with no metrics', () => {
    const b = at(3000, { c: 30 });
    expect(rate(undefined, b, 'c')).toBeNull();
    expect(rate(at(1000, { c: 10 }, 'ready', START - 5), b, 'c')).toBeNull();
    expect(rate(at(1000, { c: 40 }), b, 'c')).toBeNull();
    expect(rate(at(1000, null, 'dead'), b, 'c')).toBeNull();
    expect(rate(at(3000, { c: 10 }), b, 'c')).toBeNull();
    expect(rate(at(1000, { other: 1 }), b, 'c')).toBeNull();
  });
  it('an edge at a TP pulses at the TP\'s message rate, whichever of its two counters moves', () => {
    const r = (i: string, k: string) => (i === 'TP' && k === 'tp_msgs_logged_total' ? 3 : i === 'TP' && k === 'tp_msgs_total' ? 0 : i === 'GW' && k === 'gw_queries_total' ? 2 : null);
    expect(edgeRate(['RDB', 'TP'], r)).toBe(3);
    expect(edgeRate(['GW', 'RDB'], r)).toBe(2);
    expect(edgeRate(['HDB', 'IDB'], r)).toBe(0);
  });
  it('a pulse is faster at a higher rate, within bounds, and absent at none', () => {
    expect(pulseSeconds(0)).toBe(0);
    expect(pulseSeconds(-1)).toBe(0);
    expect(pulseSeconds(1)).toBeCloseTo(2, 1);
    expect(pulseSeconds(10)).toBeLessThan(pulseSeconds(1));
    expect(pulseSeconds(1e6)).toBe(0.2);
    expect(pulseSeconds(0.01)).toBe(4);
  });
});

describe('samples -> events', () => {
  it('nothing without an earlier sample, and nothing when nothing changed', () => {
    const a = at(1000, { tp_day: 20790, rdb_int_partitions: 2 });
    expect(deriveEvents('TP', undefined, a)).toEqual([]);
    expect(deriveEvents('TP', a, { ...a, t: 2000 })).toEqual([]);
  });
  it('end of day: tp_day rises', () => {
    const ev = deriveEvents('TP', at(1000, { tp_day: 20790 }), at(2000, { tp_day: 20791 }));
    expect(ev).toEqual([{ t: 2000, kind: 'eod', instance: 'TP', text: 'end of day: 2026-12-03 closed, now on 2026-12-04' }]);
  });
  it('IDB flush: the writedown RDB\'s int-partitions rise', () => {
    const ev = deriveEvents('RDB', at(1000, { rdb_int_partitions: 4 }), at(2000, { rdb_int_partitions: 5 }));
    expect(ev.map(e => [e.kind, e.text])).toEqual([['flush', 'IDB flush: int-partition 4 written']]);
  });
  it('end-of-day merge: they fall to none', () => {
    expect(kinds('RDB', at(1000, { rdb_int_partitions: 5 }), at(2000, { rdb_int_partitions: 0 }))).toEqual(['merge']);
    expect(kinds('RDB', at(1000, { rdb_int_partitions: 0 }), at(2000, { rdb_int_partitions: 0 }))).toEqual([]);
  });
  it('IDB reload: the IDB\'s rows rise', () => {
    const a = at(1000, { idb_int_partitions: 4, 'idb_rows{table="energy"}': 100, 'idb_rows{table="weather"}': 100 });
    const b = at(2000, { idb_int_partitions: 5, 'idb_rows{table="energy"}': 160, 'idb_rows{table="weather"}': 160 });
    expect(deriveEvents('IDB', a, b).map(e => [e.kind, e.text])).toEqual([['idb-reload', 'IDB reload: 120 rows loaded']]);
    expect(kinds('IDB', b, { ...b, t: 3000 })).toEqual([]);
  });
  it('HDB reload: a new partition appears (the end-of-day reload), as recorded on iw', () => {
    const ev = deriveEvents('HDB', at(1000, { hdb_partitions: 0 }), at(2000, { hdb_partitions: 1 }));
    expect(ev.map(e => [e.kind, e.text])).toEqual([['hdb-reload', 'HDB reload: 1 partitions']]);
    expect(kinds('HDB', at(1000, { hdb_partitions: 1 }), at(2000, { hdb_partitions: 1 }))).toEqual([]);
  });
  it('HDB reload: the last refresh time moves on, also from never (.hdb.reload)', () => {
    expect(kinds('HDB', at(1000, { hdb_partitions: 2 }), at(2000, { hdb_partitions: 2, hdb_last_refresh_time_seconds: 1796306300 }))).toEqual(['hdb-reload']);
    const b = at(2000, { hdb_partitions: 3, hdb_last_refresh_time_seconds: 1796306400.5 });
    expect(deriveEvents('HDB', at(1000, { hdb_partitions: 2, hdb_last_refresh_time_seconds: 1796306300 }), b).map(e => [e.kind, e.text])).toEqual([['hdb-reload', 'HDB reload: 3 partitions']]);
    expect(kinds('HDB', b, { ...b, t: 3000 })).toEqual([]);
  });
  it('the election of the saving RDB: rdb_leader 0 -> 1 on the RDB, the epoch on the TP', () => {
    expect(kinds('RDB_1', at(1000, { rdb_leader: 0 }), at(2000, { rdb_leader: 1 }))).toEqual(['elected']);
    expect(kinds('RDB_0', at(1000, { rdb_leader: 1 }), at(2000, { rdb_leader: 0 }))).toEqual(['stood-down']);
    expect(kinds('RDB_0', at(1000, { rdb_leader: 1 }), at(2000, { rdb_leader: 1 }))).toEqual([]);
    const ev = deriveEvents('TP', at(1000, { tp_leader_epoch: 1 }), at(2000, { tp_leader_epoch: 2 }));
    expect(ev.map(e => [e.kind, e.text])).toEqual([['election', 'the saving RDB changed (epoch 2)']]);
  });
  it('a forced end of day under query-scaling: the TP closes the day, the saver merges, each HDB reloads', () => {
    // the samples either side of .u.endofday[], as iw-qs2's instances would serve them
    const before = { TP: at(1000, { tp_day: 20790, tp_leader_epoch: 1 }), RDB_0: at(1000, { rdb_leader: 1, rdb_int_partitions: 3 }), RDB_1: at(1000, { rdb_leader: 0 }),
      HDB_0: at(1000, { hdb_partitions: 4, hdb_last_refresh_time_seconds: 100 }), HDB_1: at(1000, { hdb_partitions: 4, hdb_last_refresh_time_seconds: 100 }) };
    const after = { TP: at(2000, { tp_day: 20791, tp_leader_epoch: 1 }), RDB_0: at(2000, { rdb_leader: 1, rdb_int_partitions: 0 }), RDB_1: at(2000, { rdb_leader: 0 }),
      HDB_0: at(2000, { hdb_partitions: 5, hdb_last_refresh_time_seconds: 200 }), HDB_1: at(2000, { hdb_partitions: 5, hdb_last_refresh_time_seconds: 201 }) };
    const ev = (Object.keys(before) as (keyof typeof before)[]).flatMap(n => deriveEvents(n, before[n], after[n]));
    expect(ev.map(e => `${e.instance} ${e.kind}`)).toEqual(['TP eod', 'RDB_0 merge', 'HDB_0 hdb-reload', 'HDB_1 hdb-reload']);
  });
  it('a failed end-of-day save', () => {
    expect(kinds('RDB', at(1000, { rdb_eod_failed: 0 }), at(2000, { rdb_eod_failed: 1 }))).toEqual(['eod-failed']);
  });
  it('state changes: dead, starting, ready, with the reason', () => {
    const up = at(1000, { up: 1 });
    const dead = at(2000, null, 'dead'); dead.detail = 'nothing listens on its port';
    expect(deriveEvents('RDB', up, dead).map(e => [e.kind, e.text])).toEqual([['state', 'dead: nothing listens on its port']]);
    expect(deriveEvents('RDB', dead, at(3000, null, 'starting')).map(e => e.text)).toEqual(['starting']);
    expect(deriveEvents('RDB', at(3000, null, 'starting'), at(4000, { up: 1 }, 'ready', START + 60)).map(e => e.text)).toEqual(['ready']);
    expect(deriveEvents('RDB', at(0, null, 'unknown'), up)).toEqual([]);          // the first reading is not a change
  });
  it('nothing is compared across a restart: counters that reset are not events', () => {
    const a = at(1000, { tp_day: 20791, rdb_int_partitions: 5, rdb_leader: 1, hdb_last_refresh_time_seconds: 50 });
    const b = at(2000, { tp_day: 20792, rdb_int_partitions: 0, rdb_leader: 0, hdb_last_refresh_time_seconds: 60 }, 'ready', START + 100);
    expect(kinds('X', a, b)).toEqual(['restarted']);
  });
  it('nothing is derived while an instance serves no metrics', () => {
    expect(kinds('RDB', at(1000, { rdb_int_partitions: 5 }), at(2000, null, 'ready'))).toEqual([]);
    expect(kinds('RDB', at(1000, null, 'ready'), at(2000, { rdb_int_partitions: 5 }))).toEqual([]);
  });
});

describe('what a card shows', () => {
  it('the rows of a recorded RDB: its tables, whether it saves, its int-partitions', () => {
    const s: Sample = { t: 1000, state: 'ready', detail: '', metrics: parseProm(body('rdb')) };
    const rows = counterRows([s]);
    expect(rows.map(r => r.label)).toEqual(['energy rows', 'weather rows', 'weatherHeatIndex rows', 'saving rdb', 'int partitions']);
    expect(rows.find(r => r.label === 'saving rdb')!.value).toBe('yes');
  });
  it('the TP: messages with their rate, and subscribers', () => {
    const rows = counterRows([at(3000, { tp_msgs_total: 0, tp_msgs_logged_total: 1234, tp_subscribers: 3 })], [at(1000, { tp_msgs_total: 0, tp_msgs_logged_total: 1134, tp_subscribers: 3 })]);
    expect(rows).toEqual([{ label: 'messages', value: '1,234 · 50/s' }, { label: 'subscribers', value: '3' }]);
  });
  it('the HDB, the gateway and the router', () => {
    expect(counterRows([at(1, { hdb_partitions: 12 })])).toEqual([{ label: 'partitions', value: '12' }]);
    expect(counterRows([at(2000, { gw_queries_total: 40, gw_requests_inflight: 2 })], [at(1000, { gw_queries_total: 30 })])).toEqual([{ label: 'queries', value: '40 · 10/s' }, { label: 'in flight', value: '2' }]);
    expect(counterRows([at(1, { qr_queue_depth: 4, qr_workers: 3, qr_workers_alive: 2 })])).toEqual([{ label: 'queue depth', value: '4' }, { label: 'workers', value: '2/3 alive' }]);
    expect(counterRows([at(1, { fh_tp_connected: 1 })])).toEqual([{ label: 'tp link', value: 'connected' }]);
  });
  it('a scaled role sums its members', () => {
    const rows = counterRows([at(1, { hdb_partitions: 12 }), at(1, { hdb_partitions: 11 })]);
    expect(rows).toEqual([{ label: 'partitions', value: '12, 11' }]);
    const r2 = counterRows([at(1, { 'rdb_rows{table="t"}': 5, rdb_leader: 1 }), at(1, { 'rdb_rows{table="t"}': 7, rdb_leader: 0 })]);
    expect(r2).toEqual([{ label: 't rows', value: '12' }, { label: 'saving rdb', value: '1 of 2' }]);
  });
  it('more tables than fit are counted, not listed', () => {
    const rows = counterRows([at(1, Object.fromEntries(['a', 'b', 'c', 'd', 'e'].map(t => [`rdb_rows{table="${t}"}`, 10])))]);
    expect(rows.map(r => r.label)).toEqual(['a rows', 'b rows', 'c rows', 'other tables']);
    expect(rows[3].value).toBe('2 more · 20 rows');
  });
  it('no metrics, no counter rows', () => {
    expect(counterRows([at(1, null, 'dead')])).toEqual([]);
    expect(counterRows([undefined])).toEqual([]);
  });
  it('the state row and the state a card is drawn in', () => {
    expect(stateRow([at(1, {}, 'ready')])).toEqual({ label: 'live', value: 'ready' });
    expect(stateRow([undefined]).value).toBe('unknown');
    expect(stateRow([at(1, null, 'nometrics')]).value).toBe('up, serving no metrics');
    expect(stateRow([at(1, {}, 'ready'), at(1, {}, 'ready'), at(1, null, 'dead')]).value).toBe('2/3 ready · 1 dead');
    expect(cardState([at(1, {}, 'ready'), at(1, null, 'dead')])).toBe('dead');
    expect(cardState([at(1, {}, 'ready'), at(1, null, 'starting')])).toBe('starting');
    expect(cardState([at(1, {}, 'ready')])).toBe('ready');
    expect(cardState([undefined])).toBe('unknown');
  });
  it('the unit row is the orchestrator\'s word', () => {
    expect(unitRow([{ status: 'active (running)', ok: true, detail: 'pid 1' }])).toEqual({ label: 'unit status', value: 'active (running)' });
    expect(unitRow([undefined]).value).toBe('not reported');
    expect(unitRow([{ status: 'running (healthy)', ok: true, detail: '' }, { status: 'exited', ok: false, detail: '' }]).value).toBe('1/2 running (healthy)');
  });
  it('numbers are grouped', () => {
    expect([fmt(1234567), fmt(12), fmt(2.5), fmt(NaN)]).toEqual(['1,234,567', '12', '2.5', '–']);
  });
});
