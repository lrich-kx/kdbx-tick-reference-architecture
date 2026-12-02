import './style.css';
import { buildGraph } from './model';
import { layout } from './layout';
import { CARD_W, buildView, cardHeight } from './view';
import { render, select } from './render';
import { cardPanel, emptyPanel, h, linkPanel } from './panel';
import { staticSource, type Source } from './source';

const source: Source = staticSource();

const app = document.getElementById('app')!;
const tabs = h('nav', { class: 'tabs' });
const title = h('div', { class: 'title' });
const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
svg.classList.add('stack');
const canvas = h('div', { class: 'canvas' }, svg);
const panel = h('aside', { class: 'panel' }, emptyPanel());
const legend = h('div', { class: 'legend' },
  ...(['pull', 'push', 'both', 'register'] as const).map(f => h('span', { class: `legend-item flow-${f}` }, h('i', {}), f)));
app.append(h('header', {}, h('div', { class: 'brand' }, 'KDB-X STACKS · STACK VISUALIZER'), tabs), title,
  h('main', {}, h('div', { class: 'stage' }, canvas, legend), panel));

const setPanel = (n: HTMLElement) => panel.replaceChildren(n);

async function show(name: string) {
  history.replaceState(null, '', `?stack=${encodeURIComponent(name)}`);
  tabs.querySelectorAll('button').forEach(b => b.classList.toggle('active', b.dataset.stack === name));
  setPanel(emptyPanel());
  const got = await source.load(name);
  if (got.kind === 'refused') {
    title.replaceChildren(h('h1', {}, name), h('p', { class: 'refused' }, 'The resolver refuses this stack: ', h('code', {}, got.message.trim())));
    svg.replaceChildren();
    return;
  }
  const s = got.stack;
  title.replaceChildren(h('h1', {}, name),
    h('p', {}, `Components: core${s.components.length ? ', ' + s.components.join(', ') : ''} · ${s.instances.length} instances`));
  const view = buildView(buildGraph(s));
  const placed = await layout(
    view.cards.map(c => ({ id: c.id, width: CARD_W, height: cardHeight(c) })),
    view.links.map(l => ({ id: l.id, source: l.source, target: l.target })));
  render(svg, view, placed, {
    onCard: c => { select(svg, c.id); setPanel(cardPanel(c)); },
    onLink: l => { select(svg, l.id); setPanel(linkPanel(l)); },
    onBackground: () => { select(svg, null); setPanel(emptyPanel()); },
  });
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
