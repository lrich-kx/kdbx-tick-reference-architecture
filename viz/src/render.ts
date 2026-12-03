// A view and its layout -> SVG. Cards are the demo's anatomy: a KX Black header with the name in KX Yellow, then rows.
// Shared directories are drawn as drums, scaled roles as a stack of cards.

import type { Placed, Point } from './layout';
import { CARD_W, type Card, type Link, type Provenance, type RefusedCard, type View, badgesFor, flowClass } from './view';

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

type Box = { x: number; y: number; width: number; height: number };
const pathOf = (pts: Point[]) => pts.map((p, i) => `${i ? 'L' : 'M'}${p.x},${p.y}`).join(' ');

/** A component's short name on a badge: the initials of its words (intraday-writedown -> iw). */
export const shortName = (c: string) => (c.includes('-') ? c.split('-').map(w => w[0]).join('') : c);

/** What a badge says on hover: the mark and the component, and for an add-on the directory it came from. */
export const provTitle = (p: Provenance) =>
  `${p.mark} by ${p.component}${p.addon !== undefined ? `, an add-on from ${p.addon}` : ''}`;

/** A command cut to `n` characters for a card: a script and one path keep their last names
 *  (core/scripts/catalog.sh /a/b/probe -> catalog.sh …/probe), anything else its two ends. */
export function shortCommand(cmd: string, n: number): string {
  if (cmd.length <= n) return cmd;
  const t = cmd.split(' ');
  const base = (x: string) => x.replace(/\/+$/, '').split('/').pop() ?? x;
  const s = t.length === 2 ? `${base(t[0])} …/${base(t[1])}` : cmd;
  return s.length <= n ? s : `${s.slice(0, Math.ceil(n / 2) - 1)}…${s.slice(s.length - Math.floor(n / 2))}`;
}

/** Put text on the clipboard; false when the browser will not (no permission, or not a secure context). */
export async function copyText(text: string): Promise<boolean> {
  try { await navigator.clipboard.writeText(text); return true; } catch { /* fall through to the old way */ }
  const t = document.createElement('textarea');
  t.value = text; t.style.position = 'fixed'; t.style.opacity = '0';
  document.body.append(t); t.select();
  let ok = false;
  try { ok = document.execCommand('copy'); } catch { ok = false; }
  t.remove();
  return ok;
}

/** A refused component: a red card with its name, the refusal's kind, the reason, and the fix with a copy button. */
function drawRefused(g: SVGGElement, c: RefusedCard, box: Box) {
  g.append(el('rect', { class: 'refused-body', width: box.width, height: box.height, rx: 3 }));
  g.append(el('rect', { class: 'refused-head', width: box.width, height: 34, rx: 3 }));
  g.append(el('text', { class: 'refused-title', x: 10, y: 16 }, c.title));
  g.append(el('text', { class: 'refused-subtitle', x: 10, y: 28 }, c.subtitle.toUpperCase()));
  let y = 34 + 10;
  for (const line of c.lines) { if (line) g.append(el('text', { class: 'refused-line', x: 10, y: y + 9 }, line)); y += 13; }
  if (!c.fix) return;
  const fix = c.fix;
  g.append(el('text', { class: 'row-label', x: 10, y: y + 13 }, 'FIX'));
  g.append(el('rect', { class: 'row-box', x: 8, y: y + 17, width: box.width - 16, height: 18, rx: 2 }));
  const cmd = el('text', { class: 'row-value refused-fix', x: 14, y: y + 29.5 }, shortCommand(fix, Math.floor((box.width - 28) / 6.4)));
  cmd.append(el('title', {}, fix));
  g.append(cmd);
  const b = el('g', { class: 'copy-fix', role: 'button', tabindex: 0, 'aria-label': `Copy the command: ${fix}` });
  b.append(el('title', {}, `Copy: ${fix}`));
  b.append(el('rect', { x: 8, y: y + 39, width: box.width - 16, height: 16, rx: 2 }));
  const label = el('text', { x: box.width / 2, y: y + 50.5, 'text-anchor': 'middle' }, 'COPY COMMAND');
  b.append(label);
  const copy = async (ev: Event) => {
    ev.stopPropagation();
    label.textContent = (await copyText(fix)) ? 'COPIED' : 'COPY FAILED';
    setTimeout(() => { label.textContent = 'COPY COMMAND'; }, 1500);
  };
  b.addEventListener('click', copy);
  b.addEventListener('keydown', ev => { if (ev.key === 'Enter' || ev.key === ' ') { ev.preventDefault(); copy(ev); } });
  g.append(b);
}

