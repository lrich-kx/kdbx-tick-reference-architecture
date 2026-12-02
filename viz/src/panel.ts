// The side panel: what is selected, in words.

import type { Card, Link, View } from './view';
import type { Instance, StackJson, Units } from './types';
import type { NeedEdge } from './model';

export const h = <K extends keyof HTMLElementTagNameMap>(tag: K, attrs: Record<string, string> = {}, ...kids: (Node | string)[]) => {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, v);
  e.append(...kids);
  return e;
};

const FLOW_WORDS: Record<string, string> = {
  pull: 'data from the provider to the needer',
  push: 'data from the needer to the provider',
  both: 'data both ways',
  register: 'registration only, no data',
};
const MARK_WORDS = { added: 'added by', replaced: 'replaced by', extended: 'extended by' };

export interface PanelCtx {
  stack: StackJson;
  view: View;
  selectLink(id: string): void;
  selectCard(id: string): void;
  toggleGroup(role: string): void;
  openFile(path: string, from: string): void;
  units?: Units;            // in the deployment view: what the renderer made of each instance
}

const button = (label: string, onClick: () => void, cls = 'linkish') => {
  const b = h('button', { class: cls, type: 'button' }, label);
  b.onclick = onClick;
  return b;
};
const relHome = (p: string) => p.replace(/^\$\{?RA_HOME\}?\//, '');

function needsSection(edges: NeedEdge[]) {
  return edges.flatMap(e => e.needs).map(n => h('section', { class: `need flow-${n.flow}` },
    h('div', { class: 'need-head' },
      h('code', {}, `${n.needer} ${n.flag}`), ' needs ', h('code', {}, n.capability), ' from ', h('code', {}, n.provider)),
    h('div', { class: 'need-flow' }, h('span', { class: `flow-chip flow-${n.flow}` }, n.flow), ' ', FLOW_WORDS[n.flow]),
    h('p', { class: 'need-meaning' }, n.meaning)));
}

export function linkPanel(l: Link, ctx: PanelCtx): HTMLElement {
  if (l.kind !== 'need') {
    const d = l.dir!;
    const who = l.kind === 'write' ? l.source : l.target;
    return h('div', { class: 'panel-body' },
      h('h2', {}, `${who} ${l.kind === 'write' ? 'writes' : 'reads'} ${d.settings[0]}`),
      h('p', { class: 'panel-sub' }, relHome(d.path)),
      h('p', {}, l.kind === 'write'
        ? 'A writer may write this directory. Every writer of one directory runs the same code, which decides which of them writes when.'
        : 'A reader reads what the directory\'s writers write and never writes it.'),
      button(`Open ${d.settings[0]}`, () => ctx.selectCard(d.id)));
  }
  const n = l.edges.reduce((k, e) => k + e.needs.length, 0);
  return h('div', { class: 'panel-body' },
    h('h2', {}, `${l.source} — ${l.target}`),
    h('p', { class: 'panel-sub' }, `${n} need${n > 1 ? 's' : ''} on this edge`),
    ...needsSection(l.edges));
}

/** The command line, each flag that fills a need a button to that need's edge. */
function commandLine(i: Instance, ctx: PanelCtx) {
  const linkFor = new Map<string, string>();
  for (const l of ctx.view.links) for (const e of l.edges) for (const n of e.needs) if (n.needer === i.name) linkFor.set(n.flag, l.id);
  const pre = h('pre', { class: 'cmd' });
  i.cmd.forEach((t, k) => {
    if (k) pre.append(' ');
    const id = linkFor.get(t);
    pre.append(id ? button(t, () => ctx.selectLink(id), 'flag') : t);
  });
  return pre;
}

/** The files an instance loads, in order: its script, then its extension files. */
export function filesOf(i: Instance): string[] {
  const script = i.cmd.find(t => t.endsWith('.q'));
  return [...(script ? [script] : []), ...i.load].map(relHome);
}

function instanceBody(i: Instance, ctx: PanelCtx, files: string[]) {
  const env = ctx.stack.env;
  const ready = i.ready && i.ready.length ? `${i.ready[0]}: ${i.ready[1]}` : 'listening on its port';
  return [
    h('h3', {}, 'Components'),
    h('ul', { class: 'prov-list' }, ...i.from.map((c, k) =>
      h('li', {}, `${MARK_WORDS[k === 0 ? (i.replaces ? 'replaced' : 'added') : 'extended']} `, h('strong', {}, c),
        k === 0 && i.replaces ? ` (replacing ${i.replaces}'s ${i.role})` : ''))),
    ...unitSection(i, ctx),
    h('h3', {}, 'Command line'),
    commandLine(i, ctx),
    h('h3', {}, 'Files, in load order'),
    h('ol', { class: 'files' }, ...files.map(f => h('li', {}, button(f, () => ctx.openFile(f, i.name))))),
    h('h3', {}, 'Settings it reads'),
    (i.settings ?? []).length
      ? h('table', { class: 'settings' }, ...(i.settings ?? []).map(s => h('tr', {}, h('th', {}, s), h('td', {}, env[s] ?? ''))))
      : h('p', { class: 'muted' }, 'None declared.'),
    h('h3', {}, 'Ready when'),
    h('p', {}, h('code', {}, ready)),
  ];
}

function unitSection(i: Instance, ctx: PanelCtx) {
  const u = ctx.units?.units.find(x => x.instance === i.name);
  if (!u) return [];
  const rows: [string, string][] = [['kind', u.kind], ['name', u.unit]];
  if (u.group) rows.push(['group', u.group]);
  if (u.image) rows.push(['image', u.image]);
  rows.push(['ports', u.ports.length ? u.ports.join(', ') : 'none published']);
  if (u.serviceType) rows.push(['Service type', u.serviceType]);
  if (u.replicas !== undefined) rows.push(['replicas', String(u.replicas)]);
  return [h('h3', {}, `${ctx.units!.target} unit`), h('table', { class: 'settings' }, ...rows.map(([k, v]) => h('tr', {}, h('th', {}, k), h('td', {}, v))))];
}

export function cardPanel(c: Card, ctx: PanelCtx, filesFor: (i: Instance) => string[] = filesOf): HTMLElement {
  if (c.kind === 'dir') {
    const d = c.dir;
    const list = (xs: string[]) => xs.length ? h('ul', {}, ...xs.map(x => h('li', {}, button(x, () => ctx.selectCard(cardIdOf(ctx.view, x)))))) : h('p', { class: 'muted' }, 'None.');
    return h('div', { class: 'panel-body' },
      h('h2', {}, c.title),
      h('p', { class: 'panel-sub' }, `${c.subtitle} · ${relHome(d.path)}`),
      h('table', { class: 'settings' }, ...c.rows.map(r => h('tr', {}, h('th', {}, r.label), h('td', {}, r.value)))),
      d.settings.length > 1 ? h('p', {}, `Also named by ${d.settings.slice(1).join(', ')}.`) : '',
      h('h3', {}, 'Writers'), list(d.writers),
      h('h3', {}, 'Readers'), list(d.readers));
  }
  if (c.kind === 'group') {
    const first = c.instances[0];
    return h('div', { class: 'panel-body' },
      h('h2', {}, c.title),
      h('p', { class: 'panel-sub' }, `${c.members.length} instance${c.members.length > 1 ? 's' : ''} of role ${c.role}`),
      button(`Expand ${c.role}`, () => ctx.toggleGroup(c.role), 'action'),
      h('h3', {}, 'Instances'),
      h('ul', {}, ...c.instances.map(i => h('li', {}, h('code', {}, i.name), ` port ${i.token}`))),
      h('p', { class: 'muted' }, `What follows is ${first.name}'s; the others differ only in their ports and pairs.`),
      ...instanceBody(first, ctx, filesFor(first)));
  }
  if (c.kind === 'missing') {
    return h('div', { class: 'panel-body' }, h('h2', {}, c.title), h('p', { class: 'refused' }, c.subtitle));
  }
  const i = c.instance;
  const scaled = i.index !== undefined && i.role.endsWith('_N');
  return h('div', { class: 'panel-body' },
    h('h2', {}, i.name),
    h('p', { class: 'panel-sub' }, `role ${i.role} · port ${i.token} · ${i.expose}`),
    scaled ? button(`Collapse ${i.role}`, () => ctx.toggleGroup(i.role), 'action') : '',
    ...instanceBody(i, ctx, filesFor(i)));
}

export const cardIdOf = (v: View, instance: string) =>
  v.cards.find(c => c.id === instance || (c.kind === 'group' && c.members.includes(instance)))?.id ?? instance;

export function emptyPanel(): HTMLElement {
  return h('div', { class: 'panel-body panel-empty' },
    h('p', {}, 'Click an instance for its command line and files, an edge for the needs it carries, or a shared directory for its writers and readers.'),
    h('p', {}, 'A stacked card is a scaled role: click it, then Expand, to see each instance.'));
}
