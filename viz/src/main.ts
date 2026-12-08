import './style.css';
import './sketch.css';
import { sketch } from './sketch';
import { buildGraph, type Graph } from './model';
import { layout } from './layout';
import { CARD_W, buildView, cardHeight, touchedBy, type View } from './view';
import { highlight, render, select, type Extras } from './render';
import { deployView, refusalMarks, refusedCard } from './deploy';
import { cardIdOf, cardPanel, emptyPanel, h, highlightMenu, linkPanel, type PanelCtx } from './panel';
import { codePanel } from './code';
import { pickSource, type Info, type Sources } from './source';
import type { Instance, Refusal, StackJson, Units } from './types';
import { filesOf } from './panel';
import { simulation } from './simui';
import { startLive, type LiveUi } from './liveui';
import { compositionTitle, decodeComposition, fallbackModel, sharedNames, type Composition, type StartModel } from './start';
import { startPage } from './startui';
import { crumbs } from './crumbs';
import { stackBar, type Commands } from './stackbar';

// One page, two faces: with no stack named in the URL (or with edit=1) it is the start page (startui.ts); with
// ?stack= or ?file= it is the stack page of that one composition, with links back.
const source = pickSource();

const app = document.getElementById('app')!;
const nav = h('div', { class: 'crumbs-slot' });           // the breadcrumb (crumbs.ts), once the composition is known
const bar = h('div', { class: 'stackbar-slot' });
const title = h('div', { class: 'title' });
const tools = h('div', { class: 'tools' });
const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
svg.classList.add('stack');
const canvas = h('div', { class: 'canvas' }, svg);
const panel = h('aside', { class: 'panel' }, emptyPanel());
const legend = h('div', { class: 'legend' },
  ...(['pull', 'push', 'both', 'register'] as const).map(f => h('span', { class: `legend-item flow-${f}` }, h('i', {}), f)),
  h('span', { class: 'legend-item dir-write' }, h('i', {}), 'writes'),
  h('span', { class: 'legend-item dir-read' }, h('i', {}), 'reads'),
  h('span', { class: 'legend-item' }, h('b', { class: 'chip chip-added' }, 'iw'), 'added'),
  h('span', { class: 'legend-item' }, h('b', { class: 'chip chip-replaced' }, '⇄ iw'), 'replaced'),
  h('span', { class: 'legend-item' }, h('b', { class: 'chip chip-extended' }, '+iw'), 'extended'),
  h('span', { class: 'legend-item' }, h('b', { class: 'chip chip-addon' }, 'auth'), 'add-on'));
const code = h('section', { class: 'code', hidden: '' });
const sim = simulation({ tools, svg, canvas });
const mountStackPage = () => app.replaceChildren(h('header', {}, nav), title, bar, tools,
  h('main', {}, h('div', { class: 'stage' }, canvas, legend), panel), code);

interface State {
  name: string; stack: StackJson; graph: Graph; view: View; expanded: Set<string>; focus: string | null; sources: Sources | null;
  targets: string[]; mode: string;                     // 'stack', or a deployment target
  pending: boolean;                                    // viz.sh is still rendering the deployment views
  deploy: { stack: StackJson; units: Units } | null;   // the target's own resolve and render
  refusal: Refusal | null;
}
let st: State | null = null;
let info: Info | null = null;           // set when viz.sh serves the page
let shownCard: string | null = null;    // the card the panel shows, redrawn when the stack's sources arrive
let live: LiveUi | null = null;         // the live layer, when viz.sh --live serves the page

const setPanel = (n: HTMLElement, card: string | null = null) => { shownCard = card; panel.replaceChildren(n); };
const filesFor = (i: Instance) => st?.sources?.instances[i.name] ?? filesOf(i);

function ctx(): PanelCtx {
  const s = st!;
  return {
    stack: s.deploy?.stack ?? s.stack, view: s.view, units: s.deploy?.units,
    selectLink: id => { const l = s.view.links.find(x => x.id === id); if (l) { select(svg, id); setPanel(linkPanel(l, ctx())); } },
    selectCard: id => { const c = s.view.cards.find(x => x.id === id); if (c) { select(svg, id); setPanel(cardPanel(c, ctx(), filesFor), id); } },
    toggleGroup: role => {
      s.expanded.has(role) ? s.expanded.delete(role) : s.expanded.add(role);
      const keep = s.expanded.has(role) ? s.graph.instances.find(n => n.role === role)?.name ?? null : `group:${role}`;
      draw().then(() => { if (keep) ctx().selectCard(cardIdOf(s.view, keep)); });
    },
    openFile: (path, from) => showCode(path, from),
  };
}

