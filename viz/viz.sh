#!/bin/bash
# viz/viz.sh -c <components> [-x <dir>[,<dir>...]] [-scale N] [-port P] [-e envfile] [-o outdir]
#
# See your own stack in the Stack Visualizer, add-ons included. Resolves the stack (core/scripts/resolve.q, the
# flags stack.sh takes: -c components, -x add-on dirs, -scale, -e settings file) into OUT/stacks/local/, and serves
# the app (viz/dist, built first when missing) with OUT at /stacks/ on http://localhost:<port>/ (default 5180).
# The page can switch components through /api/resolve?components=a,b, which re-resolves `local` in place.
#
# Read-only toward the repo and any running stack: writes only under OUT (default a fresh directory under
# ${TMPDIR:-/tmp}; -o <dir> to choose), starts no stack process, connects to no instance. Ctrl-C stops the server.
#
# viz/viz.sh --live [-runner bash|compose|systemd|supervisord|kubernetes] [-c ...] [-e envfile] [-live-port P]
#                   [-project NAME] [-host H] [-namespace NS] [-prometheus URL|svc:<ns>/<service>:<port>]
#
# The live layer, beside a stack that is already running: also starts the bridge (viz/scripts/bridge.q) on
# 127.0.0.1:<live-port> (default port+1), which GETs each instance's /health, /ready and /metrics, asks the runner
# for its own report (stack.sh summary, systemctl show, supervisorctl status, docker compose ps, kubectl get) and
# pushes both to the page over a websocket. It starts, stops and writes nothing in the stack. Give the -c, -e, -x and
# -scale the stack was started with; on the bash runner the installed stack ($PROCESS_LOG_DIR/.stack) is drawn.
# The stack needs METRICS_ENABLED=1. The bridge stops when the server does. See viz/README.md, Live.
set -u
RA_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; export RA_HOME
VIZ="$RA_HOME/viz"
Q="${Q:-$HOME/.kx-modules/bin/q}"; [ -x "$Q" ] || Q=$(command -v q) || { echo "viz.sh: no q found (set Q=)" >&2; exit 1; }

abs() { case $1 in /*) printf '%s' "$1" ;; *) printf '%s/%s' "$PWD" "$1" ;; esac; }
comps=""; extra=""; scale=""; port=5180; envfile=""; out=""; mode=serve
live=""; runner=bash; lport=""; project=kdbx-tick; lhost=127.0.0.1; ns=default; prom=""
while [ $# -gt 0 ]; do
  case $1 in
    -c) comps=${2-}; shift 2 ;;
    -x) IFS=, read -ra xs <<< "${2-}"
        for x in "${xs[@]+"${xs[@]}"}"; do [ -n "$x" ] || continue; [ -f "$(abs "$x")/component.q" ] || { echo "viz.sh: no component.q in $x" >&2; exit 1; }
          extra="$extra${extra:+,}$(abs "$x")"; done; shift 2 ;;
    -scale) scale=${2-}; shift 2 ;;
    -port) port=${2-}; shift 2 ;;
    -e) [ -f "${2-}" ] || { echo "viz.sh: config file not found: ${2-}" >&2; exit 1; }; envfile=$(abs "$2"); shift 2 ;;
    -o) out=$(abs "${2-}"); shift 2 ;;
    --live) live=1; shift ;;
    -runner) runner=${2-}; shift 2 ;;
    -live-port) lport=${2-}; shift 2 ;;
    -project) project=${2-}; shift 2 ;;
    -host) lhost=${2-}; shift 2 ;;
    -namespace) ns=${2-}; shift 2 ;;
    -prometheus) prom=${2-}; shift 2 ;;
    --resolve) mode=resolve; comps=${2-}; shift 2 ;;   # internal: serve.q's re-resolve
    -h|--help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Usage: viz.sh -c <components> [-x <dirs>] [-scale N] [-port P] [-e envfile] [-o outdir] [--live [-runner R] [-live-port P] [-project N] [-host H] [-namespace NS] [-prometheus U]]" >&2; exit 1 ;;
  esac
done
case $port in ''|*[!0-9]*) echo "viz.sh: bad -port: $port" >&2; exit 1 ;; esac
if [ -n "$live" ]; then
  case $runner in bash|compose|systemd|supervisord|kubernetes) ;; *) echo "viz.sh: -runner is bash, compose, systemd, supervisord or kubernetes (got '$runner')" >&2; exit 1 ;; esac
  [ -n "$lport" ] || lport=$((port+1))
  case $lport in ''|*[!0-9]*) echo "viz.sh: bad -live-port: $lport" >&2; exit 1 ;; esac
  for v in "$project" "$lhost" "$ns"; do case $v in ''|*[!A-Za-z0-9._-]*) echo "viz.sh: not a usable name: '$v'" >&2; exit 1 ;; esac; done
  case $prom in ''|http://*|https://*|svc:*/*:*) ;; *) echo "viz.sh: -prometheus is an http(s) URL or svc:<namespace>/<service>:<port>" >&2; exit 1 ;; esac
  case $prom in *[!A-Za-z0-9._:/=-]*) echo "viz.sh: -prometheus holds a character that is not allowed" >&2; exit 1 ;; esac
  command -v curl > /dev/null || { echo "viz.sh: --live needs curl on PATH" >&2; exit 1; }
