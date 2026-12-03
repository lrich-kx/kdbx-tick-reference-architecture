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
set -u
RA_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; export RA_HOME
VIZ="$RA_HOME/viz"
Q="${Q:-$HOME/.kx-modules/bin/q}"; [ -x "$Q" ] || Q=$(command -v q) || { echo "viz.sh: no q found (set Q=)" >&2; exit 1; }

abs() { case $1 in /*) printf '%s' "$1" ;; *) printf '%s/%s' "$PWD" "$1" ;; esac; }
comps=""; extra=""; scale=""; port=5180; envfile=""; out=""; mode=serve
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
    --resolve) mode=resolve; comps=${2-}; shift 2 ;;   # internal: serve.q's re-resolve
    -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Usage: viz.sh -c <components> [-x <dirs>] [-scale N] [-port P] [-e envfile] [-o outdir]" >&2; exit 1 ;;
  esac
done
case $port in ''|*[!0-9]*) echo "viz.sh: bad -port: $port" >&2; exit 1 ;; esac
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
export VIZ_OUT="$out" VIZ_EXTRA="$extra" VIZ_SCALE="$scale" VIZ_SH="$VIZ/viz.sh" VIZ_COMPONENTS="$comps" VIZ_AVAILABLE="$avail" VIZ_EXTRA_NAMES="$xnames" VIZ_DIST="$VIZ/dist" Q
echo "viz: http://localhost:$port/" >&2
exec "$Q" "$VIZ/scripts/serve.q" -p "127.0.0.1:$port" < /dev/null