let codeAsk = 0;                        // the file the code panel was last asked for; an older wait gives way to it

async function showCode(path: string, from: string) {
  const s = st!, mine = ++codeAsk;
  code.hidden = false;
  code.replaceChildren(h('p', { class: 'muted' }, `Loading ${path}…`));
  let sources = await source.sources(s.name);
  // viz.sh writes the sources just after the open: wait for them here, saying so, rather than show an empty panel
  for (let i = 0; !sources && i < 240 && (await source.pending(s.name, 'sources')); i++) {
    if (mine !== codeAsk || st !== s) return;
    if (i === 0) code.replaceChildren(h('div', { class: 'loading', role: 'status', 'aria-live': 'polite' }, h('div', { class: 'loading-bar' }),
      h('p', { class: 'muted' }, `Loading ${path}: the stack's sources are still being read (their qdoc is parsed after the stack is drawn)…`)));
    await new Promise(r => setTimeout(r, 500));
    sources = await source.sources(s.name);
  }
  if (mine !== codeAsk || st !== s) return;
  code.replaceChildren(codePanel(path, from, sources, {
    close: () => { code.hidden = true; },
    selectLink: id => ctx().selectLink(id),
    linkFor: (needer, flag) => s.view.links.find(l => l.edges.some(e => e.needs.some(n => n.flag === flag && (n.needer === needer || cardIdOf(s.view, n.needer) === cardIdOf(s.view, needer)))))?.id,
  }));
  code.scrollIntoView({ behavior: 'smooth', block: 'start' });
}

async function draw() {
  const s = st!;
  const extras: Extras = {};
  s.graph = buildGraph(s.deploy?.stack ?? s.stack);
  s.view = buildView(s.graph, { expanded: s.expanded });
  if (s.deploy) {
    const d = deployView(s.view, s.deploy.units);
    s.view = d.view;
    extras.frame = d.frame;
  }
  if (s.refusal) {
    const m = refusalMarks(s.view, s.refusal);
    extras.marked = new Set([...m.cards, ...m.links]);
    const left = refusedCard(s.refusal);                 // a refused add-on, left out of the stack: a card of its own
    if (left) { s.view.cards.push(left); extras.marked.add(left.id); }
    m.dangling.forEach((d, k) => {
      const id = `missing:${k}`;
      s.view.cards.push({ id, kind: 'missing', title: d.label.split(' needs ').pop() ?? d.label, subtitle: s.refusal!.message, rows: [], provenance: [] });
      s.view.links.push({ id: `missing-link:${k}`, kind: 'missing', source: id, target: d.from, flows: [], arrowAtSource: false, arrowAtTarget: true, edges: [] });
      extras.marked!.add(id); extras.marked!.add(`missing-link:${k}`);
    });
  }
  if (live) s.view = live.decorate(s.view, s.mode);     // live rows, so the layout leaves room for them
  const placed = await layout(
    s.view.cards.map(c => ({ id: c.id, width: CARD_W, height: cardHeight(c), exposed: 'expose' in c && !!c.expose && c.expose !== 'internal' })),
    s.view.links.map(l => ({ id: l.id, source: l.source, target: l.target })),
    { top: extras.frame ? 48 : 24 });
  render(svg, s.view, placed, {
    onCard: c => { select(svg, c.id); setPanel(cardPanel(c, ctx(), filesFor)); },
    onLink: l => { select(svg, l.id); setPanel(linkPanel(l, ctx())); },
    onBackground: () => { select(svg, null); setPanel(emptyPanel()); },
  }, extras);
  sketch(svg);
  highlight(svg, s.focus ? touchedBy(s.view, s.focus) : null);
  sim.drawn(s.graph, s.view, placed, { name: s.name, off: !!(s.deploy || s.refusal || live) });
  live?.attach(svg, s.view);
}

async function setMode(mode: string) {
  const s = st!;
  s.mode = mode;
  s.deploy = mode === 'stack' ? null : await source.deployment(s.name, mode);
  tools.querySelectorAll<HTMLButtonElement>('.view-switch button').forEach(b => b.classList.toggle('active', b.dataset.mode === mode));
  const u = new URL(location.href); mode === 'stack' ? u.searchParams.delete('view') : u.searchParams.set('view', mode);
  history.replaceState(null, '', u);
  setPanel(emptyPanel());
  await draw();
}

