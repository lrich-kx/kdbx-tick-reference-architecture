// The resolver's stack.json (ADDONS.md, Outputs), as the visualizer reads it. Fields the resolver writes only
// when set are optional.

export type Flow = 'pull' | 'push' | 'both' | 'register';
export type Expose = 'internal' | 'loopback' | 'public';

export interface Instance {
  name: string;
  role: string;
  port: number;
  token: string;
  svc?: string;
  expose: Expose;
  from: string[];
  load: string[];
  after: string[];
  env: Record<string, string>;
  cmd: string[];
  index?: number;
  host?: string;
  settings?: string[];
  provides?: string[];
  writes?: string[];
  reads?: string[];
  mounts?: unknown[];
  ready?: [string, string] | string[];
  resources?: unknown;
  placement?: unknown;
  image?: string;
  replaces?: string;     // the component whose role of this name it replaced
}

export interface Capability {
  capability: string;
  providers: string[];
  neededBy: string[];
  flow?: Flow[];
  external: boolean;
  meaning: string;
  note: string;
}

export interface StackJson {
  instances: Instance[];
  env: Record<string, string>;
  capabilities: Capability[];
  hostMode?: string;
  components: string[];
  modules: string[];
  extras: string[];
}