function markers(defs: SVGDefsElement) {
  for (const f of ['pull', 'push', 'both', 'mixed', 'write', 'read', 'missing']) {
    const m = el('marker', { id: `arrow-${f}`, viewBox: '0 0 10 10', refX: 9, refY: 5, markerWidth: 7, markerHeight: 7, orient: 'auto-start-reverse' });
    m.append(el('path', { d: 'M0,0 L10,5 L0,10 z', class: `arrowhead flow-${f}` }));
    defs.append(m);
  }
}

function badges(g: SVGGElement, prov: Provenance[], y: number) {
  let x = 8;
  for (const p of prov) {
    const label = (p.mark === 'extended' ? '+' : p.mark === 'replaced' ? '⇄ ' : '') + shortName(p.component);
    const w = 8 + label.length * 6.2;
    const b = el('g', { class: `prov prov-${p.mark}${p.addon !== undefined ? ' prov-addon' : ''}` });
    b.append(el('title', {}, provTitle(p)));
    b.append(el('rect', { x, y, width: w, height: 14, rx: p.addon !== undefined ? 2 : 7 }));   // an add-on's badge is a tag, not a pill
    b.append(el('text', { x: x + w / 2, y: y + 10, 'text-anchor': 'middle' }, label));
    g.append(b);
    x += w + 4;
  }
}

function rows(g: SVGGElement, c: Card, width: number, top: number) {
  c.rows.forEach((r, i) => {
    const y = top + 22 * i;
    g.append(el('rect', { class: 'row-box', x: 8, y, width: width - 16, height: 18, rx: 2 }));
    g.append(el('text', { class: 'row-label', x: 14, y: y + 12.5 }, r.label.toUpperCase()));
    const room = Math.floor((width - 28 - (r.label.length * 5.8 + 10)) / 6.4);   // mono 10.5px ~ 6.4px a character
    const v = r.value.length > room ? `…${r.value.slice(r.value.length - room + 1)}` : r.value;
    const t = el('text', { class: 'row-value', x: width - 14, y: y + 12.5, 'text-anchor': 'end', 'data-row': r.label, 'data-room': room }, v);   // data-*: the live layer finds a row by its label
    if (v !== r.value) t.append(el('title', {}, r.value));
    g.append(t);
  });
}

