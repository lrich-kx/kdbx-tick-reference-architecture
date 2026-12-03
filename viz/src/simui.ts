// The simulation on the page: controls in the tools bar, dots along the links, a counter under each card and the
// data panel. main.ts calls `drawn` after each draw; everything else is here. The engine (sim.ts) does the stepping.

import './sim.css';
import type { Graph } from './model';
import type { Placed } from './layout';
import type { View } from './view';
import { h } from './panel';
import { SPEEDS, Simulation } from './sim';
import { genericSchemas, parseSchemas, type Schemas } from './simdata';
import { cardsOf, pointAt, routeOf } from './simgeom';
import { dataPanel } from './simpanel';

const NS = 'http://www.w3.org/2000/svg';
const el = (tag: string, attrs: Record<string, string | number> = {}, text?: string) => {
  const e = document.createElementNS(NS, tag);
  for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, String(v));
  if (text !== undefined) e.textContent = text;
  return e;
};
const count = (x: number) => (x >= 100000 ? `${Math.round(x / 1000)}k` : x.toLocaleString('en-US'));
const MAX_DOTS = 80;

export interface SimHost { tools: HTMLElement; svg: SVGSVGElement; canvas: HTMLElement; }
export interface DrawnInfo { name: string; off: boolean; }
export interface SimHook { drawn(graph: Graph, view: View, placed: Placed, info: DrawnInfo): void; }

async function fetchSchemas(name: string): Promise<Schemas | null> {
  try {
    const r = await fetch(`stacks/${encodeURIComponent(name)}/schemas.json`);
    return r.ok ? parseSchemas(await r.json()) : null;
  } catch { return null; }
}

