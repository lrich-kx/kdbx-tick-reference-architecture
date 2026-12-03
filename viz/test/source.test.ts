// What the page sends viz.sh's server: X-Viz: 1 on the two GETs that make it write or run registered code
// (api/open and a refresh of the start page's model), and on no other read; and the command a save answers with.
import { afterEach, describe, expect, it, vi } from 'vitest';
import { pickSource } from '../src/source';

const answer = (body: unknown) => new Response(JSON.stringify(body), { headers: { 'content-type': 'application/json' } });
const xviz = (init?: RequestInit) => new Headers(init?.headers).get('X-Viz');

describe('the source, under viz.sh', () => {
  afterEach(() => vi.unstubAllGlobals());
  const calls: [string, RequestInit | undefined][] = [];
  const stub = () => {
    calls.length = 0;
    vi.stubGlobal('fetch', vi.fn(async (url: string, init?: RequestInit) => { calls.push([url, init]); return answer({ id: 'c-1', roots: [] }); }));
  };

  it('opens a composition with X-Viz: 1', async () => {
    stub();
    await pickSource().open({ base: 'iw', file: '', components: ['query-api'], addons: [], scale: null });
    expect(calls.map(([u, i]) => [u, xviz(i)])).toEqual([['api/open?stack=iw&c=query-api', '1']]);
  });

  it('refreshes the start page\'s model with X-Viz: 1, and reads it without', async () => {
    stub();
    const s = pickSource();
    await s.start(true);
    await s.start();
    expect(calls.map(([u, i]) => [u, xviz(i)])).toEqual([['api/info.json', null], ['api/start.json?refresh=1', '1'], ['api/start.json', null]]);
  });

  it('carries the command the server gave for a saved file', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => answer({ ok: true, name: 'mine', file: '/cfg/mine.stack.env', stackCommand: 'core/scripts/stack.sh up -f /cfg/mine.stack.env' })));
    const r = await pickSource().save({ base: 'iw', file: '', components: [], addons: [], scale: null }, 'mine', '', false);
    expect(r.ok && r.stackCommand).toBe('core/scripts/stack.sh up -f /cfg/mine.stack.env');
  });
});
