// The graph -> positions, with ELK's layered algorithm. Edges are given to ELK in the direction data moves, so
// the layers run down the data path: feeds, tickerplant, real-time, history, query. An edge with no data
// (register) or data both ways is laid out from provider to needer. An edge from an exposed instance (a gateway:
// what clients reach) to an internal one is laid out the other way and its route turned back, so the way in sits at
// the bottom even when the query path runs on from it (GW -> QR -> QP in query-scaling).

import ELK from 'elkjs/lib/elk.bundled.js';
import type { ElkExtendedEdge, ElkNode } from 'elkjs/lib/elk-api';

export interface LNode { id: string; width: number; height: number; exposed?: boolean; }
export interface LEdge { id: string; source: string; target: string; }
export interface Point { x: number; y: number; }
export interface Placed {
  nodes: Map<string, { x: number; y: number; width: number; height: number }>;
  edges: Map<string, Point[]>;
  width: number;
  height: number;
}

const elk = new ELK();

export async function layout(nodes: LNode[], edges: LEdge[], opts: { top?: number } = {}): Promise<Placed> {
  const exposed = new Set(nodes.filter(n => n.exposed).map(n => n.id));
  const flipped = new Set(edges.filter(e => exposed.has(e.source) && !exposed.has(e.target)).map(e => e.id));
  const graph: ElkNode = {
    id: 'root',
    layoutOptions: {
      'elk.algorithm': 'layered',
      'elk.direction': 'DOWN',
      'elk.edgeRouting': 'ORTHOGONAL',
      'elk.layered.nodePlacement.strategy': 'NETWORK_SIMPLEX',
      'elk.layered.crossingMinimization.semiInteractive': 'false',
      'elk.spacing.nodeNode': '36',
      'elk.layered.spacing.nodeNodeBetweenLayers': '64',
      'elk.spacing.edgeNode': '18',
      'elk.spacing.edgeEdge': '12',
      'elk.padding': `[top=${opts.top ?? 24},left=24,bottom=24,right=24]`,
    },
    children: nodes.map(n => ({ id: n.id, width: n.width, height: n.height })),
    edges: edges.map(e => (flipped.has(e.id) ? { id: e.id, sources: [e.target], targets: [e.source] } : { id: e.id, sources: [e.source], targets: [e.target] }) as ElkExtendedEdge),
  };
  const out = await elk.layout(graph);
  const placed: Placed = { nodes: new Map(), edges: new Map(), width: out.width ?? 0, height: out.height ?? 0 };
  for (const c of out.children ?? []) placed.nodes.set(c.id, { x: c.x ?? 0, y: c.y ?? 0, width: c.width ?? 0, height: c.height ?? 0 });
  for (const e of (out.edges ?? []) as ElkExtendedEdge[]) {
    const s = e.sections?.[0];
    if (!s) continue;
    const pts = [s.startPoint, ...(s.bendPoints ?? []), s.endPoint];
    placed.edges.set(e.id, flipped.has(e.id) ? pts.reverse() : pts);
  }
  return placed;
}