export function simulation(host: SimHost): SimHook {
  const { tools, svg, canvas } = host;
  const reduced = window.matchMedia('(prefers-reduced-motion: reduce)');
  let sim: Simulation | null = null, key = '', note = '';
  let view: View | null = null, placed: Placed | null = null;
  let running = false, speed: number = SPEEDS[0], raf = 0, last = 0, lastPanel = 0;
  let layer: SVGGElement | null = null;
  let off = false;

  // controls
  const clock = h('span', { class: 'sim-clock', 'aria-live': 'off' });
  const go = h('button', { type: 'button', class: 'action sim-go' }, 'Start');
  const reset = h('button', { type: 'button', class: 'action' }, 'Reset');
  const wd = h('button', { type: 'button', class: 'action', title: 'Drain the RDB: to the HDB, or to the IDB where there is one' }, 'Write down now');
  const speeds = SPEEDS.map(s => {
    const b = h('button', { type: 'button', class: `action sim-speed${s === speed ? ' active' : ''}`, 'data-speed': String(s), 'aria-pressed': String(s === speed) }, `${s}×`);
    b.onclick = () => { speed = s; speeds.forEach(x => { const on = x === b; x.classList.toggle('active', on); x.setAttribute('aria-pressed', String(on)); }); };
    return b;
  });
  const controls = h('div', { class: 'sim-controls', role: 'group', 'aria-label': 'Simulation' },
    h('span', { class: 'sim-tag' }, 'Simulation'), go, reset, wd, h('span', { class: 'sim-speeds' }, ...speeds), clock);
  const data = h('div', { class: 'sim-data-slot' });

  go.onclick = () => (running ? stop() : start());
  reset.onclick = () => { stop(); sim?.reset(); paint(true); };
  wd.onclick = () => { sim?.writeDownNow(); paint(true); };

  function start() { if (!sim) return; running = true; go.textContent = 'Stop'; last = performance.now(); schedule(); }
  function stop() { running = false; go.textContent = 'Start'; cancelAnimationFrame(raf); clearTimeout(raf); paint(true); }
  function schedule() {
    if (!running) return;
    if (reduced.matches) raf = window.setTimeout(() => frame(performance.now()), 250); else raf = requestAnimationFrame(frame);
  }
  function frame(ts: number) {
    if (!running || !sim) return;
    const dt = Math.min(0.25, Math.max(0, (ts - last) / 1000)); last = ts;
    sim.step(dt * speed);
    paint(false);
    schedule();
  }
  reduced.addEventListener?.('change', () => { if (running) { cancelAnimationFrame(raf); clearTimeout(raf); schedule(); } paint(true); });

  function paint(panelNow: boolean) {
    if (!sim || off) return;
    const s = sim.snapshot();
    clock.textContent = `Day ${s.date} · ${s.clock} · simulated`;
    counters(s);
    dots();
    const t = performance.now();
    if (panelNow || t - lastPanel > 250) { lastPanel = t; data.replaceChildren(dataPanel(s, note)); }
  }

  function counters(s: ReturnType<Simulation['snapshot']>) {
    const by = new Map(s.nodes.map(x => [x.name, x]));
    for (const g of svg.querySelectorAll<SVGGElement>('.sim-counter')) {
      const card = view?.cards.find(c => c.id === g.dataset.card);
      if (!card) continue;
      g.classList.toggle('idle', sim!.t === 0);                  // counters show once the clock has run
      let text = '';
      if (card.kind === 'instance' || card.kind === 'group') {
        const names = card.kind === 'instance' ? [card.id] : card.members;
        const ns = names.map(x => by.get(x)!).filter(Boolean);
        const sum = (f: (x: typeof ns[number]) => number) => ns.reduce((a, x) => a + f(x), 0);
        const held = sum(x => x.heldRows), q = sum(x => x.queries);
        text = `in ${count(sum(x => x.in))} · out ${count(sum(x => x.out))}${sim!.holds(names[0]) ? ` · held ${count(held)}` : ''}${q ? ` · q ${count(q)}` : ''}`;
      } else if (card.kind === 'dir') {
        const d = s.dirs.find(x => x.id === card.id);
        if (d) text = `rows ${count(d.rows)}${d.kind === 'partitioned' ? ` · today ${count(d.parts.find(p => p.today)?.rows ?? 0)}` : ''}`;
      }
      g.querySelector('.sim-counter-text')!.textContent = text;
    }
  }

  function dots() {
    if (!layer || !sim || !view || !placed) return;
    if (reduced.matches) { layer.replaceChildren(); return; }
    const cards = cardsOf(view), now = sim.now;
    const seen: SVGElement[] = [];
    for (const p of sim.inflight().slice(-MAX_DOTS)) {
      const r = routeOf(p, view, cards);
      const pts = r && placed.edges.get(r.link.id);
      if (!r || !pts) continue;
      const f = Math.min(1, Math.max(0, (now - p.t0) / (p.t1 - p.t0)));
      const q = pointAt(pts, r.forward ? f : 1 - f);
      const c = el('circle', { class: `sim-dot kind-${p.kind}`, cx: q.x, cy: q.y, r: p.kind === 'query' || p.kind === 'reply' ? 4.5 : 3.5 });
      c.append(el('title', {}, `${p.kind}${p.table ? ` ${p.table}` : ''}${p.rows ? `, ${p.rows} row${p.rows > 1 ? 's' : ''}` : ''} (simulated)`));
      seen.push(c);
    }
    layer.replaceChildren(...seen);
  }

  async function ensure(graph: Graph, name: string) {
    const k = `${name}|${graph.instances.map(n => n.name).join(',')}|${graph.needEdges.map(e => e.id).join(',')}|${graph.dirs.map(d => d.id).join(',')}`;
    if (k === key) return;
    key = k; stop(); sim = null; data.replaceChildren();
    const got = await fetchSchemas(name);
    if (key !== k) return;                            // another stack was drawn meanwhile
    note = got ? '' : 'This page carries no schemas.json for the stack (viz/scripts/schemas.q writes it), so the rows are a generic table.';
    sim = new Simulation(graph, got ?? genericSchemas());
    paint(true);
  }

  return {
    drawn(graph, v, p, info) {
      off = info.off;
      if (!controls.isConnected) tools.append(controls);
      controls.hidden = off;
      if (!data.isConnected) canvas.parentElement?.append(data);
      data.hidden = off;
      view = v; placed = p; layer = null;
      if (off) { stop(); return; }
      // the counters, under each card, and the layer the dots go in (below the cards)
      const cards = svg.querySelector('.cards');
      layer = el('g', { class: 'sim-dots', 'pointer-events': 'none' }) as SVGGElement;
      svg.insertBefore(layer, cards);
      for (const c of v.cards) {
        const box = p.nodes.get(c.id), g = svg.querySelector<SVGGElement>(`.card[data-id="${CSS.escape(c.id)}"]`);
        if (!box || !g || c.kind === 'missing') continue;
        const pill = el('g', { class: 'sim-counter', 'data-card': c.id, transform: `translate(0,${box.height + 4})`, 'pointer-events': 'none' });
        pill.append(el('rect', { width: box.width, height: 15, rx: 2 }), el('text', { class: 'sim-counter-tag', x: 5, y: 10.5 }, 'SIM'), el('text', { class: 'sim-counter-text', x: 30, y: 10.5 }));
        g.append(pill);
      }
      ensure(graph, info.name).then(() => paint(true));
      paint(true);
    },
  };
}

