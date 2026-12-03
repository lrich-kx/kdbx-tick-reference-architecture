#!/bin/bash
# core/scripts/stack.sh — run a resolved stack on this host: the bash runner of stack.tsv (ADDONS.md, Reference).
#
#   stack.sh up|down|status|summary|print|env [-f stackfile] [-c components] [-m scale] [-e envfile]
#                                             [-x extra-component-dirs] [--force]
#   stack.sh restart <NAME> [-f stackfile] [-e envfile] [--force]
#   stack.sh scale <SETTING>=<n> [--dry-run] [--force] [-f stackfile] [-e envfile]
#
#   up       resolve, install the stack in $PROCESS_LOG_DIR/.stack, start every instance not already running
#            (after the ports it waits for), then wait until every instance passes its ready check (or listens, when
#            it has none), up to RA_READY_TIMEOUT seconds (120), and report [OK], [NOT READY] or [DEAD] for each
#   down     stop the installed stack's instances, last first, and leave the watchdog pause flag (monitor.sh). An instance
#            gets SIGTERM, then SIGKILL if it is still running after RA_STOP_TIMEOUT seconds (10); --force (here, and on
#            restart and scale, which also stop instances) sends SIGKILL at once. Each is reported Stopped or Killed
#   status   [OK]/[DEAD] per installed instance (alive or not, as monitor.sh restarts it); exits with the number dead
#   summary  one table of the installed stack: each instance's port, pid, up or DEAD, how long it has run, and what it
#            starts after, then the count up and dead; exits with the number dead, as status does
#   restart  stop and start one installed instance
#   scale    re-resolve the installed stack with SETTING=n (RA_SCALE, REST_GW_COUNT, ...), then stop the instances it
#            no longer has, restart those whose row changed, and start the new ones; --dry-run prints that and stops.
#            Running processes learn of new peers by registration (an HDB with the TP, a QP with the QR)
#   print    what these options resolve to: NAME PORT AFTER, then env and cmd
#   env      `export K=V` lines for the installed stack's settings (or, with -c/-m/-x or none installed, for
#            what these options resolve to), for the scripts that run beside a stack: eval "$(stack.sh env)"
#
# The q resolver (core/scripts/resolve.q) composes the settings and computes every command line; this script
# only checks the host has the declared modules, then starts, waits for, stops and lists the rows. -e is a
# file of `export X=value` lines, sourced first so it overrides every component's defaults. -f is a stack file
# (core/scripts/stackfile.sh): a settings file that also names the stack's components (STACK_COMPONENTS), add-on
# directories (STACK_ADDONS, relative to the file) and scale (STACK_SCALE), so one file is the whole stack. What
# is given beside it wins: -c, -x and -m each replace the file's value, and -e is sourced after the file, so its
# settings override the file's. The TSV is never eval'ed: columns split on TAB, lists on \x1f. Bash 3.2 compatible.

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_CORE="${RA_CORE:-$(dirname "$SELF_DIR")}"
export RA_HOME="${RA_HOME:-$(dirname "$RA_CORE")}"
US=$'\x1f'; TAB=$'\t'
action=${1:-}; [ $# -gt 0 ] && shift
target=""; case $action in restart|scale) target=${1:-}; [ $# -gt 0 ] && shift ;; esac
comps=""; extra=""; envfile=""; scale=""; fresh=""; dry=""; force=""
stackfile=""; c_given=""; x_given=""; m_given=""
ORIG_ENV=$(export -p)   # the caller's environment, before any settings file: scale re-resolves from it
abs() { (cd "$(dirname "$1")" && echo "$(pwd)/$(basename "$1")"); }
while [ $# -gt 0 ]; do
  case $1 in
    -c) comps=$2; c_given=1; fresh=1; shift 2 ;;
    -m) case ${2:-} in ''|0*|*[!0-9]*) echo "-m takes a positive whole number of instances (got '${2:-}')" >&2; exit 2 ;; esac
        scale=$2; m_given=1; fresh=1; shift 2 ;;
    -f) [ -f "${2:-}" ] || { echo "Stack file not found: ${2:-}" >&2; exit 1; }; stackfile=$(abs "$2"); fresh=1; shift 2 ;;
    -e) [ -f "$2" ] || { echo "Config file not found: $2" >&2; exit 1; }; envfile=$(abs "$2"); shift 2 ;;
    -x) for d in ${2//,/ }; do d=$(cd "$d" && pwd) || exit 1; extra="${extra:+$extra,}$d"; done; x_given=1; fresh=1; shift 2 ;;
    --dry-run) dry=1; shift ;;
    --force) force=1; shift ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done
