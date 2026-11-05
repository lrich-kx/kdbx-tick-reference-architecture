#!/bin/bash
# core/scripts/stack.sh — run a resolved stack on this host: the bash runner of stack.tsv (tests/resolver/FORMAT.md §5).
#
#   stack.sh up|down|status|print|env [-c components] [-m scale] [-e envfile] [-x extra-component-dirs]
#   stack.sh restart <NAME> [-e envfile]
#
#   up       resolve, install the stack in $PROCESS_LOG_DIR/.stack, start every instance not already running
#            (after the ports it waits for), wait for every port, then report as status does
#   down     stop the installed stack's instances, last first, and leave the watchdog pause flag (monitor.sh)
#   status   [OK]/[DEAD] per installed instance; exits with the number dead
#   restart  stop and start one installed instance
#   print    what these options resolve to: NAME PORT AFTER, then env and cmd
#   env      `export K=V` lines for the installed stack's settings (or, with -c/-m/-x or none installed, for
#            what these options resolve to), for the scripts that run beside a stack: eval "$(stack.sh env)"
#
# The q resolver (core/scripts/resolve.q) composes the settings and computes every command line; this script
# only checks the host has the declared modules, then starts, waits for, stops and lists the rows. -e is a
# file of `export X=value` lines, sourced first so it overrides every component's defaults. The TSV is never
# eval'ed: columns split on TAB, lists on \x1f. Bash 3.2 compatible.

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_CORE="${RA_CORE:-$(dirname "$SELF_DIR")}"
export RA_HOME="${RA_HOME:-$(dirname "$RA_CORE")}"
US=$'\x1f'; TAB=$'\t'
action=${1:-}; [ $# -gt 0 ] && shift
target=""; if [ "$action" = restart ]; then target=${1:-}; [ $# -gt 0 ] && shift; fi
comps=""; extra=""; envfile=""; scale=""; fresh=""
abs() { (cd "$(dirname "$1")" && echo "$(pwd)/$(basename "$1")"); }
while [ $# -gt 0 ]; do
  case $1 in
    -c) comps=$2; fresh=1; shift 2 ;;
    -m) scale=$2; fresh=1; shift 2 ;;
    -e) [ -f "$2" ] || { echo "Config file not found: $2" >&2; exit 1; }; envfile=$(abs "$2"); shift 2 ;;
    -x) for d in ${2//,/ }; do d=$(cd "$d" && pwd) || exit 1; extra="${extra:+$extra,}$d"; done; fresh=1; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done
usage="Usage: stack.sh up|down|status|print|env [-c comps] [-m scale] [-e envfile] [-x dirs] | stack.sh restart NAME [-e envfile]"
case $action in up|down|status|print|env) ;; restart) [ -n "$target" ] || { echo "$usage" >&2; exit 2; } ;; *) echo "$usage" >&2; exit 2 ;; esac

cd "$RA_HOME" || { echo "Cannot cd to RA_HOME=$RA_HOME" >&2; exit 1; }
expand_home() { printf '%s' "${1//\$\{RA_HOME\}/$RA_HOME}" | sed "s|\\\$RA_HOME|$RA_HOME|g"; }

# -e: the user's settings, sourced so they override every component's defaults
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
# up installs the new stack; down/status/restart act on the installed one; print shows what these options resolve to
if [ "$action" = up ] || { [ "$action" != print ] && [ ! -f "$STACK_DIR/stack.tsv" ]; }; then
  [ "$action" = env ] || {   # env only reads
    # the runner's own state; every process creates the directories it uses itself
    mkdir -p "$PROCESS_LOG_DIR" "$PID_DIR" || exit 1
    rm -rf "$STACK_DIR"; mkdir -p "$STACK_DIR"; cp "$NEW"/stack.* "$STACK_DIR/"
  }
fi
{ [ "$action" = print ] || { [ "$action" = env ] && { [ -n "$fresh" ] || [ ! -f "$STACK_DIR/stack.tsv" ]; }; }; } && STACK_DIR="$NEW"

# Row fields -> F_* globals (TAB split without read, which would collapse empty columns).
read_row() {
  local rest=$1 n
  for n in NAME PORT AFTER ENV CMD; do
    printf -v "F_$n" %s "${rest%%"$TAB"*}"
    case $rest in *"$TAB"*) rest=${rest#*"$TAB"} ;; *) rest="" ;; esac
  done
}
split_list() { local IFS=$US; read -r -a LIST <<< "$1"; [ -n "$1" ] || LIST=(); }
port_digits() { local p=${1##*,}; case $p in ''|*[!0-9]*) return 1 ;; *) echo "$p" ;; esac; }

# Rows to run, in file order (header line, if any, starts with NAME).
ROWS=()
while IFS= read -r line || [ -n "$line" ]; do
  case $line in ''|NAME"$TAB"*|'#'*) continue ;; esac
  ROWS+=("$line")
done < "$STACK_DIR/stack.tsv"
row_of() { local l; for l in "${ROWS[@]}"; do case $l in "$1$TAB"*) read_row "$l"; return 0 ;; esac; done; return 1; }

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
alive_one() { [ -n "$(pids_of "$1" "$2")" ]; }
stop_one() {   # NAME PORT
  local pids; pids=$(pids_of "$1" "$2")
  rm -f "$PID_DIR/$1"
  [ -n "$pids" ] || return 1
  # shellcheck disable=SC2086
  kill -9 $pids 2>/dev/null && printf '  Killed %-12s [%s]\n' "$1" "$(echo $pids | tr ' ' ',')"
  sleep 0.3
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
    # every instance listening (or dead), then the same report as status
    for line in "${ROWS[@]}"; do
      read_row "$line"; p=$(port_digits "$F_PORT") || continue
      i=0; while [ "$i" -lt 60 ] && alive_one "$F_NAME" "$p" && ! wait_port "$p" 1; do i=$((i+1)); done
    done
    sleep 1
    status || { echo "Some processes failed to start. See $PROCESS_LOG_DIR/startup.log" >&2; exit 1; } ;;

  down)
    mkdir -p "$(dirname "$PAUSE")" 2>/dev/null && touch "$PAUSE" 2>/dev/null && echo "  Watchdog paused ($PAUSE); up clears it"
    i=${#ROWS[@]}
    while [ "$i" -gt 0 ]; do i=$((i-1)); read_row "${ROWS[$i]}"; stop_one "$F_NAME" "$(port_digits "$F_PORT")"; done
    exit 0 ;;

  status) status; exit $? ;;

  restart)
    row_of "$target" || { echo "Unknown instance: $target (this stack has: $(for l in "${ROWS[@]}"; do printf '%s ' "${l%%"$TAB"*}"; done))" >&2; exit 1; }
    stop_one "$F_NAME" "$(port_digits "$F_PORT")" || echo "  No running process found for $F_NAME"
    row_of "$target"; start_row || exit 1
    p=$(port_digits "$F_PORT") && { wait_port "$p" 60 || { echo "ERROR: $F_NAME not listening on $p" >&2; exit 1; }; } ;;
esac
