// Where stacks come from. The static pages read the files resolve-stacks.sh wrote beside the app, under
// stacks/<name>/; viz.sh serves the same layout and adds api/ for re-resolving with other components.

import type { Refusal, StackJson, Units } from './types';

export type Loaded = { kind: 'stack'; name: string; stack: StackJson } | { kind: 'refused'; name: string; message: string; refusal: Refusal | null };

export interface QdocParam { flag: string; type: string; optional: boolean; doc: string; needs: { capability: string; pair: boolean; nowait: boolean; flow: string } | null; }
export interface Qdoc {
  fileoverview: string;
  params: QdocParam[];
  env: { setting: string; meaning: string }[];
  capability: { name: string; meaning: string }[];
  functions: { name: string; doc: string; line: number }[];
}
export interface Sources {
  files: Record<string, { source: string; qdoc: Qdoc }>;
  instances: Record<string, string[]>;
}

/** What viz.sh says about itself; absent on the static pages. */
export interface Info { components: string[]; available: string[]; extra: string[]; live?: { port: number; token: string; runner: string }; }

export interface Source {
  list(): Promise<string[]>;
  load(name: string): Promise<Loaded>;
  sources(name: string): Promise<Sources | null>;
  targets(name: string): Promise<string[]>;
  deployment(name: string, target: string): Promise<{ stack: StackJson; units: Units } | null>;
  info(): Promise<Info | null>;
  resolve(components: string[]): Promise<void>;
}

const json = async <T>(url: string): Promise<T | null> => {
  try {
    const r = await fetch(url);
    return r.ok && (r.headers.get('content-type') ?? '').includes('json') ? ((await r.json()) as T) : null;
  } catch { return null; }
};

export const pickSource = (base = 'stacks'): Source => {
  const cache = new Map<string, Promise<Sources | null>>();
  return {
    async list() { return (await json<string[]>(`${base}/index.json`)) ?? []; },
    async load(name) {
      const s = await json<StackJson>(`${base}/${encodeURIComponent(name)}/stack.json`);
      if (s) return { kind: 'stack', name, stack: s };
      const t = await fetch(`${base}/${encodeURIComponent(name)}/refused.txt`).catch(() => null);
      const refusal = await json<Refusal>(`${base}/${encodeURIComponent(name)}/refusal.json`);
      return { kind: 'refused', name, message: refusal?.message ?? (t && t.ok ? await t.text() : `no stack named ${name}`), refusal };
    },
    async targets(name) { return (await json<string[]>(`${base}/${encodeURIComponent(name)}/deploy/index.json`)) ?? []; },
    async deployment(name, target) {
      const d = `${base}/${encodeURIComponent(name)}/deploy/${encodeURIComponent(target)}`;
      const [stack, units] = await Promise.all([json<StackJson>(`${d}/stack.json`), json<Units>(`${d}/units.json`)]);
      return stack && units ? { stack, units } : null;
    },
    sources(name) {
      if (!cache.has(name)) cache.set(name, json<Sources>(`${base}/${encodeURIComponent(name)}/sources.json`));
      return cache.get(name)!;
    },
    info: () => json<Info>('api/info.json'),
    async resolve(components) {
      const r = await fetch(`api/resolve?components=${encodeURIComponent(components.join(','))}`);
      cache.clear();
      if (!r.ok) throw new Error(await r.text());
    },
  };
};