usage="Usage: stack.sh up|down|status|summary|print|env [-f stackfile] [-c comps] [-m scale] [-e envfile] [-x dirs] [--force] | stack.sh restart NAME [-f stackfile] [-e envfile] [--force] | stack.sh scale SETTING=n [--dry-run] [--force] [-f stackfile] [-e envfile]"
case $action in
  up|down|status|summary|print|env) ;;
  restart) [ -n "$target" ] || { echo "$usage" >&2; exit 2; } ;;
  scale) case $target in [A-Za-z_]*=*) v=${target#*=}; case $v in ''|*[!0-9]*) echo "$usage" >&2; exit 2 ;; esac ;;
           *) echo "$usage" >&2; exit 2 ;; esac ;;
  *) echo "$usage" >&2; exit 2 ;;
esac

cd "$RA_HOME" || { echo "Cannot cd to RA_HOME=$RA_HOME" >&2; exit 1; }
expand_home() { printf '%s' "${1//\$\{RA_HOME\}/$RA_HOME}" | sed "s|\\\$RA_HOME|$RA_HOME|g"; }
# Row fields -> F_* globals (TAB split without read, which would collapse empty columns).
read_row() {
  local rest=$1 n
  for n in NAME PORT AFTER ENV CMD READY; do
    printf -v "F_$n" %s "${rest%%"$TAB"*}"
    case $rest in *"$TAB"*) rest=${rest#*"$TAB"} ;; *) rest="" ;; esac
  done
}
split_list() { local IFS=$US; read -r -a LIST <<< "$1"; [ -n "$1" ] || LIST=(); }
port_digits() { local p=${1##*,}; case $p in ''|*[!0-9]*) return 1 ;; *) echo "$p" ;; esac; }

# A process is this stack's NAME when it is q, run by this user from this checkout, with -procName NAME and
# -p PORT: another stack of the same checkout on other ports, or a stray q named TP, is never touched.
pids_of() {   # NAME PORT
  local pid cmd comm
  for pid in $(pgrep -u "$(id -un)" -f -- "-procName $1" 2>/dev/null); do
    comm=$(ps -o comm= -p "$pid" 2>/dev/null) || continue
    [ "$(basename "$comm")" = q ] || continue
    cmd=$(ps -o args= -p "$pid" 2>/dev/null) || continue
    case " $cmd " in *" -procName $1 "*) ;; *) continue ;; esac
    case " $cmd " in *" $RA_HOME/"*) ;; *) continue ;; esac
    if [ -n "$2" ]; then case " $cmd " in *" -p $2 "*|*" -p rp,$2 "*) ;; *) continue ;; esac; fi
    echo "$pid"
  done
}
# FILE -> the NAME of every row of it with a live instance, one per line
live_rows() {
  local line p
  while IFS= read -r line || [ -n "$line" ]; do
    case $line in ''|NAME"$TAB"*|'#'*) continue ;; esac
    read_row "$line"; p=$(port_digits "$F_PORT") || p=""
    [ -n "$(pids_of "$F_NAME" "$p")" ] && echo "$F_NAME"
  done < "$1"
}
# FILE -> "NAME:PORT" for every row whose port something else listens on (not this stack's instance of that row)
busy_rows() {
  local line p
  while IFS= read -r line || [ -n "$line" ]; do
    case $line in ''|NAME"$TAB"*|'#'*) continue ;; esac
    read_row "$line"; p=$(port_digits "$F_PORT") || continue
    (exec 3<>"/dev/tcp/127.0.0.1/$p") 2>/dev/null || continue
    [ -n "$(pids_of "$F_NAME" "$p")" ] || echo "$F_NAME:$p"
  done < "$1"
}

