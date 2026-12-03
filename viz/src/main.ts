import './style.css';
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

const source = pickSource();

const app = document.getElementById('app')!;
const tabs = h('nav', { class: 'tabs' });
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
app.append(h('header', {}, h('div', { class: 'brand' }, 'KDB-X STACKS · STACK VISUALIZER'), tabs), title, tools,
  h('main', {}, h('div', { class: 'stage' }, canvas, legend), panel), code);
const sim = simulation({ tools, svg, canvas });

interface State {
  name: string; stack: StackJson; graph: Graph; view: View; expanded: Set<string>; focus: string | null; sources: Sources | null;
  targets: string[]; mode: string;                     // 'stack', or a deployment target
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

async function showCode(path: string, from: string) {
  const s = st!;
  code.hidden = false;
  code.replaceChildren(h('p', { class: 'muted' }, `Loading ${path}…`));
  const sources = await source.sources(s.name);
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
    s.view.cards.map(c => ({ id: c.id, width: CARD_W, height: cardHeight(c) })),
    s.view.links.map(l => ({ id: l.id, source: l.source, target: l.target })),
    { top: extras.frame ? 48 : 24 });
  render(svg, s.view, placed, {
    onCard: c => { select(svg, c.id); setPanel(cardPanel(c, ctx(), filesFor)); },
    onLink: l => { select(svg, l.id); setPanel(linkPanel(l, ctx())); },
    onBackground: () => { select(svg, null); setPanel(emptyPanel()); },
  }, extras);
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
  const views = s.targets.length ? h('div', { class: 'view-switch', role: 'group', 'aria-label': 'View' },
    ...['stack', ...s.targets].map(m => {
      const b = h('button', { type: 'button', 'data-mode': m, class: m === s.mode ? 'active' : '' }, m === 'stack' ? 'Stack' : m);
      b.onclick = () => setMode(m);
      return b;
    })) : '';
  tools.replaceChildren(views, sel, all, ...(info && !info.live ? [composer(info)] : []));
}

/** viz.sh only: toggle components and re-resolve. Add-ons given with -x stay attached. */
function composer(i: Info) {
  const box = h('fieldset', { class: 'composer' }, h('legend', {}, 'Components'));
  const extra = new Set(i.available.filter(a => !i.components.includes(a) && i.extra.some(d => d.endsWith(`/${a}`) || d.endsWith(a))));
  for (const c of i.available) {
    const fixed = extra.has(c);
    const cb = h('input', { type: 'checkbox', value: c, ...(i.components.includes(c) || fixed ? { checked: '' } : {}), ...(fixed ? { disabled: '' } : {}) }) as HTMLInputElement;
    cb.onchange = async () => {
      const chosen = [...box.querySelectorAll<HTMLInputElement>('input:checked:not(:disabled)')].map(x => x.value);
      box.classList.add('busy');
      try { await source.resolve(chosen); } catch { /* a refusal: the page shows it */ }
      info = await source.info();
      box.classList.remove('busy');
      await show('local');
    };
    box.append(h('label', { title: fixed ? 'attached with -x' : '' }, cb, ` ${c}`));
  }
  return box;
}

async function show(name: string) {
  history.replaceState(null, '', `?stack=${encodeURIComponent(name)}${new URLSearchParams(location.search).get('view') ? `&view=${new URLSearchParams(location.search).get('view')}` : ''}`);
  tabs.querySelectorAll('button').forEach(b => b.classList.toggle('active', b.dataset.stack === name));
  setPanel(emptyPanel());
  code.hidden = true;
  const got = await source.load(name);
  const refusal = got.kind === 'refused' ? got.refusal : null;
  if (got.kind === 'refused' && !(refusal && refusal.stack.instances.length)) {
    st = null;
    title.replaceChildren(h('h1', {}, name), h('div', { class: 'refusal-box' }, 'The resolver refuses this stack: ', h('code', {}, got.message.trim())));
    tools.replaceChildren();
    svg.replaceChildren();
    return;
  }
  const s = got.kind === 'stack' ? got.stack : refusal!.stack;
  title.replaceChildren(h('h1', {}, name),
    h('p', {}, `Components: core${s.components.length ? ', ' + s.components.join(', ') : ''} · ${s.instances.length} instances`),
    ...(refusal ? [h('div', { class: 'refusal-box' }, h('strong', {}, `Refused (${refusal.kind}). `), h('code', {}, refusal.message), h('p', { class: 'muted' }, 'Drawn from the rows the resolver resolved before it refused; what it refused is marked in red.'))] : []));
  const targets = refusal ? [] : await source.targets(name);
  st = { name, stack: s, graph: buildGraph(s), view: { cards: [], links: [] }, expanded: new Set(), focus: null, sources: null,
         targets, mode: 'stack', deploy: null, refusal };
  const mine = st;
  source.sources(name).then(x => {          // a card opened before they came lists its files again, in load order
    mine.sources = x;
    if (st === mine && shownCard) ctx().selectCard(shownCard);
  });
  drawTools(st);
  const want = new URLSearchParams(location.search).get('view');
  if (want && targets.includes(want)) await setMode(want); else await draw();
}

(async () => {
  info = await source.info();
  if (info?.live) {
    live = startLive(info.live, { redraw: () => (st ? draw() : Promise.resolve()), selectCard: id => { if (st) ctx().selectCard(id); },
      refresh: async () => (await source.info())?.live ?? null });
    legend.after(live.el);
  }
  const names = await source.list();
  tabs.replaceChildren(...names.map(n => {
    const b = h('button', { 'data-stack': n }, n);
    b.onclick = () => show(n);
    return b;
  }));
  const q = new URLSearchParams(location.search), want = q.get('stack'), sel = q.get('select');
  if (names.length) await show(want && names.includes(want) ? want : names[0]);
  const cur = st as State | null;                             // show() set it; TS cannot see through the await
  if (sel && cur) ctx().selectCard(cardIdOf(cur.view, sel));  // ?select=RDB opens on that instance or directory
})();
