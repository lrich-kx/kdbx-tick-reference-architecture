// The graph -> what is drawn: cards and links, each link oriented the way data moves (for the layout and the
// arrowheads). Kept apart from the SVG so it can be tested.
//
// Cards are instances, shared directories, and scaled roles collapsed into one stacked card (HDB_N for HDB_0,
// HDB_1, ...), which expand on request. Links are need edges (one per pair of cards, merging the edges of a
// collapsed role's members) and writer and reader edges into and out of shared directories.

import type { Dir, Graph, NeedEdge } from './model';
import type { Flow, Instance, StackJson } from './types';

export type Mark = 'added' | 'replaced' | 'extended';
/** `addon` is the directory of a component attached from outside the repository (stack.json's `addons`). */
export interface Provenance { component: string; mark: Mark; addon?: string; }

interface CardBase {
  id: string;
  title: string;
  subtitle: string;
  rows: { label: string; value: string }[];
  provenance: Provenance[];
}
export interface InstanceCard extends CardBase { kind: 'instance'; expose: Instance['expose']; instance: Instance; }
export interface GroupCard extends CardBase { kind: 'group'; role: string; expose: Instance['expose']; members: string[]; instances: Instance[]; }
export interface DirCard extends CardBase { kind: 'dir'; dir: Dir; }
/** What a refused stack lacks: the provider of an unmet need. */
export interface MissingCard extends CardBase { kind: 'missing'; }
/** A component the resolver refused and left out (refusal.json's `component`): why, and what fixes it. */
export interface RefusedCard extends CardBase {
  kind: 'refused';
  component: string;
  refusal: string;              // the refusal's kind: pin, stale, missing, ...
  addon: boolean;
  dir?: string;
  reason: string;
  fix?: string;                 // a command that fixes it
  note?: string;                // what to do when no command does
  lines: string[];              // the reason, then the note, wrapped to the card
}
export type Card = InstanceCard | GroupCard | DirCard | MissingCard | RefusedCard;

export interface Link {
  id: string;
  kind: 'need' | 'write' | 'read' | 'missing';
  source: string;               // layout direction: where data leaves
  target: string;               // where data arrives
  flows: Flow[];
  arrowAtSource: boolean;
  arrowAtTarget: boolean;
  edges: NeedEdge[];            // the need edges this link stands for (empty for write and read)
  dir?: Dir;
}

export interface View { cards: Card[]; links: Link[]; }
export interface ViewOptions { expanded?: Set<string>; }

export const CARD_W = 196;
export const cardHeight = (c: Card) =>
  c.kind === 'refused' ? 34 + 10 + 13 * c.lines.length + (c.fix ? 59 : 0) + 6 :
  c.kind === 'dir' ? 48 + 22 * c.rows.length + 12 : 34 + (badgesFor(c.provenance).length ? 18 : 0) + 22 * c.rows.length + 8 + (c.kind === 'group' ? 8 : 0);