# -f: the stack file, whose settings are sourced and whose composition stands wherever no flag gave one
if [ -n "$stackfile" ]; then
  # shellcheck disable=SC1091
  . "$SELF_DIR/stackfile.sh"
  stackfile_load "$stackfile" || exit 1
  [ -n "$c_given" ] || comps=$SF_COMPONENTS
  [ -n "$x_given" ] || extra=$SF_ADDONS
  [ -n "$m_given" ] || scale=$SF_SCALE
fi
# -e: the user's settings, sourced so they override every component's defaults (and the stack file's settings)
if [ -n "$envfile" ]; then set -a; . "$envfile"; set +a; fi
# Resolve (pure, cheap) every time: its stack.env says where this stack keeps its state.
NEW="$(mktemp -d)"; trap 'rm -rf "$NEW"' EXIT
q "$RA_CORE/scripts/resolve.q" -out "$NEW" -components "$comps" -hostMode local \
  ${scale:+-scale "$scale"} ${extra:+-extra "$extra"} < /dev/null || { echo "resolve failed" >&2; exit 1; }
load_env() {
  local line
  while IFS= read -r line; do
    case $line in *=*) export "${line%%=*}=$(expand_home "${line#*=}")" ;; esac
  done < "$1"
}
load_env "$NEW/stack.env"
STACK_DIR="$PROCESS_LOG_DIR/.stack"
PID_DIR="$PROCESS_LOG_DIR/.pids"
PAUSE="${MONITOR_PAUSE_FILE:-${MONITOR_STATE_DIR:-$PROCESS_LOG_DIR}/.monitor-paused}"
# Nothing is installed: the actions that act on an installed stack say so and create nothing
if [ ! -f "$STACK_DIR/stack.tsv" ]; then
  case $action in
    down) echo "No stack installed under $PROCESS_LOG_DIR: nothing to stop."; exit 0 ;;
    status|summary|restart|scale) echo "No stack installed under $PROCESS_LOG_DIR: start it with stack.sh up first." >&2; exit 1 ;;
  esac
fi
# up refuses, before it installs or starts anything, when the installed stack is running and these options resolve
# to a different one (its record would no longer match the running processes: stop it, or use scale), and when
# another process listens on a port of the new stack
if [ "$action" = up ]; then
  if [ -f "$STACK_DIR/stack.tsv" ] && ! cmp -s "$NEW/stack.tsv" "$STACK_DIR/stack.tsv"; then
    live=$(live_rows "$STACK_DIR/stack.tsv")
    if [ -n "$live" ]; then
      for n in $live; do printf '  [UP]   %s\n' "$n"; done
      echo "The stack installed under $PROCESS_LOG_DIR is running, and these options resolve to a different stack. Stop it first (stack.sh down), or change its scale with stack.sh scale; nothing was started." >&2
      exit 1
    fi
  fi
  busy=$(busy_rows "$NEW/stack.tsv")
  if [ -n "$busy" ]; then
    for b in $busy; do printf '  [BUSY] %s (port %s is held by another process)\n' "${b%%:*}" "${b##*:}"; done
    echo "Ports of this stack are held by processes that are not its instances; free them or choose other ports. Nothing was started." >&2
    exit 1
  fi
fi
# up installs the new stack; down/status/restart act on the installed one; print shows what these options resolve to
if [ "$action" = up ] || { [ "$action" != print ] && [ ! -f "$STACK_DIR/stack.tsv" ]; }; then
  [ "$action" = env ] || {   # env only reads
    # the runner's own state; every process creates the directories it uses itself
    mkdir -p "$PROCESS_LOG_DIR" "$PID_DIR" || exit 1
    rm -rf "$STACK_DIR"; mkdir -p "$STACK_DIR"; cp "$NEW"/stack.* "$STACK_DIR/"
  }
fi
{ [ "$action" = print ] || { [ "$action" = env ] && { [ -n "$fresh" ] || [ ! -f "$STACK_DIR/stack.tsv" ]; }; }; } && STACK_DIR="$NEW"
# the stack acted on supplies the settings its processes start with
[ -f "$STACK_DIR/stack.env" ] && load_env "$STACK_DIR/stack.env"
# up records what it was given, so scale re-resolves the same stack: comps=, extra=, scale= (after the stack file
# and the flags), stackfile=, envfile=, set=K=V
if [ "$action" = up ]; then
  printf 'comps=%s\nextra=%s\nscale=%s\nstackfile=%s\nenvfile=%s\n' "$comps" "$extra" "$scale" "$stackfile" "$envfile" > "$STACK_DIR/stack.args"