fi
[ "$mode" = resolve ] && { out=${VIZ_OUT:?}; extra=${VIZ_EXTRA-}; scale=${VIZ_SCALE-}; }
if [ -z "$out" ]; then out=$(mktemp -d "${TMPDIR:-/tmp}/viz.XXXXXX") || exit 1; fi
mkdir -p "$out/stacks" || exit 1

# the caller's settings file, sourced so it overrides every component's defaults (as stack.sh -e does)
if [ -n "$envfile" ]; then set -a; . "$envfile"; set +a; fi

# resolve COMPONENTS: stacks/local/ is replaced whole; a refusal leaves its message in refused.txt. Returns 0 resolved.
resolve_local() {
  local work="$out/stacks/.work" dst="$out/stacks/local" msg rc=0
  rm -rf "$work"; mkdir -p "$work"
  msg=$("$Q" "$RA_HOME/core/scripts/resolve.q" -out "$work" -components "$1" -hostMode local \
        ${scale:+-scale "$scale"} ${extra:+-extra "$extra"} < /dev/null 2>&1) || rc=1
  [ -f "$work/stack.json" ] || rc=1
  if [ $rc = 0 ]; then
    if [ -n "$live" ]; then mkdir -p "$out/live" && cp "$work/stack.env" "$out/live/stack.env"; fi   # the bridge reads the TLS settings here; not served
    rm -f "$work/stack.tsv" "$work/stack.env" "$work/stack.modules" "$work/refusal.json"
    [ -f "$VIZ/scripts/sources.q" ] && { "$Q" "$VIZ/scripts/sources.q" -in "$work" -out "$work/sources.json" < /dev/null > /dev/null 2>&1 \
        || rm -f "$work/sources.json"; }
    [ -f "$VIZ/scripts/schemas.q" ] && { "$Q" "$VIZ/scripts/schemas.q" -in "$work" -out "$work/schemas.json" < /dev/null > /dev/null 2>&1 \
        || rm -f "$work/schemas.json"; }
  else
    rm -f "$work/stack.json" "$work/stack.tsv" "$work/stack.env" "$work/stack.modules"
    printf '%s\n' "$msg" > "$work/refused.txt"
  fi
  rm -rf "$dst"; mv "$work" "$dst"
  printf '["local"]\n' > "$out/stacks/index.json"
  return $rc
}
if [ "$mode" = resolve ]; then resolve_local "$comps"; exit $?; fi

# the app
if [ ! -f "$VIZ/dist/index.html" ]; then
  command -v npm > /dev/null || { echo "viz.sh: viz/dist is not built and npm is not on PATH; build it where npm exists (npm --prefix viz run build)" >&2; exit 1; }
  [ -d "$VIZ/node_modules" ] || npm --prefix "$VIZ" install || exit 1
  npm --prefix "$VIZ" run build || exit 1
fi

# what can be attached: component directories (not _template, not deploy) and each -x add-on's name
avail=""
for d in "$RA_HOME"/components/*/; do
  n=$(basename "$d"); case $n in _*|deploy) continue ;; esac
  [ -f "$d/component.q" ] && avail="$avail${avail:+,}$n"
done
xnames=""
IFS=, read -ra xs <<< "$extra"
for x in "${xs[@]+"${xs[@]}"}"; do
  n=$(sed -n 's/^[^/]*\.comp\.name: *`\([A-Za-z0-9_-]*\).*/\1/p' "$x/component.q" | head -1); [ -n "$n" ] || n=$(basename "$x")
  avail="$avail${avail:+,}$n"; xnames="$xnames${xnames:+,}$n"
