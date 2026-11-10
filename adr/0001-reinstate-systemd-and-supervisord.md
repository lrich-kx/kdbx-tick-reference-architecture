# 0001: Reinstate the systemd and supervisord targets

**Status:** Accepted, 2026-11-08. Reverses the retirement recorded in [RESOLVER.md](../RESOLVER.md) ("What was retired, and why"), dated 2026-11-05.

## Context

On 2026-11-05 the systemd and supervisord renderers were retired, with the bash launcher and the hand-kept Compose
file and Helm chart. The reason given was that no target except Compose and Helm was run, and that the RA should not
carry targets nobody runs. The resolver's output (`stack.json`) is unchanged by either choice, so the cost of keeping
them is only the renderers and the host-side installer.

The stack needs to run on hosts that have no container runtime, under the host's own service manager. Compose and
Helm do not cover that case.

## Decision

Reinstate both targets, rendered from the same resolved stack as Compose and Helm:

- **systemd**: a target unit, a ready unit, and one service unit per instance, with a drop-in per service for the
  account, the working directory and the sandbox paths.
- **supervisord**: one configuration file, one program per instance, in start order.
- **`install.sh`** (one script for both) installs the rendered files and creates the shared directories. It refuses
  to overwrite anything it did not render, shows a diff when an environment file changes, prints a plan of what
  would start, stop and restart, and starts nothing unless given `--apply`.

Both are rendered with `-hostMode local`, the same host model as the bash runner. Compose and Helm are unchanged: the
service fixture's output is byte-identical to before the change.

## Alternatives considered

- **Keep them retired.** Hosts without a container runtime would then write units by hand, which is what the
  retirement replaced, with no check against the resolver.
- **Generate the units on the host from the resolver.** Rejected. The host would need the resolver and q at the same
  path as the machine that resolved it, and the rendered output is meant to be distributed as it is.

## Consequences

- Two more renderers and an installer to keep in step with the resolver. The readiness forms are read by one shared
  function (`readyOf`) for all four targets, and tests cover the output of both new targets.
- `install.sh` changes the host (`/etc`, the service manager). It is the only part that does, and it does not start
  anything.
- Run end to end in a Rocky 9 VM (systemd 252, EPEL's supervisor 4.2.5) on 2026-11-08: start, readiness order, a
  killed instance restarted, a clean stop on SIGTERM, and scaling with every untouched instance keeping its pid. Open:
  whether the units should set `ProtectSystem=`, without which their sandbox paths enforce nothing.
- `install.sh` enables the systemd target at boot only with `--boot` (decided 2026-11-08): boot waits for the stack to be ready, and in the
  VM a stack that could not get ready held boot at `starting`.
- Scaling is a re-render and `install.sh --apply`, so the host never needs the resolver. The supervisord output has no
  `[group:]`: supervisor restarts every program of a group when any one changes (checked against supervisor 4.2.5),
  which would restart the whole stack on every scale.

- Both targets run a stack on one host. [ADR 0002](0002-no-service-discovery-single-host-bare-metal.md) records why that
  stays so, and why the stack needs no discovery service.

## When to retire them again

Proposed, for review. Retire either target again if:

1. no deployment has used it for a full release, or
2. keeping it working needs a target-specific branch in the core q code, which would also be needed by Compose or Helm, or
3. `install.sh` needs a per-host manual step that the rendered stack cannot express.
