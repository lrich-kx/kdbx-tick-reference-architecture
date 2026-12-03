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
  addons?: Record<string, string>;   // add-on name -> its directory; a component is an add-on when it is a key
}

/** render.q's units.json (ADDONS.md, Outputs): what a renderer made of each instance and shared directory. */
export interface Unit {
  instance: string;
  unit: string;
  kind: string;            // service, Deployment, unit, program
  group?: string;
  image?: string;
  ports: number[];
  expose: Expose;
  serviceType?: string;
  replicas?: number;
}
export interface Volume {
  name: string;
  setting: string;
  path: string;
  kind: 'named' | 'pvc' | 'host' | string;
  writers: string[];
  readers: string[];
  claim?: string;
  accessMode?: string;
  storageClass?: string;
  size?: string;
}
export interface Units { target: string; project: string; units: Unit[]; volumes: Volume[]; }

/** The resolver's refusal.json (ADDONS.md, Outputs). */
export interface Refusal {
  kind: string;
  message: string;
  instances?: string[];
  setting?: string;
  capability?: string;
  flag?: string;
  component?: string;      // the component the refusal is about
  addon?: boolean;         // it is an add-on (given with -x): left out, and `stack` is the stack without it
  dir?: string;            // its directory
  fix?: string;            // kind stale: the command that regenerates its needs.q
  componentCore?: string;  // kind pin: the core it was written against
  core?: string;           // kind pin: this core
  stack: StackJson;
}