const base = (p: string) => p.split('/').pop() ?? p;
const relHome = (p: string) => p.replace(/^\$\{?RA_HOME\}?\//, '');

export function scriptOf(i: Instance): string {
  const q = i.cmd.find(t => t.endsWith('.q'));
  return q ? base(q) : i.cmd[0] ?? '';
}

/** Who made an instance what it is: its declaring component (added it, or replaced an earlier role of that
 *  name), then every component that extended it. */
export function provenance(i: Instance, addons: Record<string, string> = {}): Provenance[] {
  return i.from.map((component, k) => ({
    component, mark: k === 0 ? (i.replaces ? 'replaced' : 'added') : 'extended',
    ...(component in addons ? { addon: addons[component] } : {}),
  }) as Provenance);
}

/** The components of a stack for the highlight menu: the repository's (core first), then the add-ons with their
 *  directories. */
export function componentGroups(s: Pick<StackJson, 'components' | 'addons'>): { repository: string[]; addons: { name: string; dir: string }[] } {
  const a = s.addons ?? {};
  return {
    repository: ['core', ...s.components.filter(c => !(c in a))],
    addons: s.components.filter(c => c in a).map(name => ({ name, dir: a[name] })),
  };
}

/** Text wrapped to lines of at most `n` characters, a word longer than a line broken across lines. */
export function wrap(text: string, n: number): string[] {
  const out: string[] = [];
  let line = '';
  for (let w of text.split(/\s+/).filter(Boolean)) {
    while (w.length > n) {
      if (line) { out.push(line); line = ''; }
      out.push(w.slice(0, n)); w = w.slice(n);
    }
    if (line && line.length + 1 + w.length > n) { out.push(line); line = ''; }
    line = line ? `${line} ${w}` : w;
  }
  if (line) out.push(line);
  return out;
}

/** The badges a card draws: its provenance less "added by core", which every core card would carry and which says
 *  nothing; a badge then always means a component added, replaced or extended something. */
export const badgesFor = (prov: Provenance[]) => prov.filter(p => !(p.mark === 'added' && p.component === 'core'));

const isScaled = (i: Instance) => i.index !== undefined && i.role.endsWith('_N');

function instanceCard(i: Instance, addons: Record<string, string>): InstanceCard {
  return {
    id: i.name, kind: 'instance', title: i.name,
    subtitle: i.role === i.name ? (i.provides ?? []).join(' · ') : i.role,
    rows: [{ label: 'q process', value: scriptOf(i) }, { label: 'port', value: i.token }],
    expose: i.expose, instance: i, provenance: provenance(i, addons),
  };
}

function groupCard(role: string, members: Instance[], addons: Record<string, string>): GroupCard {
  const ports = members.map(m => m.token);
  const first = members[0];
  return {
    id: `group:${role}`, kind: 'group', role, title: role,
    subtitle: `${members.length} × ${(first.provides ?? []).join(' · ') || role.replace(/_N$/, '')}`,
    rows: [{ label: 'q process', value: scriptOf(first) },
           { label: 'ports', value: ports.length > 2 ? `${ports[0]} … ${ports[ports.length - 1]}` : ports.join(', ') }],
    expose: first.expose, members: members.map(m => m.name), instances: members, provenance: provenance(first, addons),
  };
}

function dirCard(d: Dir): DirCard {
  return {
    id: d.id, kind: 'dir', dir: d, title: d.settings[0], subtitle: 'shared directory',
    rows: [{ label: 'path', value: relHome(d.path) }], provenance: [],
  };
}

export function buildView(g: Graph, opts: ViewOptions = {}): View {
  const expanded = opts.expanded ?? new Set<string>();
  const addons = g.stack.addons ?? {};
  const cardOf = new Map<string, string>();       // instance name -> the card it is drawn in
  const cards: Card[] = [];

  const groups = new Map<string, Instance[]>();
  for (const n of g.instances) {
    if (isScaled(n.inst) && !expanded.has(n.role)) {
      if (!groups.has(n.role)) groups.set(n.role, []);
      groups.get(n.role)!.push(n.inst);
    }
  }
  const placedGroups = new Set<string>();
  for (const n of g.instances) {
    if (groups.has(n.role)) {
      if (!placedGroups.has(n.role)) { cards.push(groupCard(n.role, groups.get(n.role)!, addons)); placedGroups.add(n.role); }
      cardOf.set(n.name, `group:${n.role}`);
    } else {
      cards.push(instanceCard(n.inst, addons));
      cardOf.set(n.name, n.name);
    }
  }
  for (const d of g.dirs) cards.push(dirCard(d));

  // need links: one per pair of cards
  const byPair = new Map<string, { a: string; b: string; edges: NeedEdge[]; dataTo: Set<string>; flows: Flow[] }>();
  for (const e of g.needEdges) {
    const a = cardOf.get(e.a)!, b = cardOf.get(e.b)!;
    if (!a || !b || a === b) continue;
    const key = [a, b].sort().join('|');
    let p = byPair.get(key);
    if (!p) { p = { a, b, edges: [], dataTo: new Set(), flows: [] }; byPair.set(key, p); }
    p.edges.push(e);
    for (const d of e.dataTo) p.dataTo.add(cardOf.get(d)!);
    for (const f of e.flows) if (!p.flows.includes(f)) p.flows.push(f);
  }
  const links: Link[] = [];
  for (const [key, p] of byPair) {
    const to = [...p.dataTo];
    const one = to.length === 1, both = to.length === 2;
    const target = one ? to[0] : p.a;            // data one way: toward it; otherwise provider -> needer
    const source = target === p.a ? p.b : p.a;
    links.push({ id: `need:${key}`, kind: 'need', source, target, flows: p.flows, arrowAtTarget: one || both, arrowAtSource: both, edges: p.edges });
  }

  // writer and reader links, one per card and directory
  for (const d of g.dirs) {
    const seen = new Set<string>();
    for (const w of d.writers) {
      const c = cardOf.get(w)!; if (seen.has(`w${c}`)) continue; seen.add(`w${c}`);
      links.push({ id: `write:${c}|${d.id}`, kind: 'write', source: c, target: d.id, flows: [], arrowAtSource: false, arrowAtTarget: true, edges: [], dir: d });
    }
    for (const r of d.readers) {
      const c = cardOf.get(r)!; if (seen.has(`w${c}`) || seen.has(`r${c}`)) continue; seen.add(`r${c}`);
      links.push({ id: `read:${d.id}|${c}`, kind: 'read', source: d.id, target: c, flows: [], arrowAtSource: false, arrowAtTarget: true, edges: [], dir: d });
    }
  }
  return { cards, links };
}

/** The colour class of a link: its one flow, `mixed` when its needs flow differently, or its kind. */
export const flowClass = (l: Pick<Link, 'kind' | 'flows'>) =>
  l.kind !== 'need' ? l.kind : l.flows.length === 1 ? l.flows[0] : 'mixed';

/** The ids of every card and link a component added, replaced or extended. A link counts when one of its
 *  needs comes from a card the component touched and the component is among that card's provenance. */
export function touchedBy(v: View, component: string): Set<string> {
  const t = new Set<string>();
  const added = new Set<string>();
  for (const c of v.cards) {
    const is = c.kind === 'instance' ? [c.instance] : c.kind === 'group' ? c.instances : [];
    for (const i of is) if (i.from[0] === component) added.add(i.name);
    if (c.provenance.some(p => p.component === component)) t.add(c.id);
    if (c.kind === 'group' && c.instances.some(i => i.from.includes(component))) t.add(c.id);
  }
  for (const l of v.links) {
    // a need is the component's when the component added (or replaced) either end: extending an instance does not
    // make its other needs the component's (query-scaling extends the GW, not the GW's core -rdbPort need)
    if (l.kind === 'need' && l.edges.some(e => e.needs.some(n => added.has(n.needer) || added.has(n.provider)))) t.add(l.id);
    if ((l.kind === 'write' || l.kind === 'read') && (t.has(l.source) || t.has(l.target))) { t.add(l.id); t.add(l.dir!.id); }
  }
  return t;
}
