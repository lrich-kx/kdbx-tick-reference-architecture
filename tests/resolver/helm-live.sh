#!/bin/bash
# tests/resolver/helm-live.sh — deploy a resolved stack with Helm on a throwaway k3d cluster and prove it runs.
#
#   resolve (service host mode, container settings)  ->  render helm (values.json)  ->  helm install
# then the same checks as compose-live.sh (live-lib.sh), through port-forwards. The image is the app target
# (repo baked in at /opt/ra), imported into the cluster, so nothing is pulled or mounted from this host.
#
# Usage: bash tests/resolver/helm-live.sh [stack] [extra-component-dir...]
#   e.g. the sample add-on, whose files reach the pods as ConfigMaps: helm-live.sh iw tests/resolver/fixtures/probe
#   A stack with the mcp component (helm-live.sh mcp) also applies components/mcp/k8s/mcp.yaml beside the chart
#   and makes a kdbx_query tool call through it, against the GW.
#   KEEP=1 leaves the cluster and release running. The cluster's kubeconfig is written under out/, so
#   ~/.kube/config and its current context are never touched.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_HOME="$(cd "$HERE/../.." && pwd)"
export RESOLVER_TMP="$HERE/.tmp"
Q="${Q:-$HOME/.kx/bin/q}"
. "$HERE/stacks.sh"
. "$HERE/live-lib.sh"
STACK="${1:-iw}"; shift 2>/dev/null
EXTRAS="$*"
IMAGE="${IMAGE:-kdbx-ra:app}"
CLUSTER="${CLUSTER:-ra-live}"
REL="ra-live"
OUT="$HERE/out/helm-live/$STACK"
LIC="${QLIC:-$HOME/.kx}/kc.lic"   # the licence directory, as the Compose mount and kdbx-docker use it
export KUBECONFIG="$HERE/out/helm-live/kubeconfig"
k() { kubectl "$@"; }

echo "── build $IMAGE (runtime image + core/, components/, config/, samples/ at /opt/ra) ──"
docker build -q --target app -t "$IMAGE" -f "$RA_HOME/core/scripts/render/docker/Dockerfile" "$RA_HOME" >/dev/null || { echo "build failed"; exit 1; }

echo "── resolve $STACK${EXTRAS:+ + $EXTRAS} for containers (service host mode) ──"
live_resolve "$STACK" "$OUT" "$EXTRAS" || { echo "resolve failed"; exit 1; }
"$Q" "$RA_HOME/core/scripts/render.q" -in "$OUT" -target helm -out "$OUT" -image "$IMAGE" -project "$REL" < /dev/null >/dev/null || { echo "render failed"; exit 1; }
# the add-on directories keep their own (host) paths in the pod; nothing else of this host may appear
python3 -c "import json;v=open('$OUT/values.json').read();[v:=v.replace(x,'') for x in json.load(open('$OUT/stack.json'))['extras']];print(v)" | grep -q "$RA_HOME"
[ $? -ne 0 ]; check $? "values.json carries no host paths but the add-on directories'"

echo "── k3d cluster $CLUSTER ──"
mkdir -p "$(dirname "$KUBECONFIG")"
# The kubelet's default eviction (5% free) taints the node with disk-pressure on a nearly full Docker disk,
# which leaves every pod Pending; evict only below 200Mi and garbage-collect images only when the disk is full.
if ! k3d cluster list "$CLUSTER" >/dev/null 2>&1; then
  k3d cluster create "$CLUSTER" --no-lb --k3s-arg "--disable=traefik@server:0" \
    --k3s-arg "--kubelet-arg=eviction-hard=nodefs.available<200Mi,imagefs.available<200Mi@server:0" \
    --k3s-arg "--kubelet-arg=image-gc-high-threshold=100@server:0" --k3s-arg "--kubelet-arg=image-gc-low-threshold=99@server:0" \
    --kubeconfig-update-default=false --kubeconfig-switch-context=false --wait >/dev/null 2>&1 || { echo "cluster create failed"; exit 1; }
fi
k3d kubeconfig write "$CLUSTER" --output "$KUBECONFIG" >/dev/null
k3d image import "$IMAGE" -c "$CLUSTER" >/dev/null 2>&1; check $? "imported $IMAGE into the cluster"
k create secret generic kx-license --from-file=kc.lic="$LIC" --dry-run=client -o yaml | k apply -f - >/dev/null

echo "── helm install ──"
# the chart keeps its claims on uninstall (helm.sh/resource-policy: keep), so a fresh run deletes them by label
helm uninstall "$REL" --wait >/dev/null 2>&1; k delete pvc -l app.kubernetes.io/instance="$REL" --wait >/dev/null 2>&1
helm install "$REL" "$RA_HOME/core/scripts/render/helm" -f "$OUT/values.json" --wait --timeout 5m >/dev/null 2>"$OUT/install.err"
check $? "every Deployment ready (helm install --wait)"
[ -s "$OUT/install.err" ] && sed 's/^/        /' "$OUT/install.err" | tail -5