function drawTools(s: State) {
  const sel = highlightMenu(s.stack);
  sel.onchange = () => { s.focus = sel.value || null; highlight(svg, s.focus ? touchedBy(s.view, s.focus) : null); };
  const scaled = [...new Set(s.stack.instances.filter(i => i.index !== undefined && i.role.endsWith('_N')).map(i => i.role))];
  const all = scaled.length ? h('button', { type: 'button', class: 'action' }, 'Expand all scaled roles') : '';
  if (all) (all as HTMLButtonElement).onclick = () => {
    const allOpen = scaled.every(r => s.expanded.has(r));
    s.expanded = allOpen ? new Set() : new Set(scaled);
    (all as HTMLButtonElement).textContent = allOpen ? 'Expand all scaled roles' : 'Collapse all scaled roles';
    draw();
  };
  tools.replaceChildren(viewSwitch(s), sel, all);
}

/** The Stack tab and one per deployment target; while viz.sh still renders them, a status in their place. */
function viewSwitch(s: State): HTMLElement | '' {
  return s.targets.length || s.pending ? h('div', { class: 'view-switch', role: 'group', 'aria-label': 'View' },
    ...['stack', ...s.targets].map(m => {
      const b = h('button', { type: 'button', 'data-mode': m, class: m === s.mode ? 'active' : '' }, m === 'stack' ? 'Stack' : m);
      b.onclick = () => setMode(m);
      return b;
    }),
    ...(s.pending ? [h('span', { class: 'view-pending', role: 'status' }, 'Deployment views rendering…')] : [])) : '';
}

/** A stack's components for the title line, an add-on marked as one (with its directory on hover). */
function componentsLine(s: StackJson) {
  const a = s.addons ?? {};
  const parts: (string | HTMLElement)[] = ['Components: core'];
  for (const c of s.components) {
    parts.push(', ', c);
    if (c in a) parts.push(' ', h('span', { class: 'chip chip-addon', title: `an add-on from ${a[c]}` }, 'add-on'));
  }
  parts.push(` · ${s.instances.length} instances`);
  return h('p', {}, ...parts);
}

/** Draw the stack in stacks/<name>/ under `heading` (a composition's title; the name itself on the static pages). */
async function show(name: string, heading: string, cmds: Commands | null, save?: Parameters<typeof stackBar>[1]) {
  setPanel(emptyPanel());
  code.hidden = true;
  const got = await source.load(name);
  const refusal = got.kind === 'refused' ? got.refusal : null;
  bar.replaceChildren(stackBar(cmds, got.kind === 'stack' ? save : undefined));
  if (got.kind === 'refused' && !(refusal && refusal.stack.instances.length)) {
    st = null;
    title.replaceChildren(h('h1', {}, heading), h('div', { class: 'refusal-box' }, 'The resolver refuses this stack: ', h('code', {}, got.message.trim())));
    tools.replaceChildren();
    svg.replaceChildren();
    return;
  }
  const s = got.kind === 'stack' ? got.stack : refusal!.stack;
  const left = refusal?.component ? `The ${refusal.addon ? 'add-on' : 'component'} ${refusal.component} was left out: the drawing is the stack without it, and its card says why and how to fix it.`
    : 'Drawn from the rows the resolver resolved before it refused; what it refused is marked in red.';
  title.replaceChildren(h('h1', {}, heading), componentsLine(s),
    ...(refusal ? [h('div', { class: 'refusal-box' }, h('strong', {}, `Refused (${refusal.kind}). `), h('code', {}, refusal.message), h('p', { class: 'muted' }, left))] : []));
  const targets = refusal ? [] : await source.targets(name);
  const pending = !refusal && !targets.length && await source.pending(name);
  st = { name, stack: s, graph: buildGraph(s), view: { cards: [], links: [] }, expanded: new Set(), focus: null, sources: null,
         targets, mode: 'stack', deploy: null, refusal, pending };
  const mine = st;
  if (pending) awaitTargets(mine);
  awaitSources(mine);
  drawTools(st);
  const want = new URLSearchParams(location.search).get('view');
  if (want && targets.includes(want)) await setMode(want); else await draw();
}

