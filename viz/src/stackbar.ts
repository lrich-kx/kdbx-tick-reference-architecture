// Under a stack page's title: the command that starts the stack on screen and the one that draws it, each with a
// copy button, and (under viz.sh) "Save as a stack file", which writes the composition into the per-user config directory as a file stack.sh -f reads.

import { h } from './panel';
import { copyText } from './render';
import type { Info, Source } from './source';
import { shq, validFileName, type Composition } from './start';

export interface Commands { stack: string; viz: string; }

function command(label: string, text: string) {
  const b = h('button', { type: 'button', class: 'action' }, 'Copy');
  b.onclick = async () => {
    b.textContent = (await copyText(text)) ? 'Copied' : 'Copy failed';
    setTimeout(() => { b.textContent = 'Copy'; }, 1500);
  };
  return h('div', { class: 'command' }, h('span', { class: 'command-label' }, label), h('code', {}, text), b);
}

/** `save` is given under viz.sh for a composition that resolved; it is absent on the static pages and in live mode. */
export function stackBar(cmds: Commands | null, save?: { source: Source; info: Info; comp: Composition }): HTMLElement {
  const bar = h('div', { class: 'stackbar' });
  if (cmds?.stack) bar.append(command('Start it', cmds.stack));
  if (cmds?.viz) bar.append(command('Draw it', cmds.viz));
  if (cmds && (cmds.stack || cmds.viz)) bar.append(h('p', { class: 'muted' }, 'Run from the repository root.'));
  if (!save) return bar;

  const { source, info, comp } = save;
  const name = h('input', { type: 'text', placeholder: 'name', 'aria-label': 'Stack file name', size: '22' }) as HTMLInputElement;
  const go = h('button', { type: 'submit', class: 'action' }, 'Save');
  const said = h('div', { class: 'save-said', role: 'status' });
  const form = h('form', { class: 'save', hidden: '' }, h('label', {}, 'Name ', name), h('span', { class: 'muted' }, `.stack.env in ${info.configDir}`), go) as HTMLFormElement;
  const toggle = h('button', { type: 'button', class: 'action' }, 'Save as a stack file…');
  toggle.onclick = () => { form.hidden = !form.hidden; if (!form.hidden) name.focus(); };
  form.onsubmit = async ev => {
    ev.preventDefault();
    const n = name.value.trim().replace(/\.stack\.env$/, '');
    if (!validFileName(n)) { said.replaceChildren(h('p', { class: 'refused-reason' }, 'A name is letters, digits, . _ and -, with no / and no "..".')); return; }
    let r = await source.save(comp, n, '', false);
    if (!r.ok && r.exists) {
      if (!window.confirm(`${r.file ?? n} exists. Overwrite it?`)) { said.replaceChildren(h('p', { class: 'muted' }, 'Not saved.')); return; }
      r = await source.save(comp, n, '', true);
    }
    if (!r.ok) { said.replaceChildren(h('p', { class: 'refused-reason' }, r.message || 'Not saved.')); return; }
    form.hidden = true;
    said.replaceChildren(h('p', {}, 'Saved ', h('code', {}, r.file), '. It is on the start page, and this starts it:'),
      command('Start it', `core/scripts/stack.sh up -f ${shq(r.file)}`));
  };
  bar.append(h('div', { class: 'save-row' }, toggle, form), said);
  return bar;
}
