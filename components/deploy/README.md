# Deployment extras

The q stack is deployed from its resolved form: `core/scripts/render.q` renders it for Docker
Compose and for Helm (the generic chart in `core/scripts/render/helm/`), and `core/scripts/stack.sh`
runs it on one host, all from the same `component.q` contracts ([ADDONS.md](../../ADDONS.md)). This
directory holds what sits beside that stack rather than in it. It is not a runtime component: it
adds no process, extends nothing, and `-components all` skips it.

## What is here

| Piece | Packages |
|---|---|
| `docker/enrich.Dockerfile`, `docker/entrypoints/enrich-entrypoint.sh`, `reload-ports.sh` | the dual-mode enrichment job (q plus the embedding stack), run with `docker run` |
| `docker/entrypoints/batch-entrypoint.sh` | a batch load in a container, with the same writer-first HDB refresh |
| `docker/mcp.Dockerfile` | the Python MCP server (mcp component) |
| `k8s/gpu/` | GPU time-slicing for a cluster (gpu component) |
| `aws/` | Terraform (VPC, EKS, storage, ECR, IAM, observability), carried from the reference. Its comments still name the values files of the retired hand-written chart |

```bash
docker build -f components/deploy/docker/enrich.Dockerfile -t kdbx-tick-enrich:dev .
docker build -f components/deploy/docker/mcp.Dockerfile -t kdbx-tick-mcp:dev .
```

The enrichment image needs the KDB-X distribution as `components/deploy/docker/kdb-x.tgz`
(operator-supplied, never committed) and a licence mounted at run time.

The rendered stack itself:

```bash
bash tests/resolver/compose-live.sh iw      # resolve, render compose, docker compose up, check, down
bash tests/resolver/helm-live.sh iw         # the same on a throwaway k3d cluster through the generic chart
```
