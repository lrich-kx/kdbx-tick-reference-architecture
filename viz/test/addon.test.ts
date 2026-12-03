import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { buildGraph } from '../src/model';
import { badgesFor, buildView, cardHeight, componentGroups, provenance, touchedBy, wrap } from '../src/view';
import { refusalMarks, refusedCard } from '../src/deploy';
import { provTitle, shortCommand } from '../src/render';
import type { Refusal, StackJson } from '../src/types';

const fixture = <T>(f: string): T => JSON.parse(readFileSync(new URL(`./fixtures/addon/${f}`, import.meta.url), 'utf8'));
const iw = (): StackJson => JSON.parse(readFileSync(new URL('../public/stacks/iw/stack.json', import.meta.url), 'utf8'));
const PROBE_DIR = '/repo/tests/resolver/fixtures/probe';

describe('an add-on in the stack (iw with the probe add-on)', () => {
  const st = fixture<StackJson>('stack.json');
  const v = buildView(buildGraph(st));
  const card = (id: string) => v.cards.find(c => c.id === id)!;

  it('marks what the add-on added as an add-on\'s, with its directory', () => {
    expect(card('PROBE').provenance).toEqual([{ component: 'probe', mark: 'added', addon: PROBE_DIR }]);
  });

  it('marks what the add-on extended, and leaves the repository\'s components unmarked', () => {
    expect(card('GW').provenance).toEqual([
      { component: 'core', mark: 'added' },
      { component: 'intraday-writedown', mark: 'extended' },
      { component: 'probe', mark: 'extended', addon: PROBE_DIR },
    ]);
    expect(badgesFor(card('GW').provenance).map(p => p.addon)).toEqual([undefined, PROBE_DIR]);
    expect(card('RDB').provenance.some(p => p.addon !== undefined)).toBe(false);
  });

  it('says the directory on a badge\'s hover', () => {
    expect(provTitle(card('PROBE').provenance[0])).toBe(`added by probe, an add-on from ${PROBE_DIR}`);
    expect(provTitle(card('IDB').provenance[0])).toBe('added by intraday-writedown');
  });

  it('groups the add-ons apart from the repository\'s components in the highlight menu', () => {
    expect(componentGroups(st)).toEqual({
      repository: ['core', 'intraday-writedown'],
      addons: [{ name: 'probe', dir: PROBE_DIR }],
    });
  });

  it('highlights what the add-on touched', () => {
    const t = touchedBy(v, 'probe');
    expect([...t].filter(id => !id.includes(':')).sort()).toEqual(['GW', 'PROBE']);
    expect(v.links.filter(l => t.has(l.id)).map(l => [l.source, l.target].sort())).toEqual([['GW', 'PROBE']]);
  });
});

describe('a stack without add-ons', () => {
  it('has none to mark, whether stack.json says so or was written before it could', () => {
    const st = iw();
    expect(componentGroups(st)).toEqual({ repository: ['core', 'intraday-writedown'], addons: [] });
    const { addons: _, ...old } = st;
    expect(componentGroups(old)).toEqual({ repository: ['core', 'intraday-writedown'], addons: [] });
    expect(buildView(buildGraph(old as StackJson)).cards.flatMap(c => c.provenance).some(p => p.addon !== undefined)).toBe(false);
    expect(provenance(st.instances[0])).toEqual([{ component: 'core', mark: 'added' }, { component: 'intraday-writedown', mark: 'extended' }]);
  });
});

describe('a refused add-on', () => {
  const refusal = (f: string): Refusal => ({ ...fixture<Omit<Refusal, 'stack'>>(f), stack: iw() });

  it('written against another core major: named, with what must be done and no command', () => {
    const c = refusedCard(refusal('refusal-pin.json'))!;
    expect(c).toMatchObject({
      id: 'refused:envoy-gateway-ra', kind: 'refused', title: 'envoy-gateway-ra', subtitle: 'add-on · refused (pin)',
      refusal: 'pin', addon: true, dir: '/work/envoy-gateway-ra',
      reason: 'written against core 1.0.0; this core is 2.2.0',
      note: 'The add-on must be updated for core 2.2.0.',
    });
    expect(c.fix).toBeUndefined();
    expect(c.lines.join(' ')).toContain('must be updated for core 2.2.0.');
  });

  it('with a stale needs.q: named, with the reason and the resolver\'s command to copy', () => {
    const c = refusedCard(refusal('refusal-stale.json'))!;
    expect(c).toMatchObject({
      id: 'refused:probe', title: 'probe', subtitle: 'add-on · refused (stale)', refusal: 'stale', addon: true,
      reason: './probe.q: its qdoc header has changed since needs.q was generated',
      fix: 'core/scripts/catalog.sh /work/addons/probe',
    });
    expect(c.note).toBeUndefined();
  });

  it('is drawn beside the rest of the stack, which resolved without it', () => {
    const r = refusal('refusal-stale.json');
    const v = buildView(buildGraph(r.stack));
    expect(refusalMarks(v, r)).toEqual({ cards: [], links: [], dangling: [] });
    const c = refusedCard(r)!;
    expect(v.cards.map(x => x.id)).not.toContain(c.id);
    expect(v.cards.filter(x => x.kind === 'instance')).toHaveLength(r.stack.instances.length);
  });

  it('leaves room on the card for every line and for the fix', () => {
    const pin = refusedCard(refusal('refusal-pin.json'))!, stale = refusedCard(refusal('refusal-stale.json'))!;
    expect(pin.lines.every(l => l.length <= 30)).toBe(true);
    expect(cardHeight(pin)).toBe(34 + 10 + 13 * pin.lines.length + 6);
    expect(cardHeight(stale)).toBe(34 + 10 + 13 * stale.lines.length + 59 + 6);
  });

  it('names an add-on directory without a component.q by its directory', () => {
    const c = refusedCard({ kind: 'missing', message: 'extra component directory /work/nothing has no component.q', addon: true, dir: '/work/nothing/', stack: iw() })!;
    expect([c.title, c.subtitle, c.reason]).toEqual(['nothing', 'add-on · refused (missing)', 'extra component directory /work/nothing has no component.q']);
  });

  it('is no card when the refusal names no component', () => {
    expect(refusedCard({ kind: 'port', message: 'm', instances: ['TP', 'HDB'], stack: iw() })).toBeNull();
  });
});

describe('text on a refused card', () => {
  it('wraps at words, and breaks a word longer than a line', () => {
    expect(wrap('written against core 1.0.0; this core is 2.2.0', 30)).toEqual(['written against core 1.0.0;', 'this core is 2.2.0']);
    expect(wrap('see /a/very/long/path/to/an/addon here', 12)).toEqual(['see', '/a/very/long', '/path/to/an/', 'addon here']);
    expect(wrap('', 10)).toEqual([]);
  });
  it('cuts a command to its script and the directory\'s name', () => {
    expect(shortCommand('core/scripts/catalog.sh /work/a/long/way/down/addons/probe', 26)).toBe('catalog.sh …/probe');
    expect(shortCommand('ls', 26)).toBe('ls');
    const cut = shortCommand('one two three four five six seven eight nine ten', 20);
    expect(cut).toHaveLength(20);
    expect(cut).toContain('…');
  });
});
