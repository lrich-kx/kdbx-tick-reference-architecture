// The stack page's header: a breadcrumb, `KDB-X Stacks › <composition> ▾`. The first crumb is the start page; the second
// is the composition, and opens a menu of the stacks to switch to (the root stacks, the command line's, the saved stack
// files) with editing this composition and composing another. Under --live the page draws the stack that runs, so
// there is nothing to switch to and nowhere else to go: the crumbs are plain text.

import { h } from './panel';
import { allStackFiles, editUrl, fileKey, stackUrl, type Composition, type StartModel } from './start';

const bare = (c: Partial<Composition>): Composition => ({ base: '', file: '', components: [], addons: [], scale: null, ...c });
const same = (a: Composition, b: Composition) => stackUrl(a) === stackUrl(b);

export interface CrumbCtx { comp: Composition; heading: string; model: StartModel | null; hasLocal: boolean; live: boolean; editable: boolean; }

export function crumbs(x: CrumbCtx): HTMLElement {
  const home = location.pathname;
  const sep = () => h('span', { class: 'crumb-sep', 'aria-hidden': 'true' }, '›');
  if (x.live) return h('nav', { class: 'crumbs', 'aria-label': 'Breadcrumb' },
    h('span', { class: 'brand' }, 'KDB-X Stacks'), sep(), h('span', { class: 'crumb-here' }, x.heading), h('span', { class: 'crumb-tag' }, 'live'));

  const item = (label: string, c: Composition, note = '') => {
    const cur = same(c, x.comp);
    const a = h('a', { href: stackUrl(c), class: cur ? 'is-current' : '' }, label, ...(note ? [h('span', { class: 'muted' }, ` ${note}`)] : []));
    if (cur) a.setAttribute('aria-current', 'page');
    return h('li', {}, a);
  };
  const groups: HTMLElement[] = [];
  const group = (title: string, items: HTMLElement[]) => { if (items.length) groups.push(h('div', { class: 'crumb-group' }, h('h4', {}, title), h('ul', {}, ...items))); };
  if (x.hasLocal) group('From the command line', [item('local', bare({ base: 'local' }))]);
  group('Root stacks', (x.model?.roots ?? []).map(r => item(r.name, bare({ base: r.name }))));
  group('Stack files', x.model ? allStackFiles(x.model).map(f => item(f.name, bare({ file: fileKey(f) }), f.repo ? `(${f.repo})` : '')) : []);
  const actions = h('div', { class: 'crumb-actions' },
    ...(x.editable ? [h('a', { href: editUrl(x.comp), class: 'action' }, 'Edit this composition')] : []),
    h('a', { href: home, class: 'action' }, x.editable ? 'Compose another' : 'All stacks'));

  const menu = h('details', { class: 'crumb-menu' },
    h('summary', { title: 'Switch stack' }, h('span', { class: 'crumb-here' }, x.heading), h('span', { class: 'crumb-caret', 'aria-hidden': 'true' }, '▾')),
    h('div', { class: 'crumb-pop' }, ...groups, actions));
  // close on a click outside it or on Escape
  document.addEventListener('click', ev => { if (menu.open && !menu.contains(ev.target as Node)) menu.open = false; });
  menu.addEventListener('keydown', ev => { if (ev.key === 'Escape') { menu.open = false; menu.querySelector('summary')?.focus(); } });

  return h('nav', { class: 'crumbs', 'aria-label': 'Breadcrumb' },
    h('a', { class: 'brand', href: home, title: 'The start page' }, 'KDB-X Stacks'), sep(), menu);
}
