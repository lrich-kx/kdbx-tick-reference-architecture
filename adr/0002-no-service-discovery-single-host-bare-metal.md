# 0002: No service discovery, and bare metal is one host

**Status:** Proposed, 2026-11-09, for review with Nick.

## Context

Other kdb+ frameworks decided they needed a discovery service. TorQ has its discovery process, and KX Sensors v3
runs etcd for discovery beside the systemd units it generates. Both let processes find each other at run time,
across hosts, and both put a control layer of the framework's own beside the host's service manager.

KDB-X Stacks leans on the orchestrators shops already run (systemd, supervisord, Docker Compose, Kubernetes) and
does not build one in q. ADR 0001 reinstated the systemd and supervisord targets on that basis. Both render with
`-hostMode local`, the same host model as the bash runner: every instance on one host.

Two questions follow from that, and people who know TorQ, Sensors or Insights will ask them:

1. How do processes find each other without a discovery service?
2. How does a stack span several hosts without containers?

## Decision

**No service discovery.** Processes find each other in one of three ways, and no stack-wide discovery service is
added:

- **A fixed dependency is a need, wired when the stack resolves.** The resolver fills the flag with its provider's
  port before anything starts (`-tpPort` is whatever provides `tickerplant`). Nothing is looked up at run time.
- **Anything that can join while the stack runs registers itself** with the one process that has to know about it:
  each QP with the QR (`.qr.register`), each HDB with the tickerplant (`.u.registerHdb`). This is the rule in
  RESOLVER.md, "Fixed needs, registered peers". The process registered with is written to understand it; it isn't
  a service the rest of the stack depends on.
- **On a container platform, finding a service is the platform's job,** like starting and restarting is. With
  `-hostMode service`, a need is filled with a service name (`-hdbHost hdb`) and Compose's or Kubernetes' DNS
  resolves it.

**Bare metal is one host.** The bash runner, systemd and supervisord run a stack on a single host, and KDB-X Stacks
will not support spreading one stack across several bare-metal hosts. A deployment that needs several hosts uses a
multi-host orchestrator, today the Helm target on Kubernetes.

## Alternatives considered

- **A discovery service (a q discovery process as in TorQ, or etcd as in Sensors).** Not taken. It adds a
  run-time dependency that every stack must carry, including the smallest stack on a laptop, and its lifecycle
  (watching, restarting, reconciling) overlaps with what the host's orchestrator already does. Every stack so far
  is a small set of well-understood processes with specific needs, and resolve-time wiring covers it.
- **Multi-host bare metal with host placement at resolve time.** The stack description would say which instance
  runs on which host, and the resolver would write `host:port` into the command lines. No discovery service is
  needed, so it is consistent with the first decision. Rejected anyway: it makes each bare-metal target responsible
  for distributing rendered files, ordering start-up across hosts, and failure across hosts. That is the work a
  multi-host orchestrator already does, and does better.
- **A service mesh.** Out of scope: a mesh brings mTLS and traffic policy on top of a platform's own discovery.
  A deployment that wants one can add it around the Helm target without KDB-X Stacks knowing.

## Consequences

- The resolver stays a pure composer and the renderers stay thin. Nothing in the core q code discovers or
  watches peers, apart from the registration points named above.
- Every stack we have imagined so far runs on a laptop with no infrastructure beyond what its own components need:
  no etcd, no registry, no mesh. (gpu needs a GPU; doc-ingest needs Python with pykx and transformers.)
- A component whose instances join at run time must name the role they register with, and that role must accept
  the registration. This is a pattern for a component's author to follow, not a framework service.
- Clients outside the stack find it through exposed instances at fixed ports (the GW on `GW_PORT`), or through the
  platform's own service and ingress.
- Shops that run kdb+ across several bare-metal hosts today will need Kubernetes, or a stack per host with
  integrations between them, to adopt KDB-X Stacks. This is a real cost for some of them, and we are choosing it.

## When to revisit

Proposed, for review. Revisit if:

1. a component needs to find instances that no single role can register (for example, peers across stacks), or
2. a design-partner deployment can't run Kubernetes and can't be split into one stack per host.
