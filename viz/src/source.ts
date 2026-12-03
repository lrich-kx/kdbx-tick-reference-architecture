// Where stacks come from. The static pages read the files resolve-stacks.sh wrote beside the app, under
// stacks/<name>/, and start.json (the start page's model); viz.sh serves the same layout and adds api/ for the
// start page's model, resolving a composition, the add-on repositories and saving a stack file.

import type { Refusal, StackJson, Units } from './types';
import { encodeComposition, type Composition, type LocalStack, type StartModel } from './start';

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
export interface Info {
  available: string[];                                  // the repository's attachable components
  local: LocalStack | null;                             // the stack the command line named, at ?stack=local
  configDir: string;
  repos: { name: string; path: string }[];              // the registered add-on repositories
  startError: string;                                   // why the repositories could not be listed, or ""
  live?: { port: number; token: string; runner: string };
}
/** What /api/open resolved: the directory under stacks/ and the composition as viz.sh ran it. */
export interface Opened {
  id: string; resolved: boolean; components: string[]; addons: string[]; scale: string; file: string; envfile: string;
  stackCommand: string; vizCommand: string;
}
/** `stackCommand` starts the saved file's stack: the file holds every setting the page's stack had, viz.sh -e's too. */
export type Saved = { ok: true; name: string; file: string; stackCommand: string } | { ok: false; exists: boolean; file?: string; message: string };

export interface Source {
  list(): Promise<string[]>;
  load(name: string): Promise<Loaded>;
  sources(name: string): Promise<Sources | null>;
  targets(name: string): Promise<string[]>;
  /** viz.sh only: whether the sources or the deployment views are still coming (it answers with the stack view first). */
  pending(name: string, what?: 'sources' | 'deploy'): Promise<boolean>;
  deployment(name: string, target: string): Promise<{ stack: StackJson; units: Units } | null>;
  info(): Promise<Info | null>;
  /** The start page's model: viz.sh's, else the site's start.json, else null. */
  start(refresh?: boolean): Promise<StartModel | null>;
  /** viz.sh only: resolve a composition; throws with the server's words when it cannot. */
  open(c: Composition): Promise<Opened>;
  register(path: string, name: string): Promise<string>;
  remove(name: string): Promise<void>;
  save(c: Composition, name: string, repo: string, overwrite: boolean): Promise<Saved>;
}

const json = async <T>(url: string, init?: RequestInit): Promise<T | null> => {
  try {
    const r = await fetch(url, init);
    return r.ok && (r.headers.get('content-type') ?? '').includes('json') ? ((await r.json()) as T) : null;
  } catch { return null; }
};
// a request that changes state: JSON, from this page (the server takes it from no other origin)
const post = (url: string, body: unknown) =>
  fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
// a GET that makes the server write or run registered code: it takes one only with this header, which a page of
// another site cannot send without a preflight the server never answers
const MINE = { headers: { 'X-Viz': '1' } };
const words = async (r: Response) => (await r.text()).trim() || `${r.status}`;

export const pickSource = (base = 'stacks'): Source => {
  const cache = new Map<string, Promise<Sources | null>>();
  let served: Promise<Info | null> | null = null;         // viz.sh answers api/info.json; a static site does not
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
    async pending(name, what = 'deploy') {
      const r = await fetch(`${base}/${encodeURIComponent(name)}/${what}-pending`, { cache: 'no-store' }).catch(() => null);
      return !!r && r.ok;
    },
    async deployment(name, target) {
      const d = `${base}/${encodeURIComponent(name)}/deploy/${encodeURIComponent(target)}`;
      const [stack, units] = await Promise.all([json<StackJson>(`${d}/stack.json`), json<Units>(`${d}/units.json`)]);
      return stack && units ? { stack, units } : null;
    },
    sources(name) {
      if (!cache.has(name)) {
        const p = json<Sources>(`${base}/${encodeURIComponent(name)}/sources.json`);
        cache.set(name, p);
        p.then(x => { if (!x) cache.delete(name); });       // not there yet (viz.sh writes it after the open): ask again next time
      }
      return cache.get(name)!;
    },
    info() { served = json<Info>('api/info.json'); return served; },
    async start(refresh = false) {
      // a static site has no api/: its model is the start.json the catalog step committed
      if (!(await (served ?? this.info()))) return json<StartModel>('start.json');
      return (await (refresh ? json<StartModel>('api/start.json?refresh=1', MINE) : json<StartModel>('api/start.json'))) ?? (await json<StartModel>('start.json'));
    },
    async open(c) {
      const r = await fetch(`api/open?${encodeComposition(c)}`, MINE);
      if (!r.ok) throw new Error(await words(r));
      return (await r.json()) as Opened;
    },
    async register(path, name) {
      const r = await post('api/repos', { path, name });
      if (!r.ok) throw new Error(await words(r));
      return ((await r.json()) as { name: string }).name;
    },
    async remove(name) {
      const r = await post('api/repos/remove', { name });
      if (!r.ok) throw new Error(await words(r));
    },
    async save(c, name, repo, overwrite) {
      const r = await post('api/save', {
        stack: c.base, file: c.file, c: c.components.join(','), x: c.addons.map(a => `${a.repo}:${a.name}`).join(','),
        scale: c.scale === null ? '' : String(c.scale), name, repo, overwrite,
      });
      if (r.ok) return (await r.json()) as Saved;
      if ((r.headers.get('content-type') ?? '').includes('json')) {
        const j = (await r.json()) as { exists?: boolean; file?: string };
        return { ok: false, exists: !!j.exists, file: j.file, message: '' };
      }
      return { ok: false, exists: false, message: await words(r) };
    },
  };
};