fi

# Rows to run, in file order (header line, if any, starts with NAME).
ROWS=()
while IFS= read -r line || [ -n "$line" ]; do
  case $line in ''|NAME"$TAB"*|'#'*) continue ;; esac
  ROWS+=("$line")
done < "$STACK_DIR/stack.tsv"
row_of() { local l; for l in "${ROWS[@]}"; do case $l in "$1$TAB"*) read_row "$l"; return 0 ;; esac; done; return 1; }
read_rows() {   # FILE -> RROWS
  local line; RROWS=()
  while IFS= read -r line || [ -n "$line" ]; do
    case $line in ''|NAME"$TAB"*|'#'*) continue ;; esac
    RROWS+=("$line")
  done < "$1"
}

alive_one() { [ -n "$(pids_of "$1" "$2")" ]; }
# SIGTERM first, so q runs .z.exit and closes its files; whatever is still running after RA_STOP_TIMEOUT seconds (10)
# is killed with SIGKILL, and --force skips the wait
stop_one() {   # NAME PORT
  local pids left i=0 how=Stopped
  pids=$(pids_of "$1" "$2")
  rm -f "$PID_DIR/$1"
  [ -n "$pids" ] || return 1
  left=$pids
  if [ -z "$force" ]; then
    # shellcheck disable=SC2086
    kill -TERM $pids 2>/dev/null
    while left=$(pids_of "$1" "$2"); [ -n "$left" ] && [ "$i" -lt "$((${RA_STOP_TIMEOUT:-10}*5))" ]; do sleep 0.2; i=$((i+1)); done
  fi
  # shellcheck disable=SC2086
  if [ -n "$left" ]; then kill -9 $left 2>/dev/null; how=Killed; fi
  printf '  %s %-12s [%s]\n' "$how" "$1" "$(echo $pids | tr ' ' ',')"
  [ "$how" = Killed ] && sleep 0.3
  return 0
}
wait_port() {   # PORT SECS
  local i=0
  while [ "$i" -lt "$(($2*10))" ]; do
    if (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; then return 0; fi
    sleep 0.1; i=$((i+1))
  done
  return 1
}
start_row() {   # the row in F_*: wait for its AFTER ports, then start it unless it is running
  local a ap e t envs cmd
  split_list "$F_AFTER"
  for a in "${LIST[@]}"; do
    ( row_of "$a" || exit 0; ap=$(port_digits "$F_PORT") || exit 0
      wait_port "$ap" 60 || { echo "ERROR: $a not listening on $ap (needed by its dependants)" >&2; exit 1; } ) || return 1
  done
  split_list "$F_ENV"; envs=()
  for e in "${LIST[@]}"; do envs+=("$(expand_home "$e")"); done
  split_list "$F_CMD"; cmd=()
  for t in "${LIST[@]}"; do cmd+=("$(expand_home "$t")"); done
  [ "${#cmd[@]}" -gt 0 ] || return 0
  if alive_one "$F_NAME" "$(port_digits "$F_PORT")"; then printf '  Already running %s\n' "$F_NAME"; return 0; fi
  env "${envs[@]}" "${cmd[@]}" < /dev/null >> "$PROCESS_LOG_DIR/startup.log" 2>&1 &
  echo $! > "$PID_DIR/$F_NAME"
  printf '  Started %-12s [%s]\n' "$F_NAME" "$F_PORT"
}
# The row in F_*: does it pass its ready check? (`q expr` asks the instance, `cmd line` runs with its environment,
# `http path` GETs its port; with no check, it is ready once it listens.)
ready_one() {
  local p e envs kind val
  p=$(port_digits "$F_PORT") || p=""
  split_list "$F_READY"; kind=${LIST[0]:-}; val=$(expand_home "${LIST[1]:-}")
  case $kind in
    q)    [ -n "$p" ] && q "$RA_CORE/scripts/ready.q" -port "$p" -expr "$val" -q < /dev/null > /dev/null 2>&1 ;;
    cmd)  split_list "$F_ENV"; envs=(); for e in ${LIST[@]+"${LIST[@]}"}; do envs+=("$(expand_home "$e")"); done
          env ${envs[@]+"${envs[@]}"} sh -c "$val" < /dev/null > /dev/null 2>&1 ;;
    http) [ -n "$p" ] && curl -sf -o /dev/null --max-time 5 "http://127.0.0.1:$p$val" ;;
    *)    [ -z "$p" ] || (exec 3<>"/dev/tcp/127.0.0.1/$p") 2>/dev/null ;;
  esac
}
# NAME...: wait until each passes its ready check or dies, RA_READY_TIMEOUT seconds in all, then report each as
# [OK], [NOT READY] or [DEAD]; returns the number not OK
wait_ready() {
  local n p bad=0 deadline=$(( $(date +%s) + ${RA_READY_TIMEOUT:-120} ))
  for n in "$@"; do
    row_of "$n" || continue; p=$(port_digits "$F_PORT") || p=""
    until ready_one; do alive_one "$F_NAME" "$p" && [ "$(date +%s)" -lt "$deadline" ] || break; sleep 1; done
  done
  sleep 1   # a process that dies right after it is ready shows as dead
  for n in "$@"; do
    row_of "$n" || continue; p=$(port_digits "$F_PORT") || p=""
    if ! alive_one "$F_NAME" "$p"; then printf '  [DEAD]      %s\n' "$F_NAME"; bad=$((bad+1))
    elif ready_one; then printf '  [OK]        %s\n' "$F_NAME"
    else printf '  [NOT READY] %s\n' "$F_NAME"; bad=$((bad+1)); fi
  done
  return "$bad"
}
status() {
  local bad=0 line
  for line in "${ROWS[@]}"; do
    read_row "$line"
    if alive_one "$F_NAME" "$(port_digits "$F_PORT")"; then printf '  [OK]   %s\n' "$F_NAME"
    else printf '  [DEAD] %s\n' "$F_NAME"; bad=$((bad+1)); fi
  done
  return "$bad"
}
modules_present() {   # every KDB-X module the components declare, in a root q's `use` searches
  local m name root f roots found
  roots=$( { [ -n "${QPATH:-}" ] && echo "$QPATH" | tr ':' '\n'; [ -n "${QHOME:-}" ] && echo "$QHOME/mod"
    qbin=$(command -v q 2>/dev/null) && echo "$(dirname "$(dirname "$qbin")")/mod"; echo "$HOME/.kx/mod"; echo "$HOME/q/mod"; } \
    | awk 'NF && !seen[$0]++ {print $0 "/kx"}')
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    name=${m#kx.}; found=""
    for root in $roots; do
      [ -d "$root/$name" ] && found=1
      for f in "$root/$name".*; do [ -e "$f" ] && found=1; done
      [ -n "$found" ] && break
    done
    [ -n "$found" ] || { echo "ERROR: KDB-X module $m not found under: $(echo $roots)" >&2; return 1; }
  done < "$STACK_DIR/stack.modules"
}

case $action in
  print)
    printf '%-14s %-6s %s\n' NAME PORT AFTER
    for line in "${ROWS[@]}"; do
      read_row "$line"
      printf '%-14s %-6s %s\n' "$F_NAME" "$F_PORT" "${F_AFTER//$US/ }"
      [ -n "$F_ENV" ] && printf '    env  %s\n' "${F_ENV//$US/ }"
      [ -n "$F_CMD" ] && printf '    cmd  %s\n' "${F_CMD//$US/ }"
    done ;;

  env)
    load_env "$STACK_DIR/stack.env"
    while IFS= read -r line; do
      case $line in *=*) k=${line%%=*}; printf 'export %s=%q\n' "$k" "${!k}" ;; esac
    done < "$STACK_DIR/stack.env" ;;

  up)
    if [ "${RA_SKIP_MODULE_CHECK:-0}" != 1 ]; then modules_present || exit 1; fi
    [ -f "$PAUSE" ] && rm -f "$PAUSE" && echo "  Cleared watchdog pause flag: $PAUSE"
    for line in "${ROWS[@]}"; do read_row "$line"; start_row || exit 1; done
    wait_ready $(for l in "${ROWS[@]}"; do printf '%s\n' "${l%%"$TAB"*}"; done) ||
      { echo "Some instances are not ready. See $PROCESS_LOG_DIR/startup.log and their logs" >&2; exit 1; } ;;

  down)
    mkdir -p "$(dirname "$PAUSE")" 2>/dev/null && touch "$PAUSE" 2>/dev/null && echo "  Watchdog paused ($PAUSE); up clears it"
    i=${#ROWS[@]}
    while [ "$i" -gt 0 ]; do i=$((i-1)); read_row "${ROWS[$i]}"; stop_one "$F_NAME" "$(port_digits "$F_PORT")"; done
    exit 0 ;;

  status) status; exit $? ;;

  summary)
    printf '%-14s %-6s %-7s %-5s %-11s %s\n' NAME PORT PID STATE UP AFTER
    n_up=0; n_dead=0
    for line in "${ROWS[@]}"; do
      read_row "$line"
      pids=$(pids_of "$F_NAME" "$(port_digits "$F_PORT")"); pid=${pids%% *}
      if [ -n "$pid" ]; then state=up; n_up=$((n_up+1)); et=$(ps -o etime= -p "$pid" 2>/dev/null | tr -d ' ')
      else state=DEAD; n_dead=$((n_dead+1)); pid=-; et=-; fi
      printf '%-14s %-6s %-7s %-5s %-11s %s\n' "$F_NAME" "${F_PORT:--}" "$pid" "$state" "${et:--}" "${F_AFTER//$US/ }"
    done
    printf '\n%d instances: %d up, %d dead\n' "${#ROWS[@]}" "$n_up" "$n_dead"
    exit "$n_dead" ;;

  scale)
    [ -f "$STACK_DIR/stack.args" ] || { echo "No stack installed under $STACK_DIR (or it predates scale): run stack.sh up first" >&2; exit 1; }
    k=${target%%=*}; v=${target#*=}
    a_comps=""; a_extra=""; a_scale=""; a_env=""; a_sf=""; sets=()
    while IFS= read -r l; do
      case $l in comps=*) a_comps=${l#comps=} ;; extra=*) a_extra=${l#extra=} ;; scale=*) a_scale=${l#scale=} ;;
                 envfile=*) a_env=${l#envfile=} ;; stackfile=*) a_sf=${l#stackfile=} ;; set=*) case ${l#set=} in "$k="*) ;; *) sets+=("${l#set=}") ;; esac ;; esac
    done < "$STACK_DIR/stack.args"
    if [ "$k" = RA_SCALE ]; then was=${a_scale:-${RA_SCALE:-1}}; a_scale=$v; else was=${!k}; sets+=("$k=$v"); fi
    # Re-resolve as up did: the caller's environment, the stack file's settings (its composition is in comps=, extra=
    # and scale=), the settings file, the earlier scale overrides, then this one.
    # The installed settings are unset first, so a computed default (DM_VECTOR_HDBS, say) is computed again.
    SC="$(mktemp -d)"; trap 'rm -rf "$NEW" "$SC"' EXIT
    ( while IFS= read -r line; do case $line in *=*) unset "${line%%=*}" ;; esac; done < "$STACK_DIR/stack.env"
      eval "$ORIG_ENV" 2>/dev/null
      if [ -n "$a_sf" ]; then
        # the stack file `up` was given, read as up read it: gone or broken now, it is refused by name, nothing changed
        # shellcheck disable=SC1091
        . "$SELF_DIR/stackfile.sh"
        stackfile_load "$a_sf" || { echo "stack.sh scale: the stack was started with -f $a_sf, which can no longer be read; restore it, or stop the stack and start it again. Nothing was changed." >&2; exit 3; }
      fi
      if [ -n "$a_env" ]; then set -a; . "$a_env"; set +a; fi
      for s in ${sets[@]+"${sets[@]}"}; do export "$s"; done
      q "$RA_CORE/scripts/resolve.q" -out "$SC" -components "$a_comps" -hostMode local \
        ${a_scale:+-scale "$a_scale"} ${a_extra:+-extra "$a_extra"} < /dev/null ) || { [ $? = 3 ] || echo "resolve failed" >&2; exit 1; }
    read_rows "$SC/stack.tsv"; NROWS=(${RROWS[@]+"${RROWS[@]}"})
    names() { local l; for l in "$@"; do printf '%s\n' "${l%%"$TAB"*}"; done; }
    in_list() { local n=$1 l; shift; for l in "$@"; do [ "${l%%"$TAB"*}" = "$n" ] && { printf '%s' "$l"; return 0; }; done; return 1; }
    body() { local r=$1; r=${r#*"$TAB"}; r=${r#*"$TAB"}; r=${r#*"$TAB"}; printf '%s' "$r"; }   # ENV and CMD
    stop_n=(); start_n=(); chg_n=()
    for l in "${ROWS[@]}"; do n=${l%%"$TAB"*}; in_list "$n" ${NROWS[@]+"${NROWS[@]}"} >/dev/null || stop_n=("$n" ${stop_n[@]+"${stop_n[@]}"}); done
    for l in ${NROWS[@]+"${NROWS[@]}"}; do
      n=${l%%"$TAB"*}
      if o=$(in_list "$n" "${ROWS[@]}"); then [ "$(body "$o")" = "$(body "$l")" ] || chg_n+=("$n"); else start_n+=("$n"); fi
    done
    printf '  scale %s: %s -> %s\n' "$k" "${was:-unset}" "$v"
    printf '  stop     %s\n' "${stop_n[*]:--}"
    printf '  restart  %s\n' "${chg_n[*]:--}"
    printf '  start    %s\n' "${start_n[*]:--}"
    if [ -n "$dry" ]; then
      for n in ${chg_n[@]+"${chg_n[@]}"} ${start_n[@]+"${start_n[@]}"}; do
        read_row "$(in_list "$n" "${NROWS[@]}")"; printf '    %-12s %-6s %s\n' "$F_NAME" "$F_PORT" "${F_CMD//$US/ }"
      done
      exit 0
    fi
    # install the new stack first, so status, monitor.sh and restart follow it from here on
    cp "$SC"/stack.* "$STACK_DIR/"
    { printf 'comps=%s\nextra=%s\nscale=%s\nstackfile=%s\nenvfile=%s\n' "$a_comps" "$a_extra" "$a_scale" "$a_sf" "$a_env"
      for s in ${sets[@]+"${sets[@]}"}; do printf 'set=%s\n' "$s"; done; } > "$STACK_DIR/stack.args"
    load_env "$STACK_DIR/stack.env"
    for n in ${stop_n[@]+"${stop_n[@]}"}; do read_row "$(in_list "$n" "${ROWS[@]}")"; stop_one "$F_NAME" "$(port_digits "$F_PORT")"; done
    ROWS=(${NROWS[@]+"${NROWS[@]}"})
    for n in ${chg_n[@]+"${chg_n[@]}"}; do row_of "$n"; stop_one "$F_NAME" "$(port_digits "$F_PORT")"; done
    for l in "${ROWS[@]}"; do   # start order
      n=${l%%"$TAB"*}
      case " ${chg_n[*]} ${start_n[*]} " in *" $n "*) read_row "$l"; start_row || exit 1 ;; esac
    done
    { [ ${#chg_n[@]} -eq 0 ] && [ ${#start_n[@]} -eq 0 ]; } ||
      wait_ready ${chg_n[@]+"${chg_n[@]}"} ${start_n[@]+"${start_n[@]}"} ||
      { echo "Some instances are not ready. See $PROCESS_LOG_DIR/startup.log and their logs" >&2; exit 1; }
    status > /dev/null || { status; echo "Some processes are not running. See $PROCESS_LOG_DIR/startup.log" >&2; exit 1; } ;;

  restart)
    row_of "$target" || { echo "Unknown instance: $target (this stack has: $(for l in "${ROWS[@]}"; do printf '%s ' "${l%%"$TAB"*}"; done))" >&2; exit 1; }
    stop_one "$F_NAME" "$(port_digits "$F_PORT")" || echo "  No running process found for $F_NAME"
    row_of "$target"; start_row || exit 1
    p=$(port_digits "$F_PORT") && { wait_port "$p" 60 || { echo "ERROR: $F_NAME not listening on $p" >&2; exit 1; }; } ;;
esac
