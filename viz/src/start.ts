// The start page's model (no DOM): what viz/scripts/start.q lists, a composition, and its URL.
//
// A composition is a base (a root stack, the stack viz.sh was started with, or a stack file) plus the components
// and add-ons ticked on top of it, and a scale. Its URL names an add-on by repository and name, never by path:
//   ?stack=<root|local>&c=<component,...>&x=<repository:add-on,...>&scale=<n>
//   ?file=<[repository:]stack file>&c=...&x=...&scale=...
// `edit=1` beside it is the start page with that composition's ticks set.

/** A component or an add-on as the start page lists it: read as text, nothing loaded (viz/scripts/start.q). */
export interface Fact {
  name: string;          // its directory's name
  dir: string;
  purpose: string;       // from its CARD.md or README.md; '' when it has neither
  copies: number;        // directories of the repository that hold it
}
export interface RootStack {
  name: string;
  components: string[];
  scale: number | null;
  knobs: Record<string, string>;
  resolves: boolean | null;          // null: no snapshot
  instances: number | null;
  exposed: string[];
  refusal: { kind: string; message: string } | null;
  command: string;
  vizCommand: string;
}
export interface StackFile { name: string; repo: string | null; components: string[]; addons: string[]; scale: number | null; }
export interface Repo { name: string; path: string; missing: boolean; addons: Fact[]; stackFiles: StackFile[]; }
export interface StartModel {
  core: string;
  readOnly: boolean;
  roots: RootStack[];
  components: Fact[];
  repos: Repo[];
  stackFiles: StackFile[];
}

export interface AddonRef { repo: string; name: string; }
export interface Composition {
  base: string;                      // a root stack or 'local'; '' when a stack file is the base
  file: string;                      // '' or <file> or <repository>:<file>
  components: string[];              // ticked beyond the base
  addons: AddonRef[];
  scale: number | null;              // null: the base's own
}

const NAME = /^[A-Za-z0-9_-]+$/;
const FILE = /^[A-Za-z0-9_-][A-Za-z0-9_.-]*$/;
/** A component's or add-on's name, as it may appear in a URL and on a command line. */
export const validName = (s: string) => NAME.test(s);
/** A repository's or a stack file's name: letters, digits, `.`, `_` and `-`; no `/`, no `..`, no leading dot. */
export const validFileName = (s: string) => FILE.test(s) && !s.includes('..');

