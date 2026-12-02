// stack.json -> the graph the stack view draws: instances, and one need edge per pair of instances.
//
// A need names a capability, not an instance, so which provider fills it comes from the needer's command line:
// the value after the need's flag holds the providers' ports (one, or a comma-separated list for a need that
// takes every provider), with a -<x>Host flag beside it when instances run as services.

import type { Capability, Flow, Instance, StackJson } from './types';

export interface Need {
  needer: string;
  provider: string;
  flag: string;
  capability: string;
  flow: Flow;
  meaning: string;
}

export interface NeedEdge {
  id: string;
  a: string;            // the needer of the edge's first need
  b: string;            // the other instance
  needs: Need[];
  flows: Flow[];        // distinct, in the order the needs list them
  dataTo: string[];     // the instances data arrives at along this edge; empty for a register-only edge
}

export interface InstanceNode {
  name: string;
  role: string;
  inst: Instance;
}

/** A shared directory: the settings that name one path, and the instances that write and read it. */
export interface Dir {
  id: string;
  settings: string[];   // every setting naming this path, the first as its name
  path: string;
  writers: string[];
  readers: string[];    // readers that do not also write it
}

export interface Graph {
  stack: StackJson;
  instances: InstanceNode[];
  needEdges: NeedEdge[];
  dirs: Dir[];
}

const flagValue = (cmd: string[], flag: string): string | undefined => {
  const i = cmd.indexOf(flag);
  return i >= 0 && i + 1 < cmd.length ? cmd[i + 1] : undefined;
};

// the ports in a flag's value: "5011", "5041,5044", "rp,5019" (a token's port is the digits after its last comma)
const portsIn = (v: string): number[] =>
  v.split(',').map(s => s.trim()).filter(s => /^\d+$/.test(s)).map(Number);

const hostFlag = (flag: string) => flag.replace(/Port$/, 'Host');

/** The instances that fill one need, read from the needer's command line. */
export function providersOf(needer: Instance, flag: string, cap: Capability, byName: Map<string, Instance>): Instance[] {
  const provs = cap.providers.map(p => byName.get(p)).filter((p): p is Instance => !!p);
  const v = flagValue(needer.cmd, flag);
  if (v === undefined) return [];                                        // an optional need nothing fills
  const ports = new Set(portsIn(v));
  let hit = provs.filter(p => ports.has(p.port));
  const host = flagValue(needer.cmd, hostFlag(flag));
  if (hit.length > 1 && host !== undefined) {
    const hosts = new Set(host.split(','));
    hit = hit.filter(p => hosts.has(p.svc ?? '') || hosts.has(p.host ?? ''));
  }
  if (hit.length === 0 && provs.length === 1) hit = provs;
  return hit;
}

const dataArrivesAt = (n: Need): string[] =>
  n.flow === 'pull' ? [n.needer] : n.flow === 'push' ? [n.provider] : n.flow === 'both' ? [n.needer, n.provider] : [];

export function buildGraph(stack: StackJson): Graph {
  const byName = new Map(stack.instances.map(i => [i.name, i]));
  const instances: InstanceNode[] = stack.instances.map(i => ({ name: i.name, role: i.role, inst: i }));

  const edges = new Map<string, NeedEdge>();
  for (const cap of stack.capabilities) {
    cap.neededBy.forEach((nb, k) => {
      const [neederName, flag] = nb.split(' ');
      const needer = byName.get(neederName);
      if (!needer) return;
      const flow: Flow = cap.flow?.[k] ?? 'pull';
      for (const p of providersOf(needer, flag, cap, byName)) {
        if (p.name === needer.name) continue;
        const need: Need = { needer: needer.name, provider: p.name, flag, capability: cap.capability, flow, meaning: cap.meaning };
        const key = [needer.name, p.name].sort().join('|');
        let e = edges.get(key);
        if (!e) { e = { id: `need:${key}`, a: needer.name, b: p.name, needs: [], flows: [], dataTo: [] }; edges.set(key, e); }
        e.needs.push(need);
        if (!e.flows.includes(flow)) e.flows.push(flow);
        for (const d of dataArrivesAt(need)) if (!e.dataTo.includes(d)) e.dataTo.push(d);
      }
    });
  }
  return { stack, instances, needEdges: [...edges.values()], dirs: buildDirs(stack) };
}

function buildDirs(stack: StackJson): Dir[] {
  const byPath = new Map<string, Dir>();
  const at = (setting: string) => {
    const path = stack.env[setting] ?? setting;
    let d = byPath.get(path);
    if (!d) { d = { id: `dir:${setting}`, settings: [], path, writers: [], readers: [] }; byPath.set(path, d); }
    if (!d.settings.includes(setting)) d.settings.push(setting);
    return d;
  };
  for (const i of stack.instances) for (const s of i.writes ?? []) { const d = at(s); if (!d.writers.includes(i.name)) d.writers.push(i.name); }
  for (const i of stack.instances) for (const s of i.reads ?? []) {
    const d = at(s);
    if (!d.writers.includes(i.name) && !d.readers.includes(i.name)) d.readers.push(i.name);
  }
  return [...byPath.values()];
}
