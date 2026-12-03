// The simulation's data panel: the TP log as records, each holder's tables in memory, and the partitions of the
// directories that are written as dates, today's marked. All of it simulated, shaped by the stack's schemas.

import { h } from './panel';
import { show, type Row } from './simdata';
import type { Snap } from './sim';

const n = (x: number) => x.toLocaleString('en-US');
const rowText = (r: Row) => Object.entries(r).map(([k, v]) => `${k}=${show(v)}`).join('  ');

function recordsTable(log: Snap['dirs'][number]['log']) {
  if (!log.length) return h('p', { class: 'muted' }, 'Nothing logged yet today.');
  return h('table', { class: 'sim-records' },
    ...log.slice(-8).reverse().map(r => h('tr', {},
      h('td', { class: 'num' }, `#${r.seq}`), h('td', { class: 'tab' }, r.table), h('td', { class: 'rec' }, rowText(r.row)))));
}

function partitions(d: Snap['dirs'][number]) {
  const rows = [...d.parts].reverse();
  return h('table', { class: 'sim-parts' },
    ...rows.map(p => h('tr', { class: p.today ? 'today' : '' },
      h('td', {}, p.date, p.today ? h('b', { class: 'chip chip-today' }, 'today') : ''),
      h('td', { class: 'num' }, n(p.rows)),
      h('td', { class: 'tabs' }, ...(p.tables.length
        ? p.tables.map(t => h('span', { class: 'sim-tab', title: t.recent.length ? rowText(t.recent[t.recent.length - 1]) : '' }, `${t.table} ${n(t.rows)}`))
        : [h('span', { class: 'muted' }, 'no rows yet')])))));
}

export function dataPanel(s: Snap, note: string): HTMLElement {
  const memory = s.nodes.filter(x => x.held.length);
  return h('section', { class: 'sim-data' },
    h('h2', {}, 'Data ', h('span', { class: 'sim-tag' }, 'simulated')),
    ...(note ? [h('p', { class: 'muted' }, note)] : []),
    h('div', { class: 'sim-grid' },
      ...s.dirs.map(d => h('div', { class: `sim-block sim-${d.kind}` },
        h('h3', {}, d.title, h('span', { class: 'muted' }, d.kind === 'log' ? ' · log, records' : ' · partitions'), h('span', { class: 'sim-total' }, `${n(d.rows)} rows`)),
        d.kind === 'log' ? recordsTable(d.log) : partitions(d))),
      h('div', { class: 'sim-block sim-memory' },
        h('h3', {}, 'In memory', h('span', { class: 'muted' }, ' · rows held, by instance')),
        ...(memory.length ? memory.map(x => h('div', { class: 'sim-held' },
          h('b', {}, x.name),
          ...x.held.map(t => h('div', { class: 'sim-tab-row' },
            h('span', { class: 'sim-tab' }, `${t.table} ${n(t.rows)}`),
            h('span', { class: 'rec' }, t.recent.length ? rowText(t.recent[t.recent.length - 1]) : ''))))) : [h('p', { class: 'muted' }, 'Nothing held yet.')]))));
}
