#!/bin/bash
# viz/viz.sh [-c <components>] [-x <dir>[,<dir>...]] [-m N] [-e envfile] [-f stackfile] [-r [name=]<dir>]... [-port P] [-o outdir]
#
# The Stack Visualizer on your own machine. With no -c, -x, -m or -f it serves the start page at
# http://localhost:<port>/ (default 5180): the root stacks, this repository's components and the add-ons of every
# registered add-on repository, from which you compose a stack and open it at its own URL.
#
#   -c, -x, -m, -e  the flags stack.sh takes (-scale is -m): the stack they name is resolved (core/scripts/resolve.q)
#                   and opens at /?stack=local, add-ons included; -c '' is core alone. -e's settings apply to every
#                   stack this server resolves.
#   -f <file>       a stack file (core/scripts/stackfile.sh): its components, add-on directories, scale and settings;
#                   -c, -x and -m beside it each replace its line and -e is sourced after it, as with stack.sh -f
#   -r [name=]<dir> register a local directory as an add-on repository (repeatable): every component.q below it is
#                   listed on the start page. It is remembered in the per-user config directory
#                   ($KDBX_STACKS_CONFIG, else ${XDG_CONFIG_HOME:-~/.config}/kdbx-stacks: viz.json, and the stack
#                   files Save writes). Listing reads names and README lines and loads no component.q; opening a
#                   composition with an add-on runs it in the resolver, as `stack.sh -x` does. Nothing is cloned.
#
# Read-only toward the repo and any running stack: it writes under OUT (default a fresh directory under
# ${TMPDIR:-/tmp}; -o <dir> to choose) and, when you register a repository or save a stack file, the config
# directory; it starts no stack process and connects to no instance. Ctrl-C stops it.
#
# viz/viz.sh --live [-runner bash|compose|systemd|supervisord|kubernetes] [-c ...] [-f stackfile] [-e envfile] [-live-port P]
#                   [-project NAME] [-host H] [-namespace NS] [-prometheus URL|svc:<ns>/<service>:<port>]
#
# The live layer, beside a stack that is already running: also starts the bridge (viz/scripts/bridge.q) on
# 127.0.0.1:<live-port> (default port+1), which GETs each instance's /health, /ready and /metrics, asks the runner
# for its own report (stack.sh summary, systemctl show, supervisorctl status, docker compose ps, kubectl get) and
# pushes both to the page over a websocket. It starts, stops and writes nothing in the stack. Give the -f, -c, -e, -x
# and -m the stack was started with; on the bash runner the installed stack ($PROCESS_LOG_DIR/.stack) is drawn.
# The stack needs METRICS_ENABLED=1. The bridge stops when the server does. See viz/README.md, Live.
set -u
RA_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; export RA_HOME
VIZ="$RA_HOME/viz"
Q="${Q:-$HOME/.kx-modules/bin/q}"; [ -x "$Q" ] || Q=$(command -v q) || { echo "viz.sh: no q found (set Q=)" >&2; exit 1; }

