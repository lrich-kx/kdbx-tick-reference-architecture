// Where a packet in flight is drawn: which link it travels, which way, and the point along the link's path. No DOM.

import type { Point } from './layout';
import type { Packet } from './sim';
import type { Link, View } from './view';

/** Instance name -> the card it is drawn in (a scaled role's members share their group's card). */
export function cardsOf(view: View): Map<string, string> {
  const m = new Map<string, string>();
  for (const c of view.cards) {
    if (c.kind === 'instance') m.set(c.id, c.id);
    else if (c.kind === 'group') for (const x of c.members) m.set(x, c.id);
  }
  return m;
}

/** The link a packet follows, and whether it runs along the link's own direction (source to target). */
export function routeOf(p: Packet, view: View, cards: Map<string, string>): { link: Link; forward: boolean } | undefined {
  const from = cards.get(p.from);
  if (p.dir) {
    const link = view.links.find(l => l.kind === 'write' && l.dir?.id === p.dir && l.source === from);
    return link && { link, forward: true };
  }
  if (!p.edge) return undefined;
  const link = view.links.find(l => l.kind === 'need' && l.edges.some(e => e.id === p.edge));
  return link && { link, forward: from === link.source };
}

/** The point `f` (0..1) of the way along a path, by length. */
export function pointAt(pts: Point[], f: number): Point {
  if (pts.length === 1) return pts[0];
  const len = pts.slice(1).map((q, i) => Math.hypot(q.x - pts[i].x, q.y - pts[i].y));
  let at = Math.max(0, Math.min(1, f)) * len.reduce((a, b) => a + b, 0);
  for (let i = 0; i < len.length; i++) {
    if (at <= len[i] || i === len.length - 1) {
      const k = len[i] ? Math.min(1, at / len[i]) : 0;
      return { x: pts[i].x + (pts[i + 1].x - pts[i].x) * k, y: pts[i].y + (pts[i + 1].y - pts[i].y) * k };
    }
    at -= len[i];
  }
  return pts[pts.length - 1];
}
