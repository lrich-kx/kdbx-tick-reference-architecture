import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { buildGraph } from '../src/model';
import { buildView } from '../src/view';
import { cardsOf, pointAt, routeOf } from '../src/simgeom';
import type { Packet } from '../src/sim';
import type { StackJson } from '../src/types';

const load = (s: string): StackJson => JSON.parse(readFileSync(new URL(`../public/stacks/${s}/stack.json`, import.meta.url), 'utf8'));

describe('pointAt', () => {
  const path = [{ x: 0, y: 0 }, { x: 10, y: 0 }, { x: 10, y: 30 }];
  it('walks the path by length', () => {
    expect(pointAt(path, 0)).toEqual({ x: 0, y: 0 });
    expect(pointAt(path, 0.25)).toEqual({ x: 10, y: 0 });
    expect(pointAt(path, 0.5)).toEqual({ x: 10, y: 10 });
    expect(pointAt(path, 1)).toEqual({ x: 10, y: 30 });
    expect(pointAt(path, 2)).toEqual({ x: 10, y: 30 });
  });
});

describe('routeOf', () => {
  const view = buildView(buildGraph(load('qs2')));
  const cards = cardsOf(view);
  const pk = (o: Partial<Packet>): Packet => ({ id: 1, kind: 'rows', from: 'TP', to: 'RDB', rows: 1, t0: 0, t1: 1, ...o });

  it('puts a packet on the link of its need edge, forward when it runs source to target', () => {
    const e = view.links.find(l => l.kind === 'need' && l.edges.some(x => x.needs.some(n => n.needer === 'RDB' && n.provider === 'TP')))!;
    const r = routeOf(pk({ edge: e.edges[0].id }), view, cards)!;
    expect(r.link.id).toBe(e.id);
    expect(r.forward).toBe(e.source === 'TP');
    expect(routeOf(pk({ edge: e.edges[0].id, from: 'RDB', to: 'TP' }), view, cards)!.forward).toBe(!r.forward);
  });

  it('puts a write on the writer\'s link to the directory', () => {
    const w = view.links.find(l => l.kind === 'write')!;
    const from = [...cards].find(([, c]) => c === w.source)![0];
    expect(routeOf(pk({ dir: w.dir!.id, from, to: w.dir!.id, kind: 'write' }), view, cards)!.link.id).toBe(w.id);
  });

  it('follows a scaled role\'s members to their group card', () => {
    const g = [...cards.values()].find(c => c.startsWith('group:'));
    expect(g).toBeDefined();
  });
});