/** A word quoted for a shell, only when it must be (as viz.sh quotes the commands it offers). */
export const shq = (s: string) => (/^[A-Za-z0-9_./,:=@%+-]+$/.test(s) ? s : `'${s.replace(/'/g, `'\\''`)}'`);

const list = (s: string | null) => (s ?? '').split(',').map(x => x.trim()).filter(Boolean);
const uniq = <T>(xs: T[], key: (x: T) => string = String) => xs.filter((x, i) => xs.findIndex(y => key(y) === key(x)) === i);
const refKey = (a: AddonRef) => `${a.repo}:${a.name}`;

/** The query string of a composition (no leading `?`). Names are safe as they are, so the URL stays readable. */
export function encodeComposition(c: Composition): string {
  const p = [c.file ? `file=${c.file}` : `stack=${c.base}`];
  if (c.components.length) p.push(`c=${c.components.join(',')}`);
  if (c.addons.length) p.push(`x=${c.addons.map(refKey).join(',')}`);
  if (c.scale !== null) p.push(`scale=${c.scale}`);
  return p.join('&');
}

/** The composition a query string names, or null when it names none or anything in it is not a usable name. */
export function decodeComposition(search: string | URLSearchParams): Composition | null {
  const q = typeof search === 'string' ? new URLSearchParams(search) : search;
  const base = q.get('stack') ?? '', file = q.get('file') ?? '';
  if (!base === !file) return null;                               // one base, exactly
  if (base && !validName(base)) return null;
  if (file) {
    const parts = file.split(':');
    if (parts.length > 2 || !parts.every(validFileName)) return null;
  }
  const components = uniq(list(q.get('c')));
  if (!components.every(validName)) return null;
  const addons: AddonRef[] = [];
  for (const x of list(q.get('x'))) {
    const i = x.indexOf(':');
    const a = { repo: x.slice(0, Math.max(i, 0)), name: x.slice(i + 1) };
    if (i < 1 || !validFileName(a.repo) || !validName(a.name)) return null;
    addons.push(a);
  }
  const s = q.get('scale');
  if (s !== null && !/^[1-9][0-9]{0,2}$/.test(s)) return null;
  return { base, file, components, addons: uniq(addons, refKey), scale: s === null ? null : Number(s) };
}

export const stackUrl = (c: Composition) => `?${encodeComposition(c)}`;
export const editUrl = (c: Composition) => `?edit=1&${encodeComposition(c)}`;

/** Add-on names that need their repository beside them: held by two repositories, or also a repository component. */
export function sharedNames(m: Pick<StartModel, 'components' | 'repos'>): Set<string> {
  const seen = new Map<string, number>();
  for (const c of m.components) seen.set(c.name, 1);
  for (const r of m.repos) for (const a of r.addons) seen.set(a.name, (seen.get(a.name) ?? 0) + 1);
  return new Set([...seen].filter(([, n]) => n > 1).map(([k]) => k));
}

/** A composition's title, by its parts: `iw + envoy-gateway-ra + dashboards`. `shared` add-ons carry their repository. */
export function compositionTitle(c: Composition, shared: Set<string> = new Set()): string {
  const base = c.file ? c.file.split(':').pop()! : c.base;
  return [base, ...c.components, ...c.addons.map(a => (shared.has(a.name) ? refKey(a) : a.name))].join(' + ');
}

/** A stack file's name in a URL: `<file>`, or `<repository>:<file>`. */
export const fileKey = (f: Pick<StackFile, 'name' | 'repo'>) => (f.repo ? `${f.repo}:${f.name}` : f.name);
export const allStackFiles = (m: StartModel): StackFile[] => [...m.stackFiles, ...m.repos.flatMap(r => r.stackFiles)];

/** What the session's own stack (viz.sh -c/-x/-m/-f) holds, as /api/info.json says. */
export interface LocalStack { components: string[]; addons: string[]; scale: string; file: string; }

/** The components a composition's base already holds: ticked and fixed on the start page. */
export function baseComponents(m: StartModel, c: Pick<Composition, 'base' | 'file'>, local?: LocalStack | null): string[] {
  if (c.file) return allStackFiles(m).find(f => fileKey(f) === c.file)?.components ?? [];
  if (c.base === 'local') return local?.components ?? [];
  return m.roots.find(r => r.name === c.base)?.components ?? [];
}
/** The base's own scale, which the scale box shows until another is typed. */
export function baseScale(m: StartModel, c: Pick<Composition, 'base' | 'file'>, local?: LocalStack | null): number | null {
  if (c.file) return allStackFiles(m).find(f => fileKey(f) === c.file)?.scale ?? null;
  if (c.base === 'local') return local?.scale ? Number(local.scale) : null;
  return m.roots.find(r => r.name === c.base)?.scale ?? null;
}

/** A composition as the start page keeps it: nothing the base already holds, each tick once. */
export function normalize(m: StartModel, c: Composition, local?: LocalStack | null): Composition {
  const fixed = new Set(baseComponents(m, c, local));
  return { ...c, components: uniq(c.components).filter(x => !fixed.has(x)), addons: uniq(c.addons, refKey),
           scale: c.scale !== null && c.scale === baseScale(m, c, local) ? null : c.scale };
}

/** One line of what is known about a root stack, from its snapshot. */
export function rootFacts(r: RootStack): string {
  if (r.resolves === null) return 'no snapshot';
  const n = r.instances === null ? '' : `${r.instances} instance${r.instances === 1 ? '' : 's'}`;
  const x = r.exposed.length ? `exposes ${r.exposed.join(', ')}` : 'exposes nothing';
  return [n, x, ...(r.scale !== null ? [`scale ${r.scale}`] : []), ...Object.entries(r.knobs).map(([k, v]) => `${k}=${v}`)].filter(Boolean).join(' · ');
}

/** The start page of a site that carries no start.json (a dev server over resolve-stacks.sh): the stacks by name only. */
export function fallbackModel(names: string[]): StartModel {
  return {
    core: '', readOnly: true, components: [], repos: [], stackFiles: [],
    roots: names.map(name => ({ name, components: [], scale: null, knobs: {}, resolves: null, instances: null, exposed: [], refusal: null, command: '', vizCommand: '' })),
  };
}
