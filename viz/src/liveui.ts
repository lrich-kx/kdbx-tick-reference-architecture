// The live layer on the page: the socket to the bridge (viz.sh --live), and what it draws: live rows and a
// readiness state on each card, a pulse along the need edges at the sampled rate, unit status in the deployment
// view, and a timeline of events. The logic is live.ts's; main.ts calls decorate() before the layout and attach()
// after each render.

import type { Card, Link, View } from './view';
import {
  cardState, counterRows, deriveEvents, edgeRate, parseProm, pulseSeconds, rate, stateRow, unitRow,
  type Hello, type LiveEvent, type LiveMsg, type Row, type Sample, type UnitsMsg,
} from './live';

export interface LiveInfo { port: number; token: string; runner: string; }
export interface LiveUi {
  /** The status line and the timeline. */
  el: HTMLElement;
  /** The view with each card's live rows added, so the layout leaves room for them. */
  decorate(view: View, mode: string): View;
  /** Called after each render: the cards and edges of `view` are in `svg`. */
  attach(svg: SVGSVGElement, view: View): void;
}
export interface LiveOpts {
  redraw(): Promise<void>;
  selectCard(id: string): void;
  /** Where the bridge is now: asked again before each reconnect, since a restarted viz.sh has a new token. */
  refresh(): Promise<LiveInfo | null>;
}

const NS = 'http://www.w3.org/2000/svg';
const WINDOW_MS = 10000;        // rates are taken over this much history
const KEEP_EVENTS = 200;
const KIND: Record<LiveEvent['kind'], string> = {
  state: 'state', eod: 'end of day', flush: 'flush', merge: 'eod merge', 'idb-reload': 'reload', 'hdb-reload': 'reload',
  elected: 'elected', 'stood-down': 'stood down', election: 'election', 'eod-failed': 'eod failed', restarted: 'restarted',
};
const clock = (t: number) => new Date(t).toLocaleTimeString([], { hour12: false });
const h = (tag: string, cls: string, text?: string) => { const e = document.createElement(tag); e.className = cls; if (text !== undefined) e.textContent = text; return e; };

const membersOf = (c: Card): string[] => (c.kind === 'instance' ? [c.instance.name] : c.kind === 'group' ? c.members : []);
const endsOf = (l: Link): string[] => [...new Set(l.edges.flatMap(e => e.needs.flatMap(n => [n.needer, n.provider])))];