/** The stack's sources, which viz.sh writes after the open: asked for again while it says they are coming. A card
 *  opened before they came lists its files again, in load order. */
async function awaitSources(s: State) {
  for (let i = 0; i < 240 && st === s; i++) {
    const x = await source.sources(s.name);
    if (x || !(await source.pending(s.name, 'sources'))) {
      s.sources = x;
      if (st === s && shownCard) ctx().selectCard(shownCard);
      return;
    }
    await new Promise(r => setTimeout(r, 500));
  }
}

/** viz.sh renders the deployment views after the stack view: ask again each second until they are there (or it gave
 *  up), then show their tabs, opening the one ?view= names. */
async function awaitTargets(s: State) {
  for (let i = 0; i < 180 && st === s; i++) {
    await new Promise(r => setTimeout(r, 1000));
    if (st !== s) return;
    const t = await source.targets(s.name);
    if (t.length || !(await source.pending(s.name))) {
      s.targets = t; s.pending = false;
      tools.querySelector('.view-switch')?.replaceWith(viewSwitch(s) || '');   // only the tabs: the rest of the bar stays
      const want = new URLSearchParams(location.search).get('view');
      if (want && t.includes(want) && s.mode === 'stack') await setMode(want);
      return;
    }
  }
}

/** The stack page of one composition. Under viz.sh the server resolves it (and says what to run); on the static
 *  pages a root stack's snapshot is read, and its commands come from start.json. */
async function stackPage(comp: Composition) {
  mountStackPage();
  const home = location.pathname;
  nav.replaceChildren(h('span', { class: 'brand' }, 'KDB-X Stacks'));   // until the menu's stacks are read
  let model: StartModel | null = null;
  try { model = await source.start(); } catch { model = null; }
  const menuModel = model ?? fallbackModel(await source.list().catch(() => []));   // no start.json: the menu still lists the stacks
  const heading = compositionTitle(comp, model ? sharedNames(model) : undefined);
  nav.replaceChildren(crumbs({ comp, heading, model: menuModel, hasLocal: !!info?.local, live: !!info?.live, editable: !!info && !info.live }));
  document.title = `${heading} · Stack Visualizer`;
  if (info?.live) {
    live = startLive(info.live, { redraw: () => (st ? draw() : Promise.resolve()), selectCard: id => { if (st) ctx().selectCard(id); },
      refresh: async () => (await source.info())?.live ?? null });
    legend.after(live.el);
  }
  if (!info) {                                                // a static page: the root stack's snapshot
    const root = model?.roots.find(r => r.name === comp.base);
    await show(comp.base, comp.base, root && root.command ? { stack: root.command, viz: root.vizCommand } : null);
    return;
  }
  let opened;
  opening(heading, 'Resolving the stack…');
  try { opened = await source.open(comp); } catch (e) {
    document.body.classList.remove('opening');
    title.replaceChildren(h('h1', {}, heading), h('div', { class: 'refusal-box' }, 'This composition cannot be opened: ', h('code', {}, (e as Error).message)),
      h('p', {}, 'Choose again on the ', h('a', { href: home }, 'start page'), '.'));
    return;
  }
  try { await show(opened.id, heading, { stack: opened.stackCommand, viz: opened.vizCommand }, info.live ? undefined : { source, info, comp }); }
  finally { document.body.classList.remove('opening'); }
}

/** While a composition is resolved (a few seconds under viz.sh): its title and a status line, with the empty
 *  drawing surface and tools hidden until the stack is drawn. */
function opening(heading: string, what: string) {
  document.body.classList.add('opening');
  title.replaceChildren(h('h1', {}, heading),
    h('div', { class: 'loading', role: 'status', 'aria-live': 'polite' }, h('div', { class: 'loading-bar' }), h('p', { class: 'muted' }, what)));
}

(async () => {
  info = await source.info();
  const q = new URLSearchParams(location.search), comp = decodeComposition(q);
  if (!comp && info?.live && !q.has('edit')) { location.replace('?stack=local'); return; }   // live shows the stack that runs
  if (!comp || q.has('edit')) { await startPage(app, source, info, comp); return; }
  await stackPage(comp);
  const sel = q.get('select'), cur = st as State | null;     // show() set it; TS cannot see through the await
  if (sel && cur) ctx().selectCard(cardIdOf(cur.view, sel));  // ?select=RDB opens on that instance or directory
})();