done

resolve_local "$comps"; echo "viz: $([ -f "$out/stacks/local/stack.json" ] && echo resolved || echo "refused (see the page)")  [$out]" >&2

# --live: draw the stack that runs, render it for its runner, and start the bridge beside the server
if [ -n "$live" ]; then
  [ -f "$out/stacks/local/stack.json" ] || { echo "viz.sh: --live needs a stack that resolves: $(cat "$out/stacks/local/refused.txt" 2>/dev/null)" >&2; exit 1; }
  if [ "$runner" = bash ]; then
    # the bash runner installs what it started in $PROCESS_LOG_DIR/.stack: that, not a fresh resolve, is what runs
    pld=$(sed -n 's/^PROCESS_LOG_DIR=//p' "$out/live/stack.env" | head -1)
    pld=$(printf '%s' "$pld" | sed -e "s|\${RA_HOME}|$RA_HOME|g" -e "s|\$RA_HOME|$RA_HOME|g")
    if [ -f "$pld/.stack/stack.json" ] && [ -f "$pld/.stack/stack.env" ]; then
      cp "$pld/.stack/stack.json" "$out/stacks/local/stack.json"; cp "$pld/.stack/stack.env" "$out/live/stack.env"
      "$Q" "$VIZ/scripts/sources.q" -in "$out/stacks/local" -out "$out/stacks/local/sources.json" < /dev/null > /dev/null 2>&1 || rm -f "$out/stacks/local/sources.json"
      echo "viz: live on the stack installed under $pld" >&2
    else
      echo "viz: no stack is installed under $pld (stack.sh up starts one): drawing what these options resolve to" >&2
    fi
  else
    # the deployment view of the runner's target, with the unit names the orchestrator reports
    case $runner in compose) t=compose; hm=service ;; kubernetes) t=helm; hm=service ;; *) t=$runner; hm=local ;; esac
    r="$out/live/render"; rm -rf "$r"; mkdir -p "$r/resolved" "$r/rendered" "$out/stacks/local/deploy/$t"
    "$Q" "$RA_HOME/core/scripts/resolve.q" -out "$r/resolved" -components "$comps" -hostMode "$hm" \
        ${scale:+-scale "$scale"} ${extra:+-extra "$extra"} < /dev/null > "$r/log" 2>&1 &&
      "$Q" "$RA_HOME/core/scripts/render.q" -in "$r/resolved" -target "$t" -project "$project" -out "$r/rendered" < /dev/null >> "$r/log" 2>&1 &&
      [ -f "$r/rendered/units.json" ] || { echo "viz.sh: could not render the stack for $t:" >&2; cat "$r/log" >&2; exit 1; }
    cp "$r/resolved/stack.json" "$r/rendered/units.json" "$out/stacks/local/deploy/$t/"
    printf '["%s"]\n' "$t" > "$out/stacks/local/deploy/index.json"
  fi
  token=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
  [ ${#token} = 32 ] || { echo "viz.sh: could not make a token" >&2; exit 1; }
  export VIZ_LIVE_PORT="$lport" VIZ_LIVE_TOKEN="$token" VIZ_LIVE_RUNNER="$runner" VIZ_LIVE_PROJECT="$project" VIZ_LIVE_HOST="$lhost" \
         VIZ_LIVE_NAMESPACE="$ns" VIZ_LIVE_PROMETHEUS="$prom" VIZ_ENVFILE="$envfile" VIZ_PORT="$port" VIZ_PID=$$ VIZ_OUT="$out"
  # the bridge watches this pid (the server's, after the exec below) and exits when it has gone
  "$Q" "$VIZ/scripts/bridge.q" -p "127.0.0.1:$lport" < /dev/null >> "$out/live/bridge.log" 2>&1 &
  echo "viz: live bridge on ws://127.0.0.1:$lport ($runner runner; log $out/live/bridge.log)" >&2
fi
export VIZ_OUT="$out" VIZ_EXTRA="$extra" VIZ_SCALE="$scale" VIZ_SH="$VIZ/viz.sh" VIZ_COMPONENTS="$comps" VIZ_AVAILABLE="$avail" VIZ_EXTRA_NAMES="$xnames" VIZ_DIST="$VIZ/dist" Q
echo "viz: http://localhost:$port/" >&2
exec "$Q" "$VIZ/scripts/serve.q" -p "127.0.0.1:$port" < /dev/null
