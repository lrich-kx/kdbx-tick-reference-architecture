import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { buildGraph } from '../src/model';
import { badgesFor, buildView, provenance, touchedBy } from '../src/view';
import type { StackJson } from '../src/types';

const load = (s: string): StackJson =>
  JSON.parse(readFileSync(new URL(`../public/stacks/${s}/stack.json`, import.meta.url), 'utf8'));
const ids = (xs: { id: string }[]) => xs.map(x => x.id).sort();
const linkBetween = (v: ReturnType<typeof buildView>, a: string, b: string) =>
  v.links.find(l => (l.source === a && l.target === b) || (l.source === b && l.target === a));

describe('shared directories in the view', () => {
  const v = buildView(buildGraph(load('iw')));
  it('draws a card per directory', () => {
    expect(v.cards.filter(c => c.kind === 'dir').map(c => c.title).sort()).toEqual(['HDB_DIR', 'IDB_DIR', 'TPLOG_DIR']);
  });
  it('links each writer into its directory and the directory out to each reader', () => {
    const w = linkBetween(v, 'RDB', 'dir:HDB_DIR')!;
    expect([w.kind, w.source, w.target]).toEqual(['write', 'RDB', 'dir:HDB_DIR']);
    const r = linkBetween(v, 'dir:HDB_DIR', 'HDB')!;
    expect([r.kind, r.source, r.target]).toEqual(['read', 'dir:HDB_DIR', 'HDB']);
  });
});

describe('scaled roles', () => {
  const g = buildGraph(load('qs2'));

  it('collapses each scaled role into one card with its count', () => {
    const v = buildView(g);
    const groups = v.cards.filter(c => c.kind === 'group');
    expect(groups.map(c => c.title).sort()).toEqual(['HDB_N', 'QP_N', 'RDB_N', 'REST_GW_N']);
    const qp = groups.find(c => c.title === 'QP_N')!;
    expect(qp.kind === 'group' && qp.members).toEqual(['QP_0', 'QP_1']);
    expect(ids(v.cards)).not.toContain('QP_0');
  });

  it('merges the members\' edges into one per peer', () => {
    const v = buildView(g);
    const l = linkBetween(v, 'group:QP_N', 'group:RDB_N')!;
    expect(l.edges.map(e => e.id).sort()).toEqual(['need:QP_0|RDB_0', 'need:QP_1|RDB_1']);
    expect(v.links.filter(x => x === l)).toHaveLength(1);
    expect(linkBetween(v, 'group:QP_N', 'GW')).toBeDefined();
  });

  it('expands a role to its instances, with their pair edges', () => {
    const v = buildView(g, { expanded: new Set(['QP_N', 'RDB_N']) });
    expect(ids(v.cards)).toEqual(expect.arrayContaining(['QP_0', 'QP_1', 'RDB_0', 'RDB_1']));
    expect(linkBetween(v, 'QP_0', 'RDB_0')).toBeDefined();
    expect(linkBetween(v, 'QP_0', 'RDB_1')).toBeUndefined();
    expect(linkBetween(v, 'QP_0', 'group:HDB_N')).toBeDefined();
  });

  it('still draws a role scaled to one as a stacked card, with its count', () => {
    const v = buildView(g);
    const c = v.cards.find(c => c.id === 'group:REST_GW_N')!;
    expect(c.kind === 'group' && c.members).toEqual(['REST_GW_0']);
  });
});

describe('provenance', () => {
  const st = load('iw');
  const byName = (n: string) => st.instances.find(i => i.name === n)!;

  it('marks the declaring component as adding the instance, and later ones as extending it', () => {
    expect(provenance(byName('IDB'))).toEqual([{ component: 'intraday-writedown', mark: 'added' }]);
    expect(provenance(byName('GW'))).toEqual([{ component: 'core', mark: 'added' }, { component: 'intraday-writedown', mark: 'extended' }]);
  });

  it('marks a replacement when stack.json says what it replaced', () => {
    expect(provenance({ ...byName('RDB'), replaces: 'core' })[0]).toEqual({ component: 'intraday-writedown', mark: 'replaced' });
  });

  it('says which cards a component touched', () => {
    const v = buildView(buildGraph(st));
    const t = touchedBy(v, 'intraday-writedown');
    expect([...t].filter(id => !id.includes(':')).sort())
      .toEqual(['CHAINED_RDB', 'GW', 'IDB', 'RDB', 'TP']);
  });
  it('keeps an extended instance\'s core needs out of the component\'s highlight', () => {
    const v = buildView(buildGraph(load('qs2')));
    const t = touchedBy(v, 'query-scaling');
    const gwRdb = linkBetween(v, 'GW', 'RDB')!;
    expect(t.has('GW')).toBe(true);
    expect(t.has(gwRdb.id)).toBe(false);
    expect(v.links.filter(l => l.kind === 'need' && t.has(l.id)).length).toBeGreaterThan(0);
  });
});

describe('badges', () => {
  it('draws none for what core added, so a badge always means a component changed something', () => {
    expect(badgesFor([{ component: 'core', mark: 'added' }])).toEqual([]);
    expect(badgesFor([{ component: 'core', mark: 'added' }, { component: 'intraday-writedown', mark: 'extended' }]))
      .toEqual([{ component: 'intraday-writedown', mark: 'extended' }]);
    expect(badgesFor([{ component: 'intraday-writedown', mark: 'replaced' }])).toHaveLength(1);
  });
  it('leaves the core stack without a badge', () => {
    const v = buildView(buildGraph(load('core')));
    expect(v.cards.filter(c => badgesFor(c.provenance).length)).toEqual([]);
  });
});