want=$(live_services "$OUT")
ready=$(k get deploy -l app.kubernetes.io/instance=$REL -o jsonpath='{range .items[?(@.status.readyReplicas==1)]}{.metadata.name}{"\n"}{end}' | sort | tr '\n' ' ' | sed 's/ $//')
[ "$ready" = "$want" ]; check $? "ready Deployments = the resolved stack: $ready"
kexec() { k exec "deploy/$1" -c main -- sh -c "$2"; }
live_setup "$OUT" kexec
live_volumes "$OUT" kexec
# a writer of a shared directory is never run twice at once, and the release's pods share one node
wr=$(python3 -c "import json;print(' '.join(sorted(r['svc'] for r in json.load(open('$OUT/stack.json'))['instances'] if r.get('writes'))))")
rc=$(for d in $wr; do k get deploy "$d" -o jsonpath='{.spec.strategy.type}{"\n"}'; done | sort -u | tr '\n' ' ' | sed 's/ $//')
[ "$rc" = Recreate ]; check $? "every writer's Deployment is Recreate ($wr)"
nodes=$(k get pods -l app.kubernetes.io/instance=$REL -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort -u | wc -l | tr -d ' ')
[ "$nodes" = 1 ]; check $? "every pod of the release runs on one node ($nodes)"
pvcs=$(k get pvc -l app.kubernetes.io/instance=$REL -o jsonpath='{range .items[*]}{.metadata.name}{" "}{end}')
[ -n "$pvcs" ]; check $? "a claim per shared directory: $pvcs"
k get pods -l app.kubernetes.io/instance=$REL -o jsonpath='{range .items[*]}{.spec.containers[0].image}{"\n"}{end}' | sort -u | grep -qvx "$IMAGE"; [ $? -ne 0 ]; check $? "every pod runs $IMAGE (no repo mount)"

# Reach the GW and REST through port-forwards on their own numbers
GWP=$(live_port "$OUT" gw); RESTP=$(live_port "$OUT" rest)
pf=""
for p in $(echo "$GWP $RESTP" | tr ' ' '\n' | sort -u); do
  svc=$(python3 -c "import json;print(next(r['svc'] for r in json.load(open('$OUT/stack.json'))['instances'] if r.get('port')==$p))")
  k port-forward "svc/$svc" "$p:$p" >/dev/null 2>&1 & pf="$pf $!"
done
# a forward is usable once its local port accepts a connection
for p in $GWP $RESTP; do i=0; until nc -z localhost "$p" 2>/dev/null || [ $i -ge 30 ]; do sleep 1; i=$((i+1)); done; done
live_probe "$OUT" "$GWP" "$RESTP"

for d in $want; do k logs "deploy/$d" --all-containers --prefix 2>/dev/null; done > "$OUT/logs.txt"
live_no_errors "$OUT/logs.txt"
live_addon "$OUT" "$GWP" "$OUT/logs.txt"

# The MCP server is not q, so the chart has no row for it: its own manifest goes beside the release
if python3 -c "import json,sys;sys.exit('mcp' not in json.load(open('$OUT/stack.json'))['components'])"; then
  echo "── MCP: components/mcp/k8s/mcp.yaml ──"
  MCP_IMAGE=kdbx-ra:mcp; MCP_LOCAL=${MCP_LOCAL_PORT:-18000}
  docker build -q --target mcp -t "$MCP_IMAGE" -f "$RA_HOME/components/mcp/mcp.Dockerfile" "$RA_HOME/components/mcp/kdb-x-mcp-server" >/dev/null \
    && k3d image import "$MCP_IMAGE" -c "$CLUSTER" >/dev/null 2>&1; check $? "built $MCP_IMAGE and imported it"
  k apply -f "$RA_HOME/components/mcp/k8s/mcp.yaml" >/dev/null && k rollout status deploy/mcp --timeout 180s >/dev/null 2>&1
  check $? "the MCP Deployment is ready (its /ready probe: the GW round-trip works)"
  k port-forward svc/mcp "$MCP_LOCAL:8000" >/dev/null 2>&1 & pf="$pf $!"
  i=0; until nc -z localhost "$MCP_LOCAL" 2>/dev/null || [ $i -ge 30 ]; do sleep 1; i=$((i+1)); done
  MCP_URL="http://127.0.0.1:$MCP_LOCAL/mcp"; . "$RA_HOME/components/mcp/tests/mcp-lib.sh"
  mcp_probe
  k logs deploy/mcp > "$OUT/mcp.log" 2>&1
fi
kill $pf 2>/dev/null

if [ "${KEEP:-0}" = 1 ]; then echo "kept: KUBECONFIG=$KUBECONFIG; k3d cluster delete $CLUSTER"
else k3d cluster delete "$CLUSTER" >/dev/null 2>&1; rm -f "$KUBECONFIG"; fi
echo "---- helm-live $STACK: $([ $fails = 0 ] && echo PASS || echo "$fails failed")"
[ $fails = 0 ]