abs() { case $1 in /*) printf '%s' "$1" ;; *) printf '%s/%s' "$PWD" "$1" ;; esac; }
sq() { case $1 in ''|*[!A-Za-z0-9_./,:=@%+-]*) printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")" ;; *) printf '%s' "$1" ;; esac; }   # a word, quoted for a shell when it must be
join() { local a=$1 b=$2 o="" i; for i in ${a//,/ } ${b//,/ }; do case ",$o," in *",$i,"*) ;; *) o="$o${o:+,}$i" ;; esac; done; printf '%s' "$o"; }   # two comma lists, each item once

# after_open DST TOKEN COMPONENTS EXTRA SCALE — what the stack view does not need, in the background after an open:
# sources.json (each instance's files and their parsed qdoc, for the code panel; parsing them is most of an open's
# time), then each target's deployment view, resolved for its host mode and rendered into DST/deploy/<target>/
# (stack.json, units.json) and DST/deploy/index.json. sources-pending and deploy-pending hold TOKEN until each is
# there; nothing is written if the stack was opened again meanwhile (a pending file holds another token).
after_open() {
  local dst=$1 token=$2 comps=$3 extra=$4 scale=$5 w="$1/.deploy-work" targets="" tm t r
  "$Q" "$VIZ/scripts/sources.q" -in "$dst" -out "$dst/.sources.json" < /dev/null > /dev/null 2>&1
  if [ "$(cat "$dst/sources-pending" 2>/dev/null)" = "$token" ]; then
    [ -f "$dst/.sources.json" ] && mv "$dst/.sources.json" "$dst/sources.json"; rm -f "$dst/sources-pending"
  else rm -f "$dst/.sources.json"; return 0; fi
  rm -rf "$w"; mkdir -p "$w" || return 1
  for tm in compose:service helm:service systemd:local supervisord:local; do
    t=${tm%%:*}; r="$w/.render-$t"; mkdir -p "$r/resolved" "$r/rendered"
    if "$Q" "$RA_HOME/core/scripts/resolve.q" -out "$r/resolved" -components "$comps" -hostMode "${tm##*:}" \
         ${scale:+-scale "$scale"} ${extra:+-extra "$extra"} < /dev/null > /dev/null 2>&1 &&
       "$Q" "$RA_HOME/core/scripts/render.q" -in "$r/resolved" -target "$t" -out "$r/rendered" < /dev/null > /dev/null 2>&1 &&
       [ -f "$r/rendered/units.json" ]; then
      mkdir -p "$w/$t"; cp "$r/resolved/stack.json" "$r/rendered/units.json" "$w/$t/"
      targets="$targets${targets:+,}\"$t\""
    fi
    rm -rf "$r"
  done
  printf '[%s]\n' "$targets" > "$w/index.json"
  [ "$(cat "$dst/deploy-pending" 2>/dev/null)" = "$token" ] || { rm -rf "$w"; return 0; }
  rm -rf "$dst/deploy"; mv "$w" "$dst/deploy" && rm -f "$dst/deploy-pending"
}

# resolve_into ID COMPONENTS EXTRA SCALE FILE HOW KNOBS — resolve one stack into OUT/stacks/ID/, replaced whole: stack.json
# with sources.json and schemas.json, or refused.txt (and refusal.json when the resolver wrote one). FILE is a stack
# file, whose settings are sourced; with HOW=add its components, add-on directories and scale stand and COMPONENTS and
# EXTRA add to them, with HOW=replace the three given are final. KNOBS are a root stack's scale settings (K=n ...).
# What it resolved, and the commands that run and draw it, go to OUT/meta/ID (read by the server, not served).
# Runs in a subshell, so the settings it sources stay there. Returns 0 when the stack resolved.
resolve_into() (
  id=$1; comps=$2; extra=$3; scale=$4; file=$5; how=$6; knobs=$7
  work="$out/stacks/.work-$id"; dst="$out/stacks/$id"; msg=""; rc=0
  rm -rf "$work"; mkdir -p "$work" "$out/meta" || exit 1
  if [ -n "$file" ]; then
    # shellcheck disable=SC1091
    . "$RA_HOME/core/scripts/stackfile.sh"
    if msg=$(stackfile_load "$file" 2>&1 >/dev/null); then
      stackfile_load "$file" 2>/dev/null
      if [ "$how" = add ]; then comps=$(join "$SF_COMPONENTS" "$comps"); extra=$(join "$SF_ADDONS" "$extra"); [ -n "$scale" ] || scale=$SF_SCALE; fi
      if [ -n "${VIZ_ENVFILE-}" ]; then set -a; . "$VIZ_ENVFILE"; set +a; fi   # -e beside a stack file overrides its settings
    else rc=2; fi
  fi
  for k in $knobs; do case $k in [A-Z_]*=[0-9]*) export "${k?}" ;; esac; done
  if [ $rc = 0 ]; then
    msg=$("$Q" "$RA_HOME/core/scripts/resolve.q" -out "$work" -components "$comps" -hostMode local \
          ${scale:+-scale "$scale"} ${extra:+-extra "$extra"} < /dev/null 2>&1) || rc=1
    [ -f "$work/stack.json" ] || rc=1
  fi
  if [ $rc = 0 ]; then
    if [ "$id" = local ] && [ -n "${live-}" ]; then mkdir -p "$out/live" && cp "$work/stack.env" "$out/live/stack.env"; fi   # the bridge reads the TLS settings here; not served
    rm -f "$work/stack.tsv" "$work/stack.env" "$work/stack.modules" "$work/refusal.json"
    if [ "$id" = local ] && [ -n "${live-}" ]; then   # elsewhere the background job below writes it
      "$Q" "$VIZ/scripts/sources.q" -in "$work" -out "$work/sources.json" < /dev/null > /dev/null 2>&1 || rm -f "$work/sources.json"
    fi
    "$Q" "$VIZ/scripts/schemas.q" -in "$work" -out "$work/schemas.json" < /dev/null > /dev/null 2>&1 || rm -f "$work/schemas.json"
  else
    rm -f "$work/stack.json" "$work/stack.tsv" "$work/stack.env" "$work/stack.modules"
    printf '%s\n' "$msg" > "$work/refused.txt"
  fi
  rm -rf "$dst"; mv "$work" "$dst"
  # the sources and the deployment views in the background (after_open): the stack view is drawn first, and the page
  # shows the code panel and the tabs as coming while they are pending (live mode does both itself)
  if [ $rc = 0 ] && ! { [ "$id" = local ] && [ -n "${live-}" ]; }; then
    token="$$-$RANDOM"; printf '%s\n' "$token" > "$dst/sources-pending"; printf '%s\n' "$token" > "$dst/deploy-pending"
    ( after_open "$dst" "$token" "$comps" "$extra" "$scale" ) < /dev/null > /dev/null 2>&1 &
  fi
  # the commands: the stack file alone when nothing was put beside it, else every flag (each replaces the file's line)
  args=""
  [ -n "$file" ] && args=" -f $(sq "$file")"
  if [ -z "$file" ] || [ "$how" = replace ] || [ -n "$2$3$4" ]; then
    sargs="$args"; [ -n "$comps" ] || [ -n "$file" ] && sargs="$sargs -c $(sq "$comps")"
    args="$args -c $(sq "$comps")"
    [ -n "$extra" ] && { args="$args -x $(sq "$extra")"; sargs="$sargs -x $(sq "$extra")"; }
    [ -z "$extra" ] && [ -n "$file" ] && { args="$args -x ''"; sargs="$sargs -x ''"; }
    [ -n "$scale" ] && { args="$args -m $scale"; sargs="$sargs -m $scale"; }
  else sargs="$args"; fi
  e=""; [ -n "${VIZ_ENVFILE-}" ] && e=" -e $(sq "$VIZ_ENVFILE")"
  { printf 'components=%s\naddons=%s\nscale=%s\nfile=%s\nenvfile=%s\nknobs=%s\n' "$comps" "$extra" "$scale" "$file" "${VIZ_ENVFILE-}" "$knobs"
    printf 'stackCommand=%score/scripts/stack.sh up%s%s\n' "${knobs:+$knobs }" "$sargs" "$e"
    printf 'vizCommand=%sviz/viz.sh%s%s\n' "${knobs:+$knobs }" "$args" "$e"; } > "$out/meta/$id"
  exit $rc
)

# internal: the server's re-resolve (serve.q sets the composition in the environment)
if [ "${1-}" = --resolve ]; then
  out=${VIZ_OUT:?}; live=""; unset VIZ_LIVE_TOKEN   # the resolver loads add-ons' component.q: the bridge's token is not theirs to see
  case ${VIZ_R_ID-} in ''|local|*[!A-Za-z0-9-]*) echo "viz.sh: bad id" >&2; exit 2 ;; esac
  resolve_into "$VIZ_R_ID" "${VIZ_R_COMPONENTS-}" "${VIZ_R_EXTRA-}" "${VIZ_R_SCALE-}" "${VIZ_R_FILE-}" "${VIZ_R_HOW:-add}" "${VIZ_R_KNOBS-}"
  exit $?
fi

comps=""; extra=""; scale=""; port=5180; envfile=""; out=""; stackfile=""; repos=""
c_given=""; x_given=""; m_given=""
live=""; runner=bash; lport=""; project=kdbx-tick; lhost=127.0.0.1; ns=default; prom=""
NL='
'
while [ $# -gt 0 ]; do
  case $1 in
    -c) comps=${2-}; c_given=1; shift 2 ;;
    -x) IFS=, read -ra xs <<< "${2-}"; x_given=1
        for x in "${xs[@]+"${xs[@]}"}"; do [ -n "$x" ] || continue; [ -f "$(abs "$x")/component.q" ] || { echo "viz.sh: no component.q in $x" >&2; exit 1; }
          extra="$extra${extra:+,}$(cd "$x" && pwd)"; done; shift 2 ;;
    -scale|-m) scale=${2-}; m_given=1; shift 2 ;;
    -port) port=${2-}; shift 2 ;;
    -e) [ -f "${2-}" ] || { echo "viz.sh: config file not found: ${2-}" >&2; exit 1; }; envfile=$(abs "$2"); shift 2 ;;
    -f) [ -f "${2-}" ] || { echo "viz.sh: stack file not found: ${2-}" >&2; exit 1; }; stackfile=$(cd "$(dirname "$2")" && pwd)/$(basename "$2"); shift 2 ;;
    -r) [ -n "${2-}" ] || { echo "viz.sh: -r takes a directory, or name=directory" >&2; exit 1; }
        case $2 in *"$NL"*) echo "viz.sh: -r: a path with a newline is not usable" >&2; exit 1 ;; esac
        case $2 in /*|./*|../*) rn=""; rd=$2 ;; *=*) rn=${2%%=*}; rd=${2#*=} ;; *) rn=""; rd=$2 ;; esac
        [ -d "$rd" ] || { echo "viz.sh: -r: not a directory: $rd" >&2; exit 1; }
        repos="$repos$rn=$(cd "$rd" && pwd)$NL"; shift 2 ;;
    -o) out=$(abs "${2-}"); shift 2 ;;
    --live) live=1; shift ;;
    -runner) runner=${2-}; shift 2 ;;
    -live-port) lport=${2-}; shift 2 ;;
    -project) project=${2-}; shift 2 ;;
    -host) lhost=${2-}; shift 2 ;;
    -namespace) ns=${2-}; shift 2 ;;
    -prometheus) prom=${2-}; shift 2 ;;
    -h|--help) sed -n '2,31p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Usage: viz.sh [-c <components>] [-x <dirs>] [-m N] [-e envfile] [-f stackfile] [-r [name=]<dir>]... [-port P] [-o outdir] [--live [-runner R] [-live-port P] [-project N] [-host H] [-namespace NS] [-prometheus U]]" >&2; exit 1 ;;
  esac
done
case $port in ''|*[!0-9]*) echo "viz.sh: bad -port: $port" >&2; exit 1 ;; esac
case $scale in ''|[1-9]|[1-9][0-9]|[1-9][0-9][0-9]) ;; *) echo "viz.sh: -m takes a positive whole number of instances (got '$scale')" >&2; exit 1 ;; esac
if [ -n "$live" ]; then
  case $runner in bash|compose|systemd|supervisord|kubernetes) ;; *) echo "viz.sh: -runner is bash, compose, systemd, supervisord or kubernetes (got '$runner')" >&2; exit 1 ;; esac
  [ -n "$lport" ] || lport=$((port+1))
  case $lport in ''|*[!0-9]*) echo "viz.sh: bad -live-port: $lport" >&2; exit 1 ;; esac
  for v in "$project" "$lhost" "$ns"; do case $v in ''|*[!A-Za-z0-9._-]*) echo "viz.sh: not a usable name: '$v'" >&2; exit 1 ;; esac; done
  case $prom in ''|http://*|https://*|svc:*/*:*) ;; *) echo "viz.sh: -prometheus is an http(s) URL or svc:<namespace>/<service>:<port>" >&2; exit 1 ;; esac
  case $prom in *[!A-Za-z0-9._:/=-]*) echo "viz.sh: -prometheus holds a character that is not allowed" >&2; exit 1 ;; esac
  command -v curl > /dev/null || { echo "viz.sh: --live needs curl on PATH" >&2; exit 1; }
