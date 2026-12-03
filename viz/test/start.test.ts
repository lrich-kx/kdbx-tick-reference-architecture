import { describe, expect, it } from 'vitest';
import {
  allStackFiles, baseComponents, baseScale, compositionTitle, decodeComposition, editUrl, encodeComposition, fallbackModel,
  fileKey, normalize, rootFacts, sharedNames, shq, stackUrl, validFileName, validName,
  type Composition, type Fact, type StartModel,
} from '../src/start';

const fact = (name: string, over: Partial<Fact> = {}): Fact => ({
  name, dir: name, purpose: '', copies: 1, ...over,
});
const root = (name: string, components: string[], scale: number | null = null) => ({
  name, components, scale, knobs: {}, resolves: true, instances: 6, exposed: ['gateway'], refusal: null, command: '', vizCommand: '',
});
const model: StartModel = {
  core: '2.2.0', readOnly: false,
  roots: [root('core', []), root('iw', ['intraday-writedown']), root('qs2', ['query-scaling'], 2)],
  components: [fact('intraday-writedown'), fact('query-scaling'), fact('query-api')],
  repos: [
    { name: 'kx-auth', path: '/src/kx-auth', missing: false, addons: [fact('envoy-gateway-ra'), fact('dashboards')],
      stackFiles: [{ name: 'team', repo: 'kx-auth', components: ['query-api'], addons: ['addons/envoy'], scale: 3 }] },
    { name: 'other', path: '/src/other', missing: false, addons: [fact('dashboards'), fact('query-api')], stackFiles: [] },
    { name: 'gone', path: '/nowhere', missing: true, addons: [], stackFiles: [] },
  ],
  stackFiles: [{ name: 'mine', repo: null, components: ['intraday-writedown'], addons: [], scale: null }],
};
const comp = (over: Partial<Composition>): Composition => ({ base: 'core', file: '', components: [], addons: [], scale: null, ...over });

describe('a composition and its URL', () => {
  it('names a root stack alone as ?stack=<name>, the URL the documentation site already uses', () => {
    expect(stackUrl(comp({ base: 'iw' }))).toBe('?stack=iw');
    expect(decodeComposition('?stack=iw')).toEqual(comp({ base: 'iw' }));
  });

  it('round-trips components, add-ons by repository and name, and the scale', () => {
    const c = comp({ base: 'qs2', components: ['intraday-writedown', 'query-api'], addons: [{ repo: 'kx-auth', name: 'envoy-gateway-ra' }, { repo: 'other', name: 'dashboards' }], scale: 3 });
    expect(encodeComposition(c)).toBe('stack=qs2&c=intraday-writedown,query-api&x=kx-auth:envoy-gateway-ra,other:dashboards&scale=3');
    expect(decodeComposition(encodeComposition(c))).toEqual(c);
  });

  it('round-trips a stack file as the base, in the config directory or a repository', () => {
    for (const file of ['mine', 'kx-auth:team']) {
      const c = comp({ base: '', file, components: ['query-api'] });
      expect(decodeComposition(encodeComposition(c))).toEqual(c);
    }
    expect(encodeComposition(comp({ base: '', file: 'kx-auth:team' }))).toBe('file=kx-auth:team');
  });

  it('never carries a path: an add-on or a file that is not a plain name is no composition', () => {
    for (const q of ['stack=core&x=/etc/passwd', 'stack=core&x=probe', 'stack=core&x=repo:../x', 'stack=core&x=a/b:c', 'stack=core&c=a/b',
      'stack=core&c=x;y', 'file=../../etc/passwd', 'file=a:b:c', 'file=.hidden', 'stack=../x', 'stack=core&scale=0', 'stack=core&scale=abc',
      'stack=core&scale=1000', 'stack=core&file=mine', ''])
      expect(decodeComposition(q), q).toBeNull();
  });

  it('drops a tick given twice', () => {
    expect(decodeComposition('stack=core&c=query-api,query-api&x=r:a,r:a')).toEqual(comp({ components: ['query-api'], addons: [{ repo: 'r', name: 'a' }] }));
  });

  it('gives the start page the same composition back with edit=1', () => {
    const c = comp({ base: 'iw', components: ['query-api'], scale: 2 });
    expect(editUrl(c)).toBe('?edit=1&stack=iw&c=query-api&scale=2');
    expect(decodeComposition(editUrl(c))).toEqual(c);
  });
});

