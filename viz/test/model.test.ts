import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { buildGraph } from '../src/model';
import type { StackJson } from '../src/types';

const load = (s: string): StackJson =>
  JSON.parse(readFileSync(new URL(`../public/stacks/${s}/stack.json`, import.meta.url), 'utf8'));

const edge = (g: ReturnType<typeof buildGraph>, a: string, b: string) =>
  g.needEdges.find(e => (e.a === a && e.b === b) || (e.a === b && e.b === a));

describe('shared directories', () => {
  const iw = buildGraph(load('iw'));
  const dir = (s: string) => iw.dirs.find(d => d.settings.includes(s))!;

  it('is one node per directory any instance writes or reads', () => {
    expect(iw.dirs.map(d => d.settings[0]).sort()).toEqual(['HDB_DIR', 'IDB_DIR', 'TPLOG_DIR']);
  });

  it('knows its writers and readers', () => {
    expect(dir('HDB_DIR').writers).toEqual(['RDB']);
    expect(dir('HDB_DIR').readers.sort()).toEqual(['CHAINED_RDB', 'HDB', 'IDB']);
    expect(dir('TPLOG_DIR').writers).toEqual(['TP']);
    expect(dir('IDB_DIR').writers).toEqual(['RDB']);
  });

  it('carries the directory\'s path from the stack\'s settings', () => {
    expect(dir('HDB_DIR').path).toBe(load('iw').env.HDB_DIR);
  });

  it('has none on a stack whose instances declare no directories', () => {
    expect(buildGraph({ ...load('core'), instances: load('core').instances.map(i => ({ ...i, writes: undefined, reads: undefined })) }).dirs).toEqual([]);
  });
});

describe('need edges', () => {
  const core = buildGraph(load('core'));

  it('has one node per instance', () => {
    expect(core.instances.map(n => n.name).sort()).toEqual(['FH', 'GW', 'HDB', 'RDB', 'RTE', 'TP']);
  });

  it('gives each need its provider from the port on the needer\'s command line', () => {
    const e = edge(core, 'RDB', 'TP')!;
    expect(e.needs).toEqual([
      expect.objectContaining({ needer: 'RDB', provider: 'TP', flag: '-tpPort', capability: 'tickerplant', flow: 'pull' }),
    ]);
  });

  it('carries the flow of each need, and where data arrives', () => {
    expect(edge(core, 'FH', 'TP')!.flows).toEqual(['push']);
    expect(edge(core, 'FH', 'TP')!.dataTo).toEqual(['TP']);
    expect(edge(core, 'RDB', 'TP')!.dataTo).toEqual(['RDB']);
    expect(edge(core, 'RTE', 'TP')!.dataTo.sort()).toEqual(['RTE', 'TP']);
    expect(edge(core, 'HDB', 'TP')!.flows).toEqual(['register']);
    expect(edge(core, 'HDB', 'TP')!.dataTo).toEqual([]);
  });

  it('is one edge per pair of instances, listing every need on it', () => {
    const gw = core.needEdges.filter(e => e.a === 'GW' || e.b === 'GW');
    expect(gw.map(e => [e.a, e.b].sort().join('-')).sort()).toEqual(['GW-HDB', 'GW-RDB']);
  });

  it('puts the capability\'s meaning on each need', () => {
    expect(edge(core, 'RDB', 'TP')!.needs[0].meaning).toMatch(/accepts publishes/);
  });

  it('matches every need in the capability map to an edge', () => {
    for (const s of ['core', 'iw', 'qs2', 'dm']) {
      const st = load(s), g = buildGraph(st);
      const filled = g.needEdges.flatMap(e => e.needs).map(n => `${n.needer} ${n.flag}`).sort();
      const declared = st.capabilities.flatMap(c => c.neededBy)
        .filter(nb => { const [i, f] = nb.split(' '); return st.instances.find(x => x.name === i)!.cmd.includes(f); });
      expect(new Set(filled)).toEqual(new Set(declared));
    }
  });

  it('picks the paired provider among many (each QP\'s own replicas)', () => {
    const qs2 = buildGraph(load('qs2'));
    expect(edge(qs2, 'QP_0', 'RDB_0')).toBeDefined();
    expect(edge(qs2, 'QP_0', 'RDB_1')).toBeUndefined();
    expect(edge(qs2, 'QP_1', 'HDB_1')!.needs[0].capability).toBe('hdb-replica');
  });
});
