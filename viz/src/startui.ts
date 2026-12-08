// The start page: the root stacks, the repository's components, the add-ons of every registered add-on repository
// and the stack files, each by name and purpose (start.ts, viz/scripts/start.q); what the resolver makes of one
// shows when the composition opens. Under viz.sh
// it composes: pick a base, tick components and add-ons, set the scale, and open the composition at its own URL in
// a new tab. On the documentation site it is read-only: the root stacks and the components, each stack a link.

import { h } from './panel';
import type { Info, Source } from './source';
import {
  allStackFiles, baseComponents, baseScale, compositionTitle, editUrl, fallbackModel, fileKey, normalize, rootFacts,
  sharedNames, stackUrl, type Composition, type Fact, type Repo, type RootStack, type StackFile, type StartModel,
} from './start';

const TRUST = 'A repository is a local directory, searched for component.q files; nothing is cloned or fetched, and listing loads no code. Opening a composition with an add-on runs its component.q in the resolver, the trust stack.sh -x asks for; one the resolver refuses is shown with the reason and the fix.';

export async function startPage(app: HTMLElement, source: Source, info: Info | null, initial: Composition | null) {
  let model: StartModel = (await source.start()) ?? { core: '', readOnly: true, roots: [], components: [], repos: [], stackFiles: [] };
  if (!model.roots.length && !info) model = fallbackModel(await source.list());   // a site with no start.json: the stacks by name
  const local = info?.local ?? null;
  const composing = () => !model.readOnly && !!info && !info.live;
  let comp: Composition = normalize(model, initial ?? { base: model.roots.some(r => r.name === 'core') ? 'core' : model.roots[0]?.name ?? '', file: '', components: [], addons: [], scale: null }, local);
  let notice = '';                                                      // what the last register or remove said
  const page = h('div', { class: 'start' });
  app.replaceChildren(h('header', {}, h('nav', { class: 'crumbs', 'aria-label': 'Breadcrumb' }, h('span', { class: 'brand' }, 'KDB-X Stacks'), h('span', { class: 'crumb-sep', 'aria-hidden': 'true' }, '›'), h('span', { class: 'crumb-here' }, 'Start'))), page);

  const reload = async (refresh = false) => {
    if (info) Object.assign(info, (await source.info()) ?? info);
    model = (await source.start(refresh)) ?? model;
    const known = new Set(model.repos.flatMap(r => r.addons.map(a => `${r.name}:${a.name}`)));
    comp = normalize(model, { ...comp, addons: comp.addons.filter(a => known.has(`${a.repo}:${a.name}`)) }, local);
    draw();
  };
  const setBase = (base: string, file: string) => { comp = normalize(model, { ...comp, base, file, scale: null }, local); draw(); };

  const chip = (cls: string, text: string, title = '') => h('span', { class: `chip ${cls}`, ...(title ? { title } : {}) }, text);
  const openLink = (c: Composition, text: string) =>
    h('a', { class: 'action', href: stackUrl(c), ...(composing() ? { target: '_blank', rel: 'noopener' } : {}) }, text);

  function rootCard(r: RootStack) {
    const c: Composition = { base: r.name, file: '', components: [], addons: [], scale: null };
    const use = h('button', { type: 'button', class: 'action' }, 'Use as base');
    use.onclick = () => setBase(r.name, '');
    return h('article', { class: `stack-card${r.resolves === false ? ' is-refused' : ''}${!comp.file && comp.base === r.name ? ' is-base' : ''}` },
      h('h3', {}, r.name, r.resolves === false ? chip('chip-refused', `refused${r.refusal ? ` (${r.refusal.kind})` : ''}`, r.refusal?.message ?? '') : r.resolves ? chip('chip-ok', 'resolves') : ''),
      h('p', { class: 'parts' }, ['core', ...r.components].join(' + ')),
      h('p', { class: 'muted' }, rootFacts(r)),
      ...(r.refusal ? [h('p', { class: 'refused-reason' }, r.refusal.message)] : []),
      h('div', { class: 'card-actions' }, openLink(c, 'Open'), ...(composing() ? [use] : [])));
  }

  function fileCard(f: StackFile) {
    const key = fileKey(f), c: Composition = { base: '', file: key, components: [], addons: [], scale: null };
    const use = h('button', { type: 'button', class: 'action' }, 'Use as base');
    use.onclick = () => setBase('', key);
    return h('article', { class: `stack-card${comp.file === key ? ' is-base' : ''}` },
      h('h3', {}, f.name, chip('chip-file', f.repo ? `in ${f.repo}` : 'saved', f.repo ? `${f.name}.stack.env at the top of the repository ${f.repo}` : `${f.name}.stack.env in ${info?.configDir ?? 'the config directory'}`)),
      h('p', { class: 'parts' }, ['core', ...f.components].join(' + ')),
      h('p', { class: 'muted' }, [f.addons.length ? `add-ons ${f.addons.join(', ')}` : 'no add-ons', ...(f.scale !== null ? [`scale ${f.scale}`] : []), 'resolved when opened'].join(' · ')),
      h('div', { class: 'card-actions' }, openLink(c, 'Open'), use));
  }

  function localCard() {
    const l = local!, c: Composition = { base: 'local', file: '', components: [], addons: [], scale: null };
    const use = h('button', { type: 'button', class: 'action' }, 'Use as base');
    use.onclick = () => setBase('local', '');
    return h('article', { class: `stack-card${comp.base === 'local' ? ' is-base' : ''}` },
      h('h3', {}, 'local', chip('chip-file', 'this session', 'the stack viz.sh was started with (-c, -x, -m, -f)')),
      h('p', { class: 'parts' }, ['core', ...l.components, ...l.addons].join(' + ')),
      h('p', { class: 'muted' }, [l.addons.length ? `add-ons ${l.addons.join(', ')}` : '', l.scale ? `scale ${l.scale}` : '', l.file ? `from ${l.file}` : ''].filter(Boolean).join(' · ') || 'from the command line'),
      h('div', { class: 'card-actions' }, openLink(c, 'Open'), ...(composing() ? [use] : [])));
  }

  /** One component or add-on: its tick (when composing), its name, purpose and, for an add-on, its directory. */
  function factRow(f: Fact, repo: Repo | null, shared: Set<string>) {
    const fixed = !repo && baseComponents(model, comp, local).includes(f.name);
    const on = fixed || (repo ? comp.addons.some(a => a.repo === repo.name && a.name === f.name) : comp.components.includes(f.name));
    const dead = !!repo?.missing;
    const cb = h('input', { type: 'checkbox', ...(on ? { checked: '' } : {}), ...(fixed || dead ? { disabled: '' } : {}), 'aria-label': `add ${f.name}` }) as HTMLInputElement;
    cb.onchange = () => {
      if (repo) comp.addons = cb.checked ? [...comp.addons, { repo: repo.name, name: f.name }] : comp.addons.filter(a => !(a.repo === repo.name && a.name === f.name));
      else comp.components = cb.checked ? [...comp.components, f.name] : comp.components.filter(c => c !== f.name);
      comp = normalize(model, comp, local);
      draw();
    };
    return h('li', { class: `fact${on ? ' is-on' : ''}${dead ? ' is-missing' : ''}`, 'data-name': f.name },
      h('label', { class: 'fact-head', title: fixed ? 'part of the base' : '' },
        ...(composing() ? [cb] : []),
        h('strong', {}, repo && shared.has(f.name) ? `${repo.name}:${f.name}` : f.name),
        ...(repo ? [chip('chip-addon', 'add-on')] : []),
        ...(f.copies > 1 ? [chip('chip-pin', `${f.copies} copies`, `found in ${f.copies} directories of the repository; ${f.dir} is used`)] : [])),
      ...(f.purpose ? [h('p', { class: 'purpose' }, f.purpose)] : []),
      ...(repo ? [h('p', { class: 'shape' }, h('span', { class: 'caps muted' }, f.dir === '.' ? 'at the top' : f.dir))] : []));
  }

  function repoBlock(r: Repo, shared: Set<string>) {
    const rm = h('button', { type: 'button', class: 'action' }, 'Remove');
    rm.onclick = async () => {
      try { await source.remove(r.name); notice = `Removed ${r.name}. Its directory is untouched.`; } catch (e) { notice = (e as Error).message; }
      await reload();
    };
    return h('section', { class: `repo${r.missing ? ' is-missing' : ''}`, 'data-repo': r.name },
      h('h3', {}, r.name, r.missing ? chip('chip-refused', 'missing', 'the directory has gone; its add-ons cannot be used') : '', rm),
      h('p', { class: 'addon-dir' }, r.path),
      r.missing ? h('p', { class: 'muted' }, 'This directory is not there any more. It stays registered until you remove it.')
        : r.addons.length ? h('ul', { class: 'facts' }, ...r.addons.map(a => factRow(a, r, shared)))
          : h('p', { class: 'muted' }, 'No add-ons: no component.q at or below this directory (hidden directories and node_modules are not searched).'));
  }

  function registerForm() {
    const path = h('input', { type: 'text', placeholder: '/path/to/a/checkout', 'aria-label': 'Directory', size: '48' }) as HTMLInputElement;
    const name = h('input', { type: 'text', placeholder: 'name (the directory\'s, by default)', 'aria-label': 'Name', size: '26' }) as HTMLInputElement;
    const go = h('button', { type: 'submit', class: 'action' }, 'Register');
    const form = h('form', { class: 'register' }, path, name, go) as HTMLFormElement;
    form.onsubmit = async ev => {
      ev.preventDefault();
      if (!path.value.trim()) return;
      try { const n = await source.register(path.value.trim(), name.value.trim()); notice = `Registered ${n}.`; }
      catch (e) { notice = (e as Error).message; draw(); return; }
      await reload();
    };
    return form;
  }

  function composeBar() {
    const files = allStackFiles(model);
    const sel = h('select', { 'aria-label': 'Base' },
      h('optgroup', { label: 'Root stacks' }, ...model.roots.map(r => h('option', { value: `s:${r.name}` }, r.name === 'core' ? 'core (core alone)' : r.name))),
      ...(local ? [h('optgroup', { label: 'This session' }, h('option', { value: 's:local' }, 'local'))] : []),
      ...(files.length ? [h('optgroup', { label: 'Stack files' }, ...files.map(f => h('option', { value: `f:${fileKey(f)}` }, fileKey(f))))] : [])) as HTMLSelectElement;
    sel.value = comp.file ? `f:${comp.file}` : `s:${comp.base}`;
    sel.onchange = () => (sel.value.startsWith('f:') ? setBase('', sel.value.slice(2)) : setBase(sel.value.slice(2), ''));
    const own = baseScale(model, comp, local);
    const scale = h('input', { type: 'number', min: '1', max: '999', 'aria-label': 'Scale', placeholder: own === null ? '1' : String(own), value: comp.scale === null ? '' : String(comp.scale) }) as HTMLInputElement;
    scale.onchange = () => {
      const n = Number(scale.value);
      comp = normalize(model, { ...comp, scale: scale.value && Number.isInteger(n) && n >= 1 && n <= 999 ? n : null }, local);
      draw();
    };
    const open = h('a', { class: 'action primary', href: stackUrl(comp), target: '_blank', rel: 'noopener' }, 'Open in a new tab');
    return h('section', { class: 'compose' },
      h('h2', {}, 'Compose'),
      h('div', { class: 'compose-row' }, h('label', {}, 'Base ', sel), h('label', {}, 'Scale ', scale),
        h('span', { class: 'compose-title' }, compositionTitle(comp, sharedNames(model))), open),
      h('p', { class: 'muted' }, 'Tick components and add-ons below. Settings other than the scale come from a stack file. A composition the resolver refuses opens too, from its refusal record.'));
  }

  function draw() {
    const shared = sharedNames(model), files = allStackFiles(model);
    history.replaceState(null, '', composing() && (comp.file || comp.base) && (initial || comp.components.length || comp.addons.length || comp.scale !== null) ? editUrl(comp) : location.pathname);
    page.replaceChildren(
      h('div', { class: 'title' }, h('h1', {}, 'Start page'),
        h('p', {}, model.readOnly
          ? 'The root stacks and this repository\'s components, as the catalog step last recorded them. Run viz/viz.sh on a checkout to compose a stack with your own add-ons.'
          : info?.live ? 'Live mode shows the stack that runs; restart viz.sh without --live to compose.'
            : 'Pick a base, tick components and add-ons, and open the composition at its own URL. Nothing here starts or stops a stack.'),
        ...(info?.live ? [h('p', {}, h('a', { class: 'action primary', href: '?stack=local' }, 'Open the running stack'))] : []),
        ...(info?.startError ? [h('div', { class: 'refusal-box' }, info.startError, ' Remove the repository that stops the listing, below.')] : [])),
      ...(composing() ? [composeBar()] : []),
      h('section', {}, h('h2', {}, 'Root stacks'),
        h('div', { class: 'stack-cards' }, ...(local ? [localCard()] : []), ...model.roots.map(rootCard))),
      ...(files.length && composing() ? [h('section', {}, h('h2', {}, 'Stack files'),
        h('p', { class: 'muted' }, `Saved from a stack page into ${info?.configDir ?? 'the config directory'}, or found at the top of a registered repository.`),
        h('div', { class: 'stack-cards' }, ...files.map(fileCard)))] : []),
      ...(model.components.length ? [h('section', {}, h('h2', {}, 'Components'),
        h('p', { class: 'muted' }, `This repository's${model.core ? `, on core ${model.core}` : ''}.`),
        h('ul', { class: 'facts' }, ...model.components.map(c => factRow(c, null, shared))))] : []),
      ...(!model.readOnly && info ? [h('section', { class: 'repos' }, h('h2', {}, 'Add-on repositories'),
        h('p', { class: 'muted' }, TRUST),
        ...model.repos.map(r => repoBlock(r, shared)),
        ...(info.startError ? info.repos.filter(r => !model.repos.some(m => m.name === r.name)).map(r => repoBlock({ ...r, missing: false, addons: [], stackFiles: [] }, shared)) : []),
        registerForm(),
        ...(notice ? [h('p', { class: 'notice', role: 'status' }, notice)] : []),
        (() => { const b = h('button', { type: 'button', class: 'action' }, 'Read the repositories again'); b.onclick = () => reload(true); return b; })())] : []));
  }
  draw();
}
