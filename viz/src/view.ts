// The graph -> what is drawn: cards and links, each link oriented the way data moves (for the layout and the
// arrowheads). Kept apart from the SVG so it can be tested.

import type { Graph, NeedEdge } from './model';
import type { Flow, Instance } from './types';

export interface Card {
  id: string;
  kind: 'instance';
  title: string;
  subtitle: string;
  rows: { label: string; value: string }[];
  expose: Instance['expose'];
  instance: Instance;
}

export interface Link {
  id: string;
  kind: 'need';
  source: string;               // layout direction: where data leaves
  target: string;               // where data arrives
  flows: Flow[];
  arrowAtSource: boolean;
  arrowAtTarget: boolean;
  edge: NeedEdge;
}

export interface View { cards: Card[]; links: Link[]; }

export const CARD_W = 196;
export const cardHeight = (c: Card) => 34 + 22 * c.rows.length + 8;

const base = (p: string) => p.split('/').pop() ?? p;

export function scriptOf(i: Instance): string {
  const q = i.cmd.find(t => t.endsWith('.q'));
  return q ? base(q) : i.cmd[0] ?? '';
}

function instanceCard(i: Instance): Card {
  const rows = [{ label: 'q process', value: scriptOf(i) }, { label: 'port', value: i.token }];
  return {
    id: i.name, kind: 'instance', title: i.name,
    subtitle: i.role === i.name ? (i.provides ?? []).join(' · ') : i.role,
    rows, expose: i.expose, instance: i,
  };
}

function needLink(e: NeedEdge): Link {
  // data one way: from the other end to dataTo; both ways or none: provider -> needer
  const one = e.dataTo.length === 1;
  const target = one ? e.dataTo[0] : e.a;
  const source = target === e.a ? e.b : e.a;
  const both = e.dataTo.length === 2;
  return { id: e.id, kind: 'need', source, target, flows: e.flows, arrowAtTarget: one || both, arrowAtSource: both, edge: e };
}

export function buildView(g: Graph): View {
  return { cards: g.instances.map(n => instanceCard(n.inst)), links: g.needEdges.map(needLink) };
}

/** The colour class of a link: its one flow, or `mixed` when its needs flow differently. */
export const flowClass = (flows: Flow[]) => (flows.length === 1 ? flows[0] : 'mixed');