fi
# -f: the stack file's composition stands wherever no flag gave one (stack.sh -f's rule); a file it refuses stops here
if [ -n "$stackfile" ]; then
  sf=$("$RA_HOME/core/scripts/stackfile.sh" "$stackfile") || exit 1
  [ -n "$c_given" ] || comps=$(printf '%s\n' "$sf" | sed -n 's/^components=//p')
  [ -n "$x_given" ] || extra=$(printf '%s\n' "$sf" | sed -n 's/^addons=//p')
  [ -n "$m_given" ] || scale=$(printf '%s\n' "$sf" | sed -n 's/^scale=//p')
fi
if [ -z "$out" ]; then out=$(mktemp -d "${TMPDIR:-/tmp}/viz.XXXXXX") || exit 1; fi
mkdir -p "$out/stacks" "$out/meta" "$out/private" || exit 1
printf '[]\n' > "$out/stacks/index.json"

# the caller's settings file, sourced so it overrides every component's defaults (as stack.sh -e does)
if [ -n "$envfile" ]; then set -a; . "$envfile"; set +a; fi
export VIZ_ENVFILE="$envfile"

# the app
# built when missing, or rebuilt when a source is newer than the build and npm is here (an old build lacks the X-Viz header)
stale=$([ -f "$VIZ/dist/index.html" ] && find "$VIZ/src" "$VIZ/index.html" -newer "$VIZ/dist/index.html" -print -quit 2>/dev/null)
if [ -n "$stale" ] && ! command -v npm > /dev/null; then echo "viz.sh: viz/dist is older than viz/src and npm is not on PATH; serving the old build" >&2; stale=""; fi
if [ ! -f "$VIZ/dist/index.html" ] || [ -n "$stale" ]; then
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
  # .comp.name read as text, as start.q reads it: `name or `$"name"; else the directory's name
  n=$(sed -n -e 's/^[^/]*\.comp\.name: *`\$"\([A-Za-z0-9_-]*\)".*/\1/p' -e 's/^[^/]*\.comp\.name: *`\([A-Za-z0-9_]*\).*/\1/p' "$x/component.q" | head -1); [ -n "$n" ] || n=$(basename "$x")
  xnames="$xnames${xnames:+,}$n"
