import './style.css';
import { buildGraph, type Graph } from './model';
import { layout } from './layout';
import { CARD_W, buildView, cardHeight, touchedBy, type View } from './view';
import { highlight, render, select, shortName } from './render';
import { cardIdOf, cardPanel, emptyPanel, h, linkPanel, type PanelCtx } from './panel';
import { codePanel } from './code';
import { pickSource, type Sources } from './source';
import type { Instance, StackJson } from './types';
import { filesOf } from './panel';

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
  h('span', { class: 'legend-item' }, h('b', { class: 'chip chip-extended' }, '+iw'), 'extended'));
const code = h('section', { class: 'code', hidden: '' });
app.append(h('header', {}, h('div', { class: 'brand' }, 'KDB-X STACKS · STACK VISUALIZER'), tabs), title, tools,
  h('main', {}, h('div', { class: 'stage' }, canvas, legend), panel), code);

interface State { name: string; stack: StackJson; graph: Graph; view: View; expanded: Set<string>; focus: string | null; sources: Sources | null; }
let st: State | null = null;

const setPanel = (n: HTMLElement) => panel.replaceChildren(n);
const filesFor = (i: Instance) => st?.sources?.instances[i.name] ?? filesOf(i);

function ctx(): PanelCtx {
  const s = st!;
  return {
    stack: s.stack, view: s.view,
    selectLink: id => { const l = s.view.links.find(x => x.id === id); if (l) { select(svg, id); setPanel(linkPanel(l, ctx())); } },
    selectCard: id => { const c = s.view.cards.find(x => x.id === id); if (c) { select(svg, id); setPanel(cardPanel(c, ctx(), filesFor)); } },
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
  s.view = buildView(s.graph, { expanded: s.expanded });
  const placed = await layout(
    s.view.cards.map(c => ({ id: c.id, width: CARD_W, height: cardHeight(c) })),
    s.view.links.map(l => ({ id: l.id, source: l.source, target: l.target })));
  render(svg, s.view, placed, {
    onCard: c => { select(svg, c.id); setPanel(cardPanel(c, ctx(), filesFor)); },
    onLink: l => { select(svg, l.id); setPanel(linkPanel(l, ctx())); },
    onBackground: () => { select(svg, null); setPanel(emptyPanel()); },
  });
  highlight(svg, s.focus ? touchedBy(s.view, s.focus) : null);
}

function drawTools(s: State) {
  const comps = ['core', ...s.stack.components];
  const sel = h('select', { 'aria-label': 'Highlight a component' },
    h('option', { value: '' }, 'Highlight a component…'),
    ...comps.map(c => h('option', { value: c }, `${c} (${shortName(c)})`)));
  sel.onchange = () => { s.focus = sel.value || null; highlight(svg, s.focus ? touchedBy(s.view, s.focus) : null); };
  const scaled = [...new Set(s.stack.instances.filter(i => i.index !== undefined && i.role.endsWith('_N')).map(i => i.role))];
  const all = scaled.length ? h('button', { type: 'button', class: 'action' }, 'Expand all scaled roles') : '';
  if (all) (all as HTMLButtonElement).onclick = () => {
    const allOpen = scaled.every(r => s.expanded.has(r));
    s.expanded = allOpen ? new Set() : new Set(scaled);
    (all as HTMLButtonElement).textContent = allOpen ? 'Expand all scaled roles' : 'Collapse all scaled roles';
    draw();
  };
  tools.replaceChildren(sel, all);
}

async function show(name: string) {
  history.replaceState(null, '', `?stack=${encodeURIComponent(name)}`);
  tabs.querySelectorAll('button').forEach(b => b.classList.toggle('active', b.dataset.stack === name));
  setPanel(emptyPanel());
  code.hidden = true;
  const got = await source.load(name);
  if (got.kind === 'refused') {
    st = null;
    title.replaceChildren(h('h1', {}, name), h('p', { class: 'refused' }, 'The resolver refuses this stack: ', h('code', {}, got.message.trim())));
    tools.replaceChildren();
    svg.replaceChildren();
    return;
  }
  const s = got.stack;
  title.replaceChildren(h('h1', {}, name),
    h('p', {}, `Components: core${s.components.length ? ', ' + s.components.join(', ') : ''} · ${s.instances.length} instances`));
  st = { name, stack: s, graph: buildGraph(s), view: { cards: [], links: [] }, expanded: new Set(), focus: null, sources: null };
  const mine = st;
  source.sources(name).then(x => { mine.sources = x; });
  drawTools(st);
  await draw();
}

(async () => {
  const names = await source.list();
  tabs.replaceChildren(...names.map(n => {
    const b = h('button', { 'data-stack': n }, n);
    b.onclick = () => show(n);
    return b;
  }));
  const want = new URLSearchParams(location.search).get('stack');
  if (names.length) await show(want && names.includes(want) ? want : names[0]);
})();
