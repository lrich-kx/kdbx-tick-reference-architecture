// The code panel: one file's source, with its qdoc beside it. The qdoc is the source's own (@fileoverview,
// @param with its @needs and flow, @env, @capability, function headers); nothing is written for the panel.

import { h } from './panel';
import type { Sources } from './source';

export interface CodeCtx {
  close(): void;
  selectLink(id: string): void;
  linkFor(needer: string, flag: string): string | undefined;
}

export function codePanel(path: string, from: string, sources: Sources | null, ctx: CodeCtx): HTMLElement {
  const close = h('button', { type: 'button', class: 'action' }, 'Close');
  close.onclick = ctx.close;
  const head = h('div', { class: 'code-head' }, h('h2', {}, path), h('span', { class: 'muted' }, `loaded by ${from}`), close);
  const f = sources?.files[path];
  if (!f) {
    return h('div', {}, head, h('p', { class: 'muted' },
      sources ? 'This file is not in the stack\'s sources bundle.' : 'No sources bundle for this stack: run viz/scripts/resolve-stacks.sh with a q that has the qdoc parser.'));
  }
  const q = f.qdoc;
  const fnLines = new Map(q.functions.map(fn => [fn.line, fn]));
  const src = h('ol', { class: 'source' }, ...f.source.split('\n').map((line, k) => {
    const fn = fnLines.get(k + 1);
    const li = h('li', fn ? { class: 'def', id: `L${k + 1}`, title: fn.doc } : { id: `L${k + 1}` }, line || ' ');
    return li;
  }));
  const jump = (line: number) => () => src.querySelector(`#L${line}`)?.scrollIntoView({ behavior: 'smooth', block: 'center' });

  const params = q.params.map(p => {
    const id = p.needs ? ctx.linkFor(from, p.flag) : undefined;
    const needs = p.needs
      ? h('div', { class: `need flow-${p.needs.flow}` }, 'needs ', h('code', {}, p.needs.capability),
          ' ', h('span', { class: `flow-chip flow-${p.needs.flow}` }, p.needs.flow),
          p.needs.pair ? ' · pair' : '', p.needs.nowait ? ' · nowait' : '',
          ...(id ? [' ', (() => { const b = h('button', { type: 'button', class: 'linkish' }, 'show edge'); b.onclick = () => ctx.selectLink(id); return b; })()] : []))
      : '';
    return h('li', {}, h('code', {}, p.optional ? `[${p.flag}]` : p.flag), ` {${p.type}} `, p.doc, needs);
  });

  const doc = h('div', { class: 'qdoc' },
    q.fileoverview ? h('p', {}, q.fileoverview) : '',
    q.params.length ? h('h3', {}, 'Flags') : '', q.params.length ? h('ul', {}, ...params) : '',
    q.env.length ? h('h3', {}, 'Settings') : '', q.env.length ? h('ul', {}, ...q.env.map(e => h('li', {}, h('code', {}, e.setting), ' ', e.meaning))) : '',
    q.capability.length ? h('h3', {}, 'Capabilities') : '', q.capability.length ? h('ul', {}, ...q.capability.map(c => h('li', {}, h('code', {}, c.name), ' ', c.meaning))) : '',
    q.functions.length ? h('h3', {}, 'Definitions') : '',
    q.functions.length ? h('ul', { class: 'defs' }, ...q.functions.map(fn => {
      const b = h('button', { type: 'button', class: 'linkish' }, fn.name); b.onclick = jump(fn.line);
      return h('li', {}, b, ' ', fn.doc);
    })) : '');
  return h('div', {}, head, h('div', { class: 'code-grid' }, h('div', { class: 'code-src' }, src), doc));
}