function drawCard(c: Card, box: Box, h: Handlers): SVGGElement {
  const g = el('g', { class: `card card-${c.kind}${'expose' in c ? ` expose-${c.expose}` : ''}`, transform: `translate(${box.x},${box.y})`, 'data-id': c.id, tabindex: 0 });
  g.append(el('title', {}, c.kind === 'group' ? `${c.title}: click to expand`
    : c.kind === 'refused' ? `${c.title}: refused${c.addon && c.dir ? `, an add-on from ${c.dir}` : ''}` : c.title));
  if (c.kind === 'refused') {
    drawRefused(g, c, box);
  } else if (c.kind === 'missing') {
    g.append(el('rect', { class: 'missing-body', width: box.width, height: box.height, rx: 3 }));
    g.append(el('text', { class: 'missing-title', x: 10, y: 20 }, c.title));
    g.append(el('text', { class: 'missing-subtitle', x: 10, y: 34 }, 'NOTHING PROVIDES IT'));
  } else if (c.kind === 'dir') {
    const w = box.width, hh = box.height, ry = 7;
    g.append(el('path', { class: 'dir-body', d: `M0,${ry} A${w / 2},${ry} 0 0 0 ${w},${ry} L${w},${hh - ry} A${w / 2},${ry} 0 0 1 0,${hh - ry} Z` }));
    g.append(el('ellipse', { class: 'dir-top', cx: w / 2, cy: ry, rx: w / 2, ry }));
    g.append(el('text', { class: 'dir-title', x: 10, y: 30 }, c.title));
    g.append(el('text', { class: 'dir-subtitle', x: 10, y: 42 }, c.subtitle.toUpperCase()));
    rows(g, { ...c, rows: c.rows }, w, 48);
  } else {
    let top = 0;
    if (c.kind === 'group') {
      for (const k of [2, 1]) g.append(el('rect', { class: 'card-shadow', x: 4 * k, y: -4 * k + 8, width: box.width, height: box.height - 8, rx: 3 }));
      top = 8;
    }
    const gg = el('g', { transform: `translate(0,${top})` });
    const hgt = box.height - top;
    gg.append(el('rect', { class: 'card-body', width: box.width, height: hgt, rx: 3 }));
    gg.append(el('rect', { class: 'card-head', width: box.width, height: 34, rx: 3 }));
    gg.append(el('text', { class: 'card-title', x: 10, y: 16 }, c.title));
    gg.append(el('text', { class: 'card-subtitle', x: 10, y: 28 }, c.subtitle.toUpperCase()));
    if ((c.kind === 'instance' || c.kind === 'group') && c.expose !== 'internal') {
      gg.append(el('rect', { class: 'badge-expose', x: box.width - 58, y: 9, width: 50, height: 15, rx: 2 }));
      gg.append(el('text', { class: 'badge-expose-text', x: box.width - 33, y: 20, 'text-anchor': 'middle' }, c.expose.toUpperCase()));
    }
    let y = 40;
    const b = badgesFor(c.provenance);
    if (b.length) { badges(gg, b, y); y += 18; }
    rows(gg, c, box.width, y);
    g.append(gg);
  }
  g.addEventListener('click', ev => { ev.stopPropagation(); h.onCard(c); });
  g.addEventListener('keydown', ev => { if (ev.key === 'Enter') h.onCard(c); });
  return g;
}

function drawLink(l: Link, pts: Point[], h: Handlers): SVGGElement {
  const f = flowClass(l);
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

export interface Extras { frame?: { label: string }; marked?: Set<string>; }

export function render(svg: SVGSVGElement, view: View, placed: Placed, h: Handlers, extras: Extras = {}) {
  svg.replaceChildren();
  svg.setAttribute('viewBox', `0 0 ${Math.max(placed.width, CARD_W)} ${placed.height}`);
  svg.setAttribute('width', String(placed.width));
  svg.setAttribute('height', String(placed.height));
  const defs = el('defs'); markers(defs); svg.append(defs);
  const links = el('g', { class: 'links' }), cards = el('g', { class: 'cards' });
  for (const l of view.links) { const pts = placed.edges.get(l.id); if (pts) links.append(drawLink(l, pts, h)); }
  for (const c of view.cards) { const b = placed.nodes.get(c.id); if (b) cards.append(drawCard(c, b, h)); }
  if (extras.frame) {
    const f = el('g', { class: 'frame' });
    f.append(el('rect', { x: 6, y: 6, width: placed.width - 12, height: placed.height - 12, rx: 6 }));
    f.append(el('text', { x: 18, y: 26 }, extras.frame.label.toUpperCase()));
    svg.append(f);
  }
  svg.append(links, cards);
  if (extras.marked) svg.querySelectorAll<SVGGElement>('[data-id]').forEach(e => e.classList.toggle('refused', extras.marked!.has(e.dataset.id!)));
  svg.onclick = () => h.onBackground();
}

export function select(svg: SVGSVGElement, id: string | null) {
  svg.querySelectorAll('.selected').forEach(e => e.classList.remove('selected'));
  if (id) svg.querySelectorAll(`[data-id="${CSS.escape(id)}"]`).forEach(e => e.classList.add('selected'));
}

/** Dim everything outside `keep`; null clears the highlight. */
export function highlight(svg: SVGSVGElement, keep: Set<string> | null) {
  svg.classList.toggle('highlighting', !!keep);
  svg.querySelectorAll<SVGGElement>('[data-id]').forEach(e => e.classList.toggle('kept', !!keep && keep.has(e.dataset.id!)));
}
