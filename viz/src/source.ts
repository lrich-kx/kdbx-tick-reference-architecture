// Where stacks come from. The static pages read the files resolve-stacks.sh wrote beside the app; viz.sh serves
// the same shapes under api/, resolving on request.

import type { StackJson } from './types';

export type Loaded = { kind: 'stack'; name: string; stack: StackJson } | { kind: 'refused'; name: string; message: string };

export interface Source {
  list(): Promise<string[]>;
  load(name: string): Promise<Loaded>;
}

export const staticSource = (base = 'stacks'): Source => ({
  async list() {
    const r = await fetch(`${base}/index.json`);
    return r.ok ? r.json() : [];
  },
  async load(name) {
    const r = await fetch(`${base}/${encodeURIComponent(name)}/stack.json`);
    if (r.ok && (r.headers.get('content-type') ?? '').includes('json')) return { kind: 'stack', name, stack: await r.json() };
    const t = await fetch(`${base}/${encodeURIComponent(name)}/refused.txt`);
    return { kind: 'refused', name, message: t.ok ? await t.text() : `no stack named ${name}` };
  },
});