done

# the root stacks, as tests/resolver/stacks.sh has them: name, components, scale knobs (the start page's list)
(
  # shellcheck disable=SC1091
  . "$RA_HOME/tests/resolver/stacks.sh"
  for s in $STACKS; do
    k=$(stack_env "$s" service; for v in RA_SCALE VECTOR_HDB_COUNT CUVS_HDB_COUNT; do [ -n "${!v:-}" ] && printf '%s=%s ' "$v" "${!v}"; done)
    printf '%s\t%s\t%s\n' "$s" "$(stack_components "$s")" "${k% }"
  done
) > "$out/private/roots.tsv"

# the stack the command line names, as `local`
haslocal=""
if [ -n "$c_given$x_given$m_given$stackfile$live" ]; then
  haslocal=1
  if [ -n "$stackfile" ] && [ -z "$c_given$x_given$m_given" ]; then resolve_into local "" "" "" "$stackfile" add ""   # the file alone
  else resolve_into local "$comps" "$extra" "$scale" "$stackfile" replace ""; fi
  echo "viz: $([ -f "$out/stacks/local/stack.json" ] && echo resolved || echo "refused (see the page)")  [$out]" >&2
  printf '["local"]\n' > "$out/stacks/index.json"
fi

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
    # Resolved with the settings `local` was: the stack file's, then -e's over them (resolve_into's order), in a
    # subshell so they stay there. The composition is already in $comps, $extra and $scale.
    r="$out/live/render"; rm -rf "$r"; mkdir -p "$r/resolved" "$r/rendered" "$out/stacks/local/deploy/$t"
    (
      if [ -n "$stackfile" ]; then
        # shellcheck disable=SC1091
        . "$RA_HOME/core/scripts/stackfile.sh"
        stackfile_load "$stackfile" || exit 1
        if [ -n "$envfile" ]; then set -a; . "$envfile"; set +a; fi
      fi
      "$Q" "$RA_HOME/core/scripts/resolve.q" -out "$r/resolved" -components "$comps" -hostMode "$hm" \
          ${scale:+-scale "$scale"} ${extra:+-extra "$extra"} < /dev/null &&
        "$Q" "$RA_HOME/core/scripts/render.q" -in "$r/resolved" -target "$t" -project "$project" -out "$r/rendered" < /dev/null
    ) > "$r/log" 2>&1 &&
      [ -f "$r/rendered/units.json" ] || { echo "viz.sh: could not render the stack for $t:" >&2; cat "$r/log" >&2; exit 1; }
    cp "$r/resolved/stack.json" "$r/rendered/units.json" "$out/stacks/local/deploy/$t/"
    printf '["%s"]\n' "$t" > "$out/stacks/local/deploy/index.json"
  fi
  token=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
  [ ${#token} = 32 ] || { echo "viz.sh: could not make a token" >&2; exit 1; }
  export VIZ_LIVE_PORT="$lport" VIZ_LIVE_TOKEN="$token" VIZ_LIVE_RUNNER="$runner" VIZ_LIVE_PROJECT="$project" VIZ_LIVE_HOST="$lhost" \
         VIZ_LIVE_NAMESPACE="$ns" VIZ_LIVE_PROMETHEUS="$prom" VIZ_PORT="$port" VIZ_PID=$$ VIZ_OUT="$out"
  # the bridge watches this pid (the server's, after the exec below) and exits when it has gone
  "$Q" "$VIZ/scripts/bridge.q" -p "127.0.0.1:$lport" < /dev/null >> "$out/live/bridge.log" 2>&1 &
  echo "viz: live bridge on ws://127.0.0.1:$lport ($runner runner; log $out/live/bridge.log)" >&2
fi
cfg="${KDBX_STACKS_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/kdbx-stacks}"
export VIZ_OUT="$out" VIZ_SH="$VIZ/viz.sh" VIZ_AVAILABLE="$avail" VIZ_EXTRA_NAMES="$xnames" VIZ_DIST="$VIZ/dist" Q \
       VIZ_LOCAL="$haslocal" VIZ_CONFIG_DIR="$cfg" VIZ_REGISTER="$repos" VIZ_START_Q="$VIZ/scripts/start.q" VIZ_SNAPSHOTS="$RA_HOME/stacks"
echo "viz: http://localhost:$port/$([ -n "$haslocal" ] && echo '?stack=local')" >&2
exec "$Q" "$VIZ/scripts/serve.q" -p "127.0.0.1:$port" < /dev/null
