// A view and its layout -> SVG. Cards are the demo's anatomy: a dark header with the name in gold, then rows.

import type { Placed, Point } from './layout';
import { CARD_W, type Card, type Link, type View, flowClass } from './view';

const NS = 'http://www.w3.org/2000/svg';
const el = <K extends keyof SVGElementTagNameMap>(tag: K, attrs: Record<string, string | number> = {}, text?: string) => {
  const e = document.createElementNS(NS, tag);
  for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, String(v));
  if (text !== undefined) e.textContent = text;
  return e;
};

export interface Handlers {
  onCard(c: Card): void;
  onLink(l: Link): void;
  onBackground(): void;
}

const pathOf = (pts: Point[]) => pts.map((p, i) => `${i ? 'L' : 'M'}${p.x},${p.y}`).join(' ');

function markers(defs: SVGDefsElement) {
  for (const f of ['pull', 'push', 'both', 'mixed']) {
    const m = el('marker', { id: `arrow-${f}`, viewBox: '0 0 10 10', refX: 9, refY: 5, markerWidth: 7, markerHeight: 7, orient: 'auto-start-reverse' });
    m.append(el('path', { d: 'M0,0 L10,5 L0,10 z', class: `arrowhead flow-${f}` }));
    defs.append(m);
  }
}

function drawCard(c: Card, box: { x: number; y: number; width: number; height: number }, h: Handlers): SVGGElement {
  const g = el('g', { class: `card card-${c.kind} expose-${c.expose}`, transform: `translate(${box.x},${box.y})`, 'data-id': c.id, tabindex: 0 });
  g.append(el('rect', { class: 'card-body', width: box.width, height: box.height, rx: 3 }));
  g.append(el('rect', { class: 'card-head', width: box.width, height: 34, rx: 3 }));
  g.append(el('text', { class: 'card-title', x: 10, y: 16 }, c.title));
  g.append(el('text', { class: 'card-subtitle', x: 10, y: 28 }, c.subtitle.toUpperCase()));
  if (c.expose !== 'internal') {
    g.append(el('rect', { class: 'badge-expose', x: box.width - 58, y: 9, width: 50, height: 15, rx: 2 }));
    g.append(el('text', { class: 'badge-expose-text', x: box.width - 33, y: 20, 'text-anchor': 'middle' }, c.expose.toUpperCase()));
  }
  c.rows.forEach((r, i) => {
    const y = 40 + 22 * i;
    g.append(el('rect', { class: 'row-box', x: 8, y, width: box.width - 16, height: 18, rx: 2 }));
    g.append(el('text', { class: 'row-label', x: 14, y: y + 12.5 }, r.label.toUpperCase()));
    g.append(el('text', { class: 'row-value', x: box.width - 14, y: y + 12.5, 'text-anchor': 'end' }, r.value));
  });
  g.addEventListener('click', ev => { ev.stopPropagation(); h.onCard(c); });
  g.addEventListener('keydown', ev => { if (ev.key === 'Enter') h.onCard(c); });
  return g;
}

function drawLink(l: Link, pts: Point[], h: Handlers): SVGGElement {
  const f = flowClass(l.flows);
  const g = el('g', { class: `link link-${l.kind} flow-${f}`, 'data-id': l.id });
  const d = pathOf(pts);
  g.append(el('path', { class: 'link-hit', d }));
  const p = el('path', { class: 'link-line', d });
  if (l.arrowAtTarget) p.setAttribute('marker-end', `url(#arrow-${f})`);
  if (l.arrowAtSource) p.setAttribute('marker-start', `url(#arrow-${f})`);
  g.append(p);
  g.addEventListener('click', ev => { ev.stopPropagation(); h.onLink(l); });
  return g;
}

export function render(svg: SVGSVGElement, view: View, placed: Placed, h: Handlers) {
  svg.replaceChildren();
  svg.setAttribute('viewBox', `0 0 ${Math.max(placed.width, CARD_W)} ${placed.height}`);
  svg.setAttribute('width', String(placed.width));
  svg.setAttribute('height', String(placed.height));
  const defs = el('defs'); markers(defs); svg.append(defs);
  const links = el('g', { class: 'links' }), cards = el('g', { class: 'cards' });
  for (const l of view.links) { const pts = placed.edges.get(l.id); if (pts) links.append(drawLink(l, pts, h)); }
  for (const c of view.cards) { const b = placed.nodes.get(c.id); if (b) cards.append(drawCard(c, b, h)); }
  svg.append(links, cards);
  svg.onclick = () => h.onBackground();
}

export function select(svg: SVGSVGElement, id: string | null) {
  svg.querySelectorAll('.selected').forEach(e => e.classList.remove('selected'));
  if (id) svg.querySelectorAll(`[data-id="${CSS.escape(id)}"]`).forEach(e => e.classList.add('selected'));
}
