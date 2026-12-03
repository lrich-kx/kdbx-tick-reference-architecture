// The deployment view and the refusal overlay, both laid over a stack view.
//
// Deployment: the stack view placed onto a target as render.q rendered it (units.json). Each instance card gains
// its unit and what it publishes; each shared directory becomes the volume behind it; the whole is framed by the
// target's grouping (Compose project, Helm release, systemd target, supervisord on one host).
//
// Refusal: what the resolver refused, marked on the rows it did resolve (refusal.json). A component it refused and
// left out (an add-on written for another core major, or with a stale needs.q) is a card of its own, with its fix.

import { wrap, type Card, type RefusedCard, type View } from './view';
import type { Refusal, Unit, Units, Volume } from './types';

export interface Frame { label: string; kind: string; }
export interface DeployView { view: View; frame: Frame; units: Units; }

const FRAME: Record<string, (u: Units) => string> = {
  compose: u => `Compose project ${u.project}`,
  helm: u => `Helm release ${u.project}`,
  systemd: u => `systemd target ${u.units[0]?.group ?? `${u.project}.target`}`,
  supervisord: () => 'supervisord on one host',
};
const VOLUME_KIND: Record<string, string> = { named: 'named volume', pvc: 'PVC', host: 'host directory' };

function unitRows(us: Unit[]): { label: string; value: string }[] {
  const u = us[0];
  const rows = [{ label: u.kind, value: us.length > 1 ? `${u.unit} … ${us[us.length - 1].unit}` : u.unit }];
  if (u.serviceType && u.serviceType !== 'ClusterIP') rows.push({ label: 'service', value: `${u.serviceType} :${u.ports.join(',')}` });
  else if (u.kind === 'service' && u.ports.length) rows.push({ label: 'published', value: u.ports.map(p => `:${p}`).join(' ') });
  if (u.image) rows.push({ label: 'image', value: u.image });
  return rows;
}

function volumeRows(v: Volume) {
  const rows = [{ label: v.kind === 'host' ? 'host path' : 'mount', value: v.path.replace(/^\$\{?RA_HOME\}?\//, '') }];
  if (v.claim) rows.push({ label: 'claim', value: v.claim });
  if (v.accessMode || v.size) rows.push({ label: 'access', value: [v.accessMode, v.size].filter(Boolean).join(' · ') });
  if (v.kind === 'pvc') rows.push({ label: 'storage class', value: v.storageClass || 'cluster default' });
  return rows;
}

export function deployView(view: View, units: Units): DeployView {
  const byInstance = new Map(units.units.map(u => [u.instance, u]));
  const bySetting = new Map(units.volumes.map(v => [v.setting, v]));
  const cards: Card[] = view.cards.map(c => {
    if (c.kind === 'instance') {
      const u = byInstance.get(c.instance.name);
      return u ? { ...c, rows: [...unitRows([u]), { label: 'q process', value: c.rows[0].value }] } : c;
    }
    if (c.kind === 'group') {
      const us = c.members.map(m => byInstance.get(m)).filter((u): u is Unit => !!u);
      return us.length ? { ...c, rows: [...unitRows(us), { label: 'q process', value: c.rows[0].value }] } : c;
    }
    if (c.kind !== 'dir') return c;
    const v = c.dir.settings.map(s => bySetting.get(s)).find(Boolean);
    return v ? { ...c, title: v.name, subtitle: `${VOLUME_KIND[v.kind] ?? v.kind} · ${c.dir.settings[0]}`, rows: volumeRows(v) } : c;
  });
  return { view: { cards, links: view.links }, frame: { label: (FRAME[units.target] ?? (u => u.target))(units), kind: units.units[0]?.kind ?? '' }, units };
}

export interface Marks { cards: string[]; links: string[]; dangling: { from: string; label: string }[]; }

const cardFor = (v: View, instance: string) =>
  v.cards.find(c => (c.kind === 'instance' && c.instance.name === instance) || (c.kind === 'group' && c.members.includes(instance)))?.id;

export function refusalMarks(v: View, r: Refusal): Marks {
  const m: Marks = { cards: [], links: [], dangling: [] };
  const add = (id: string | undefined) => { if (id && !m.cards.includes(id)) m.cards.push(id); };
  for (const i of r.instances ?? []) add(cardFor(v, i));
  if (r.kind === 'writers' && r.setting) {
    const d = v.cards.find(c => c.kind === 'dir' && c.dir.settings.includes(r.setting!));
    if (d) {
      add(d.id);
      for (const l of v.links) if (l.kind === 'write' && l.target === d.id && m.cards.includes(l.source)) m.links.push(l.id);
    }
  }
  if (r.kind === 'unmet' && r.instances?.[0]) {
    const from = cardFor(v, r.instances[0]);
    if (from) m.dangling.push({ from, label: `${r.flag ?? ''} needs ${r.capability ?? ''}`.trim() });
  }
  return m;
}

/** The characters of a refused card's text that fit a line (sans 10.5px in a 196px card). */
const REFUSED_COLS = 30;

/** The card of a component the resolver refused and left out, or null when the refusal names none. It holds the
 *  component's name, the refusal's kind, the reason in the resolver's words (less the name it opens with and the
 *  fix it closes with, which the card draws apart), and the fix: the command the resolver gave (kind stale), or for
 *  another core major (kind pin) what must be done, which no command does. */
export function refusedCard(r: Refusal): RefusedCard | null {
  const name = r.component ?? (r.addon && r.dir ? r.dir.replace(/\/+$/, '').split('/').pop() : undefined);
  if (!name) return null;
  const what = r.addon ? 'add-on' : 'component';
  let reason = r.message.trim();
  for (const p of [`component ${name}: `, `component ${name} `]) if (reason.startsWith(p)) { reason = reason.slice(p.length); break; }
  if (r.fix) { const k = reason.indexOf(`; run ${r.fix}`); if (k >= 0) reason = reason.slice(0, k); }
  let note: string | undefined;
  if (r.kind === 'pin') {
    reason = `written against core ${r.componentCore ?? '?'}; this core is ${r.core ?? '?'}`;
    note = `The ${what} must be updated for core ${r.core ?? 'this core'}.`;
  }
  return {
    id: `refused:${name}`, kind: 'refused', title: name, subtitle: `${what} · refused (${r.kind})`,
    rows: [], provenance: [], component: name, refusal: r.kind, addon: !!r.addon, dir: r.dir, reason,
    ...(r.fix ? { fix: r.fix } : {}), ...(note ? { note } : {}),
    lines: [...wrap(reason, REFUSED_COLS), ...(note ? ['', ...wrap(note, REFUSED_COLS)] : [])],
  };
}
