// Spike: the draw.io "sketch" house style (arch/STYLE.md) over the rendered SVG. render.ts draws as before; this pass
// puts a rough.js copy (the library draw.io's sketch mode uses) in front of each shape and leaves the original in place,
// transparent, so hit-testing, selection classes, the live layer and the simulation all still find what they expect.
// ?sketch=0 turns it off.

import rough from 'roughjs';
import type { Options } from 'roughjs/bin/core';

const NS = 'http://www.w3.org/2000/svg';
export const sketchOn = new URLSearchParams(location.search).get('sketch') !== '0';
if (sketchOn) { document.documentElement.dataset.style = 'sketch'; document.documentElement.dataset.theme = 'light'; }

const gen = rough.generator();
// draw.io: sketch=1;curveFitting=1;jiggle=2;hachureGap=4 (jiggle is rough's roughness)
const BASE: Options = { roughness: 1.6, bowing: 1, curveFitting: 1, hachureGap: 4, fillStyle: 'hachure', hachureAngle: -41 };

/** The shapes that get a sketched copy; anything else (row boxes, hit paths, live and sim overlays) is left alone. */
const SKETCHED = ['.card-body', '.card-shadow', '.dir-body', '.dir-top', '.refused-body', '.missing-body', '.badge-expose',
  '.prov rect', '.copy-fix rect', '.frame rect', '.link-line'].join(',');
/** Header bands become a sketched rule under the title. */
const HEADS = '.card-head, .refused-head';

const seedOf = (s: string) => { let h = 7; for (const c of s) h = (h * 31 + c.charCodeAt(0)) | 0; return (Math.abs(h) % 2 ** 30) + 1; };
const num = (e: Element, a: string) => parseFloat(e.getAttribute(a) ?? '0') || 0;
const paint = (v: string) => (!v || v === 'none' || v.startsWith('rgba(0, 0, 0, 0)') ? undefined : v);

function roundRect(x: number, y: number, w: number, h: number, r: number) {
  r = Math.min(r, w / 2, h / 2);
  return `M${x + r},${y} H${x + w - r} Q${x + w},${y} ${x + w},${y + r} V${y + h - r} Q${x + w},${y + h} ${x + w - r},${y + h}`
    + ` H${x + r} Q${x},${y + h} ${x},${y + h - r} V${y + r} Q${x},${y} ${x + r},${y} Z`;
}

function append(g: SVGGElement, drawable: ReturnType<typeof gen.path>) {
  const o = drawable.options;
  for (const s of drawable.sets) {
    const e = document.createElementNS(NS, 'path');
    e.setAttribute('d', gen.opsToPath(s));
    const [cls, fill, stroke, w] = s.type === 'path' ? ['sk-line', 'none', o.stroke, o.strokeWidth]
      : s.type === 'fillSketch' ? ['sk-fill', 'none', o.fill ?? 'none', o.fillWeight] : ['sk-solid', o.fill ?? 'none', 'none', 0];
    e.setAttribute('class', cls);
    e.setAttribute('fill', fill);
    e.setAttribute('stroke', stroke);
    e.setAttribute('stroke-width', String(w));
    g.append(e);
  }
}

function sketchOne(e: SVGGraphicsElement, key: string) {
  const cs = getComputedStyle(e);
  const stroke = paint(cs.stroke), fill = paint(cs.fill);
  const sw = parseFloat(cs.strokeWidth) || 1;
  const small = e.tagName === 'rect' && num(e, 'height') < 24;           // badges and buttons: less wobble, solid
  const isLink = e.classList.contains('link-line');
  const outlineOnly = e.classList.contains('card-shadow') || e.closest('.frame') !== null;
  const opts: Options = {
    ...BASE, seed: seedOf(key), stroke: stroke ?? 'none', strokeWidth: sw,
    roughness: small ? 0.6 : isLink ? 1.2 : BASE.roughness,
    fill: outlineOnly || isLink ? undefined : fill, fillStyle: small ? 'solid' : 'hachure', fillWeight: 0.5,
    disableMultiStroke: small,
  };
  const dash = cs.strokeDasharray && cs.strokeDasharray !== 'none' ? cs.strokeDasharray : undefined;
  const g = document.createElementNS(NS, 'g') as SVGGElement;
  g.setAttribute('class', `sk ${[...e.classList].map(c => `sk-of-${c}`).join(' ')}`);
  g.setAttribute('pointer-events', 'none');
  if (e.getAttribute('transform')) g.setAttribute('transform', e.getAttribute('transform')!);

  let d = '';
  if (e.tagName === 'rect') d = roundRect(num(e, 'x'), num(e, 'y'), num(e, 'width'), num(e, 'height'), Math.max(num(e, 'rx'), small ? num(e, 'rx') : 8));
  else if (e.tagName === 'path') d = e.getAttribute('d') ?? '';
  // a solid base under a filled shape: the stack-of-N mask, so what is behind (back boxes, edges) does not show through the hachure
  if (!isLink && (fill || outlineOnly) && !e.closest('.frame')) {
    const base = document.createElementNS(NS, e.tagName === 'ellipse' ? 'ellipse' : 'path');
    if (e.tagName === 'ellipse') for (const a of ['cx', 'cy', 'rx', 'ry']) base.setAttribute(a, e.getAttribute(a)!);
    else base.setAttribute('d', d);
    base.setAttribute('class', 'sk-base');
    g.append(base);
  }
  if (e.tagName === 'ellipse') append(g, gen.ellipse(num(e, 'cx'), num(e, 'cy'), num(e, 'rx') * 2, num(e, 'ry') * 2, opts));
  else append(g, gen.path(d, opts));
  if (dash) g.querySelectorAll('.sk-line').forEach(p => p.setAttribute('stroke-dasharray', dash));
  e.classList.add('sk-src');
  e.parentNode!.insertBefore(g, e.nextSibling);
}

function sketchHead(e: SVGGraphicsElement, key: string) {
  const body = e.parentNode?.querySelector<SVGGraphicsElement>('.card-body, .refused-body');
  const stroke = body ? paint(getComputedStyle(body).stroke) ?? '#000' : '#000';
  const y = num(e, 'y') + num(e, 'height'), x = num(e, 'x');
  const g = document.createElementNS(NS, 'g') as SVGGElement;
  g.setAttribute('class', 'sk sk-rule');
  g.setAttribute('pointer-events', 'none');
  append(g, gen.line(x + 6, y, x + num(e, 'width') - 6, y, { ...BASE, seed: seedOf(key), stroke, strokeWidth: 1, roughness: 1 }));
  e.classList.add('sk-src');
  e.parentNode!.insertBefore(g, e.nextSibling);
}

/** Put the sketch over everything render() drew. */
export function sketch(svg: SVGSVGElement) {
  if (!sketchOn) return;
  svg.classList.add('sketched');
  const keyOf = (e: Element, i: number) => `${e.closest('[data-id]')?.getAttribute('data-id') ?? ''}|${e.getAttribute('class')}|${i}`;
  svg.querySelectorAll<SVGGraphicsElement>(HEADS).forEach((e, i) => sketchHead(e, keyOf(e, i)));
  svg.querySelectorAll<SVGGraphicsElement>(SKETCHED).forEach((e, i) => { if (!e.closest('defs')) sketchOne(e, keyOf(e, i)); });
}