export function startLive(first: LiveInfo, opts: LiveOpts): LiveUi {
  let info = first;
  let hello: Hello | null = null;
  let units: UnitsMsg | null = null;
  let connected = false;
  const hist = new Map<string, Sample[]>();           // per instance, oldest first, WINDOW_MS deep
  const events: LiveEvent[] = [];                     // newest first
  const lastEvent = new Map<string, LiveEvent>();
  const keptRows = new Map<string, string[]>();       // the counter rows a card last had, kept while it is down
  let svg: SVGSVGElement | null = null, view: View | null = null, mode = 'stack', drawnSig = '', redrawing = false;

  const status = h('div', 'live-status');
  const list = h('ol', 'live-timeline');
  const el = h('section', 'live');
  el.append(status, h('h3', 'live-heading', 'Timeline'), list);

  const cur = (n: string) => { const a = hist.get(n); return a?.[a.length - 1]; };
  const old = (n: string) => hist.get(n)?.[0];
  const unitsShown = () => !!units && (units.target ? units.target === mode : mode === 'stack');

  function rowsFor(c: Card): Row[] {
    const ms = membersOf(c);
    if (!ms.length) return [];
    const rows: Row[] = [stateRow(ms.map(cur))];
    if (unitsShown()) rows.push(unitRow(ms.map(m => units!.units[m])));
    const counters = counterRows(ms.map(cur), ms.map(old));
    if (counters.length) keptRows.set(c.id, counters.map(r => r.label));
    rows.push(...(counters.length ? counters : (keptRows.get(c.id) ?? []).map(label => ({ label, value: '–' }))));
    const ev = ms.map(m => lastEvent.get(m)).filter((e): e is LiveEvent => !!e && e.kind !== 'state').sort((a, b) => b.t - a.t)[0];
    if (ev) rows.push({ label: 'event', value: `${KIND[ev.kind]} ${clock(ev.t)}` });
    return rows;
  }
  const sigOf = (v: View) => v.cards.map(c => `${c.id}:${rowsFor(c).map(r => r.label).join(',')}`).join('|');

  function decorate(v: View, m: string): View {
    mode = m;
    const cards = v.cards.map(c => (membersOf(c).length ? { ...c, rows: [...c.rows, ...rowsFor(c)] } : c));
    const out = { cards, links: v.links };
    drawnSig = sigOf(v);
    return out;
  }

  function setRow(t: SVGTextElement, value: string, tip: string) {
    const room = Number(t.dataset.room) || 20;
    const shown = value.length > room ? `…${value.slice(value.length - room + 1)}` : value;
    if (t.firstChild?.nodeValue === shown && (t.querySelector('title')?.textContent ?? '') === tip) return;
    t.textContent = shown;
    if (tip) { const ti = document.createElementNS(NS, 'title'); ti.textContent = tip; t.append(ti); }
  }

  function apply() {
    if (!svg || !view) return;
    for (const c of view.cards) {
      const ms = membersOf(c);
      if (!ms.length) continue;
      const g = svg.querySelector<SVGGElement>(`g.card[data-id="${CSS.escape(c.id)}"]`);
      if (!g) continue;
      const state = hello ? cardState(ms.map(cur)) : 'unknown';
      g.dataset.live = state;
      const head = g.querySelector<SVGRectElement>('.card-head');
      if (head && !g.querySelector('.live-bar')) {
        const bar = document.createElementNS(NS, 'rect');
        bar.setAttribute('class', 'live-bar'); bar.setAttribute('x', '0'); bar.setAttribute('y', '31');
        bar.setAttribute('width', head.getAttribute('width') ?? '0'); bar.setAttribute('height', '3');
        head.after(bar);
      }
      const tips: Record<string, string> = {
        live: ms.map(m => { const s = cur(m); return s?.detail ? `${ms.length > 1 ? `${m}: ` : ''}${s.detail}` : ''; }).filter(Boolean).join('\n'),
        'unit status': ms.map(m => { const u = units?.units[m]; return u ? `${ms.length > 1 ? `${m}: ` : ''}${u.status}${u.detail ? `, ${u.detail}` : ''}` : ''; }).filter(Boolean).join('\n'),
        event: ms.map(m => lastEvent.get(m)).filter((e): e is LiveEvent => !!e).map(e => `${clock(e.t)} ${e.instance}: ${e.text}`).join('\n'),
      };
      const byLabel = new Map(rowsFor(c).map(r => [r.label, r.value]));
      g.querySelectorAll<SVGTextElement>('text.row-value[data-row]').forEach(t => {
        const v = byLabel.get(t.dataset.row!);
        if (v !== undefined) setRow(t, v, tips[t.dataset.row!] ?? '');
      });
    }
    const rateOf = (i: string, key: string) => rate(old(i), cur(i), key);
    for (const l of view.links) {
      const g = svg.querySelector<SVGGElement>(`g.link[data-id="${CSS.escape(l.id)}"]`);
      if (!g || l.kind !== 'need') continue;
      const ends = endsOf(l);
      g.classList.toggle('live-broken', ends.some(e => cur(e)?.state === 'dead'));
      const secs = l.arrowAtTarget || l.arrowAtSource ? pulseSeconds(edgeRate(ends, rateOf)) : 0;
      let p = g.querySelector<SVGPathElement>('.link-pulse');
      if (!secs) { p?.remove(); continue; }
      if (!p) {
        p = document.createElementNS(NS, 'path');
        p.setAttribute('class', 'link-pulse');
        p.setAttribute('d', g.querySelector('.link-line')?.getAttribute('d') ?? '');
        g.append(p);
      }
      const d = `${secs.toFixed(2)}s`;
      if (p.style.animationDuration !== d) p.style.animationDuration = d;
    }
  }

  function flash(ev: LiveEvent) {
    if (!svg || !view || ev.kind === 'state') return;
    const card = view.cards.find(c => membersOf(c).includes(ev.instance));
    if (!card) return;
    const mark = (sel: string) => {
      const g = svg!.querySelector<SVGGElement>(sel);
      if (!g) return;
      g.classList.add('live-flash');
      setTimeout(() => g.classList.remove('live-flash'), 2500);
    };
    mark(`g.card[data-id="${CSS.escape(card.id)}"]`);
    // what the event moved: a flush or an end of day through the instance's writes, a reload through its reads
    const through = ev.kind === 'flush' || ev.kind === 'merge' ? 'write' : ev.kind === 'idb-reload' || ev.kind === 'hdb-reload' ? 'read' : null;
    if (through) for (const l of view.links) if (l.kind === through && (through === 'write' ? l.source : l.target) === card.id) mark(`g.link[data-id="${CSS.escape(l.id)}"]`);
  }

  function drawStatus() {
    const parts = [connected ? 'live' : 'not connected to the bridge'];
    if (hello) parts.push(`${hello.runner} runner`, `${hello.instances.length} instances`, `every ${hello.intervalMs / 1000} s`, ...hello.notes);
    if (units?.error) parts.push(units.error);
    const none = hello ? hello.instances.filter(i => cur(i)?.state === 'nometrics').length : 0;
    if (none) parts.push(`${none} serving no metrics (METRICS_ENABLED=1 turns them on)`);
    status.classList.toggle('live-off', !connected);
    status.replaceChildren(h('b', 'live-led'), document.createTextNode(parts.join(' · ')));
  }

  function drawTimeline() {
    list.replaceChildren(...events.map(e => {
      const li = h('li', `live-event live-event-${e.kind}`);
      const who = h('button', 'linkish', e.instance) as HTMLButtonElement;
      who.type = 'button';
      who.onclick = () => { const c = view?.cards.find(x => membersOf(x).includes(e.instance)); if (c) opts.selectCard(c.id); };
      li.append(h('time', '', clock(e.t)), who, h('span', '', e.text));
      return li;
    }));
    if (!events.length) list.append(h('li', 'muted', 'Nothing has happened since the page opened. End of day, IDB flushes, HDB reloads, the election of the saving RDB and instances going down or coming up appear here.'));
  }

  async function onSample(msg: Extract<LiveMsg, { type: 'sample' }>) {
    const prefix = hello?.prefix ?? 'kdbx_tick_';
    const fresh: LiveEvent[] = [];
    for (const [name, s] of Object.entries(msg.instances)) {
      const sample: Sample = { t: msg.t, state: s.state, detail: s.detail, metrics: s.metrics ? parseProm(s.metrics, prefix) : null };
      const ev = deriveEvents(name, cur(name), sample);
      fresh.push(...ev);
      const a = hist.get(name) ?? [];
      // rates do not span a restart or a gap in the metrics
      const keep = ev.some(e => e.kind === 'restarted') || !sample.metrics ? [] : a.filter(x => x.metrics && x.t >= msg.t - WINDOW_MS);
      hist.set(name, [...keep, sample]);
    }
    for (const e of fresh) { lastEvent.set(e.instance, e); events.unshift(e); }
    events.length = Math.min(events.length, KEEP_EVENTS);
    if (fresh.length) drawTimeline();
    drawStatus();
    if (view && !redrawing && sigOf(view) !== drawnSig) {
      redrawing = true;
      const sel = svg?.querySelector<SVGGElement>('.selected')?.dataset.id;
      try { await opts.redraw(); } finally { redrawing = false; }
      if (sel) svg?.querySelectorAll(`[data-id="${CSS.escape(sel)}"]`).forEach(e => e.classList.add('selected'));
    } else apply();
    fresh.forEach(flash);
  }

  function connect() {
    const ws = new WebSocket(`ws://127.0.0.1:${info.port}/`);
    ws.onopen = () => { ws.send(JSON.stringify({ token: info.token })); };
    ws.onmessage = ev => {
      let msg: LiveMsg;
      try { msg = JSON.parse(String(ev.data)) as LiveMsg; } catch { return; }
      connected = true;
      if (msg.type === 'hello') { hello = msg; drawStatus(); }
      else if (msg.type === 'units') { units = msg; drawStatus(); if (view && sigOf(view) !== drawnSig && !redrawing) void opts.redraw(); else apply(); }
      else if (msg.type === 'sample') void onSample(msg);
    };
    ws.onclose = () => {
      connected = false; drawStatus();
      setTimeout(async () => { info = (await opts.refresh().catch(() => null)) ?? info; connect(); }, 2000);
    };
    ws.onerror = () => ws.close();
  }

  drawStatus(); drawTimeline(); connect();
  return {
    el, decorate,
    attach(s, v) {
      svg = s;
      // `v` is the decorated view; the row signature is taken of the cards as they were before the live rows
      view = { cards: v.cards.map(c => (membersOf(c).length ? { ...c, rows: [] } : c)), links: v.links };
      apply();
    },
  };
}