describe('titles', () => {
  it('titles a composition by its parts', () => {
    expect(compositionTitle(comp({ base: 'iw', addons: [{ repo: 'kx-auth', name: 'envoy-gateway-ra' }, { repo: 'kx-auth', name: 'dashboards' }] })))
      .toBe('iw + envoy-gateway-ra + dashboards');
    expect(compositionTitle(comp({ base: '', file: 'kx-auth:team', components: ['query-api'] }))).toBe('team + query-api');
  });

  it('shows an add-on with its repository when two repositories, or the repository itself, hold the name', () => {
    const shared = sharedNames(model);
    expect([...shared].sort()).toEqual(['dashboards', 'query-api']);
    expect(compositionTitle(comp({ base: 'iw', addons: [{ repo: 'other', name: 'dashboards' }, { repo: 'kx-auth', name: 'envoy-gateway-ra' }] }), shared))
      .toBe('iw + other:dashboards + envoy-gateway-ra');
  });
});

describe('what the start page lists', () => {
  it('lists stack files from the config directory and from each repository', () => {
    expect(allStackFiles(model).map(fileKey)).toEqual(['mine', 'kx-auth:team']);
  });

  it('fixes the base\'s components and takes its scale', () => {
    expect(baseComponents(model, { base: 'iw', file: '' })).toEqual(['intraday-writedown']);
    expect(baseComponents(model, { base: '', file: 'kx-auth:team' })).toEqual(['query-api']);
    expect(baseComponents(model, { base: 'local', file: '' }, { components: ['query-scaling'], addons: ['probe'], scale: '2', file: '' })).toEqual(['query-scaling']);
    expect(baseScale(model, { base: 'qs2', file: '' })).toBe(2);
    expect(baseScale(model, { base: '', file: 'kx-auth:team' })).toBe(3);
    expect(baseScale(model, { base: 'core', file: '' })).toBeNull();
  });

  it('keeps a composition free of what its base already holds', () => {
    expect(normalize(model, comp({ base: 'qs2', components: ['query-scaling', 'query-api', 'query-api'], scale: 2 })))
      .toEqual(comp({ base: 'qs2', components: ['query-api'], scale: null }));
    expect(normalize(model, comp({ base: 'qs2', scale: 3 })).scale).toBe(3);
  });

  it('says what a snapshot knows about a root stack', () => {
    expect(rootFacts(model.roots[2])).toBe('6 instances · exposes gateway · scale 2');
    expect(rootFacts({ ...model.roots[0], instances: 1, exposed: [] })).toBe('1 instance · exposes nothing');
    expect(rootFacts({ ...model.roots[0], resolves: null, instances: null })).toBe('no snapshot');
    expect(rootFacts({ ...model.roots[0], knobs: { VECTOR_HDB_COUNT: '2' } })).toBe('6 instances · exposes gateway · VECTOR_HDB_COUNT=2');
  });

  it('lists the stacks by name where there is no start.json', () => {
    const m = fallbackModel(['core', 'iw']);
    expect(m.readOnly).toBe(true);
    expect(m.roots.map(r => r.name)).toEqual(['core', 'iw']);
    expect(rootFacts(m.roots[0])).toBe('no snapshot');
  });
});

describe('names', () => {
  it('takes a component name of letters, digits, _ and - only', () => {
    expect(['intraday-writedown', 'a_b', 'X9'].every(validName)).toBe(true);
    expect(['', 'a/b', 'a b', '..', 'a.b', 'a;b', 'a:b'].some(validName)).toBe(false);
  });

  it('takes a stack file or repository name with dots, but no slash, no "..", no leading dot', () => {
    expect(['team', 'kx-auth', 'v1.2', 'a_b'].every(validFileName)).toBe(true);
    expect(['', '.env', '..', 'a..b', 'a/b', '../x', 'a b', 'a\\b'].some(validFileName)).toBe(false);
  });

  it('quotes a word for a shell only when it must', () => {
    expect(shq('/home/me/stacks/team.stack.env')).toBe('/home/me/stacks/team.stack.env');
    expect(shq('/home/me/my stacks/a.stack.env')).toBe("'/home/me/my stacks/a.stack.env'");
    expect(shq("it's")).toBe("'it'\\''s'");
  });
});
