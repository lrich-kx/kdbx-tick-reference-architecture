// The side panel: what is selected, in words.

import type { Link, Card } from './view';

const h = <K extends keyof HTMLElementTagNameMap>(tag: K, attrs: Record<string, string> = {}, ...kids: (Node | string)[]) => {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) e.setAttribute(k, v);
  e.append(...kids);
  return e;
};
export { h };

const FLOW_WORDS: Record<string, string> = {
  pull: 'data from the provider to the needer',
  push: 'data from the needer to the provider',
  both: 'data both ways',
  register: 'registration only, no data',
};

export function linkPanel(l: Link): HTMLElement {
  const e = l.edge;
  return h('div', { class: 'panel-body' },
    h('h2', {}, `${e.a} — ${e.b}`),
    h('p', { class: 'panel-sub' }, `${e.needs.length} need${e.needs.length > 1 ? 's' : ''} on this edge`),
    ...e.needs.map(n => h('section', { class: `need flow-${n.flow}` },
      h('div', { class: 'need-head' },
        h('code', {}, `${n.needer} ${n.flag}`), ' needs ', h('code', {}, n.capability), ' from ', h('code', {}, n.provider)),
      h('div', { class: 'need-flow' }, h('span', { class: `flow-chip flow-${n.flow}` }, n.flow), ' ', FLOW_WORDS[n.flow]),
      h('p', { class: 'need-meaning' }, n.meaning))));
}

export function cardPanel(c: Card): HTMLElement {
  const i = c.instance;
  return h('div', { class: 'panel-body' },
    h('h2', {}, i.name),
    h('p', { class: 'panel-sub' }, `role ${i.role} · port ${i.token} · ${i.expose}`),
    h('h3', {}, 'Command line'),
    h('pre', { class: 'cmd' }, i.cmd.join(' ')));
}

export function emptyPanel(): HTMLElement {
  return h('div', { class: 'panel-body panel-empty' },
    h('p', {}, 'Click an instance for its command line and files, or an edge for the needs it carries.'));
}
