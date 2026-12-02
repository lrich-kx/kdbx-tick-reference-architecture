import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { buildGraph } from '../src/model';
import { buildView } from '../src/view';
import { deployView, refusalMarks } from '../src/deploy';
import type { Refusal, StackJson, Units } from '../src/types';

const read = <T>(p: string): T => JSON.parse(readFileSync(new URL(`../public/stacks/${p}`, import.meta.url), 'utf8'));

describe('deployment view', () => {
  const at = (target: string) => {
    const s = read<StackJson>(`iw/deploy/${target}/stack.json`);
    const u = read<Units>(`iw/deploy/${target}/units.json`);
    return deployView(buildView(buildGraph(s)), u);
  };

  it('puts each instance in its unit', () => {
    const d = at('systemd');
    const tp = d.view.cards.find(c => c.id === 'TP')!;
    expect(tp.rows[0]).toEqual({ label: 'unit', value: 'kdbx-tick-tp.service' });
    expect(d.frame).toEqual({ label: 'systemd target kdbx-tick.target', kind: 'unit' });
  });

  it('shows a published port and a Service type on what is exposed', () => {
    const helm = at('helm');
    const gw = helm.view.cards.find(c => c.id === 'GW')!;
    expect(gw.rows).toContainEqual({ label: 'service', value: 'LoadBalancer :5013' });
    expect(helm.frame.label).toBe('Helm release kdbx-tick');
    const tp = helm.view.cards.find(c => c.id === 'TP')!;
    expect(tp.rows[0]).toEqual({ label: 'Deployment', value: 'tp' });
  });

  it('draws each shared directory as the volume behind it', () => {
    const helm = at('helm');
    const hdb = helm.view.cards.find(c => c.kind === 'dir' && c.dir.settings.includes('HDB_DIR'))!;
    expect(hdb.title).toBe('hdb');
    expect(hdb.subtitle).toBe('PVC · HDB_DIR');
    expect(hdb.rows).toContainEqual({ label: 'claim', value: 'kdbx-tick-hdb' });
    expect(hdb.rows).toContainEqual({ label: 'access', value: 'ReadWriteOnce · 10Gi' });
    const compose = at('compose').view.cards.find(c => c.kind === 'dir' && c.dir.settings.includes('HDB_DIR'))!;
    expect(compose.subtitle).toBe('named volume · HDB_DIR');
  });

  it('keeps the stack view\'s edges', () => {
    const s = read<StackJson>('iw/deploy/compose/stack.json');
    const v = buildView(buildGraph(s));
    expect(at('compose').view.links.map(l => l.id).sort()).toEqual(v.links.map(l => l.id).sort());
  });
});

describe('refusals', () => {
  const s = read<StackJson>('iw/stack.json');
  const v = buildView(buildGraph(s));

  it('marks both writers\' edges into the directory they share', () => {
    const r: Refusal = { kind: 'writers', message: 'm', instances: ['RDB', 'CHAINED_RDB'], setting: 'HDB_DIR', stack: s };
    const m = refusalMarks(v, r);
    expect(m.links).toContain('write:RDB|dir:HDB_DIR');
    expect(m.cards).toEqual(expect.arrayContaining(['RDB', 'CHAINED_RDB', 'dir:HDB_DIR']));
  });

  it('adds a dangling need for an unmet one', () => {
    const r: Refusal = { kind: 'unmet', message: 'm', instances: ['GW'], capability: 'router', flag: '-qrPort', stack: s };
    const m = refusalMarks(v, r);
    expect(m.dangling).toEqual([{ from: 'GW', label: '-qrPort needs router' }]);
    expect(m.cards).toContain('GW');
  });

  it('marks the instances of any other kind', () => {
    const r: Refusal = { kind: 'port', message: 'm', instances: ['TP', 'HDB'], stack: s };
    expect(refusalMarks(v, r).cards.sort()).toEqual(['HDB', 'TP']);
  });
});
