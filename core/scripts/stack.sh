#!/bin/bash
# core/scripts/stack.sh — run a resolved stack: the bash consumer of stack.tsv (tests/resolver/FORMAT.md §5).
#
#   stack.sh up|down|status|print [-c components] [-m scale] [-e envfile] [-x extra-component-dirs]
#
# The q resolver (core/scripts/resolve.q) composes the settings and computes every command line; this
# script only checks the host has the declared modules, then starts, waits for, stops and lists the rows.
# launch.sh supplies run-time helpers only (ports, liveness, kill, module lookup). The TSV is never
# eval'ed: columns split on TAB, lists on \x1f. Bash 3.2 compatible.

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
US=$'\x1f'; TAB=$'\t'
action=${1:-}; [ $# -gt 0 ] && shift
comps=""; extra=""; envfile=""; scale=""
abs() { (cd "$(dirname "$1")" && echo "$(pwd)/$(basename "$1")"); }
while [ $# -gt 0 ]; do
  case $1 in
    -c) comps=$2; shift 2 ;;
    -m) scale=$2; shift 2 ;;
    -e) envfile=$(abs "$2") || exit 1; shift 2 ;;
    -x) for d in ${2//,/ }; do d=$(cd "$d" && pwd) || exit 1; extra="${extra:+$extra,}$d"; done; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done
case $action in up|down|status|print) ;; *) echo "Usage: stack.sh up|down|status|print [-c comps] [-m scale] [-e envfile] [-x dirs]" >&2; exit 2 ;; esac

# shellcheck disable=SC1091
. "$SELF_DIR/lib/launch.sh"
ra_init

expand_home() { printf '%s' "${1//\$\{RA_HOME\}/$RA_HOME}" | sed "s|\\\$RA_HOME|$RA_HOME|g"; }

# Resolve (pure, cheap) every time: its stack.env says where this stack keeps its state.
NEW="$(mktemp -d)"; trap 'rm -rf "$NEW"' EXIT
q "$RA_CORE/scripts/resolve.q" -out "$NEW" -components "$comps" -hostMode local \
  ${scale:+-scale "$scale"} ${envfile:+-env "$envfile"} ${extra:+-extra "$extra"} < /dev/null || { echo "resolve failed" >&2; exit 1; }
while IFS= read -r line; do
  case $line in *=*) export "${line%%=*}=$(expand_home "${line#*=}")" ;; esac
done < "$NEW/stack.env"
STACK_DIR="$PROCESS_LOG_DIR/.stack"
PID_DIR="$PROCESS_LOG_DIR/.pids"
# up installs the new stack; down/status act on the installed one; print shows what these options resolve to
if [ "$action" = up ] || { [ "$action" != print ] && [ ! -f "$STACK_DIR/stack.tsv" ]; }; then
  ra_ensure_dirs; mkdir -p "$PID_DIR"
  rm -rf "$STACK_DIR"; mkdir -p "$STACK_DIR"; cp "$NEW"/stack.* "$STACK_DIR/"
fi
[ "$action" = print ] && STACK_DIR="$NEW"

# Row fields -> F_* globals (TAB split without read, which would collapse empty columns).
read_row() {
  local rest=$1 n
  for n in NAME PORT AFTER LIFECYCLE KIND ENV CMD; do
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

row_is_run() { [ "$F_LIFECYCLE" = service ] && [ "$F_KIND" != external ]; }

stop_one() {
  local pf="$PID_DIR/$1" pid
  ra_kill "$1" && { rm -f "$pf"; return 0; }
  if [ -f "$pf" ]; then
    pid=$(cat "$pf"); rm -f "$pf"
    kill "$pid" 2>/dev/null && printf '  Killed %-12s [%s]\n' "$1" "$pid"
  fi
}
alive_one() {
  local pf="$PID_DIR/$1"
  ra_proc_alive "$1" && return 0
  [ -f "$pf" ] && kill -0 "$(cat "$pf")" 2>/dev/null
}

case $action in
  print)
    printf '%-14s %-6s %-9s %-8s %s\n' NAME PORT LIFECYCLE KIND AFTER
    for line in "${ROWS[@]}"; do
      read_row "$line"
      printf '%-14s %-6s %-9s %-8s %s\n' "$F_NAME" "$F_PORT" "$F_LIFECYCLE" "$F_KIND" "${F_AFTER//$US/ }"
      [ -n "$F_ENV" ] && printf '    env  %s\n' "${F_ENV//$US/ }"
      [ -n "$F_CMD" ] && printf '    cmd  %s\n' "${F_CMD//$US/ }"
    done ;;

  up)
    # the host must have every KDB-X module the components declare, then stack.prepare, then the processes
    if [ "${RA_SKIP_MODULE_CHECK:-0}" != 1 ]; then
      while IFS= read -r m; do
        [ -z "$m" ] || ra_module_present "$m" || { echo "ERROR: KDB-X module $m not found under: $(ra_module_roots | tr '\n' ' ')" >&2; exit 1; }
      done < "$STACK_DIR/stack.modules"
    fi
    if [ -f "$STACK_DIR/stack.prepare" ]; then
      while IFS= read -r line; do
        [ -n "$line" ] || continue
        split_list "$line"; op=${LIST[0]}; a1=$(expand_home "${LIST[1]}"); a2=$(expand_home "${LIST[2]:-}")
        case $op in
          mkdir) mkdir -p "$a1" ;;
          link)  ln -sfn "$a1" "$a2" ;;
          rm)    case $a1 in ''|/) echo "refusing rm of '$a1'" >&2 ;; *) rm -rf "$a1" ;; esac ;;
          *) echo "Unknown prepare op: $op" >&2; exit 1 ;;
        esac
      done < "$STACK_DIR/stack.prepare"
    fi
    for line in "${ROWS[@]}"; do
      read_row "$line"; row_is_run || continue
      split_list "$F_AFTER"
      for a in "${LIST[@]}"; do
        # Port of that instance: the row for $a (external instances are addresses, not waited on).
        for l2 in "${ROWS[@]}"; do
          case $l2 in "$a$TAB"*) ;; *) continue ;; esac
          rest=${l2#*"$TAB"}; ap=${rest%%"$TAB"*}
          rest=${rest#*"$TAB"}; rest=${rest#*"$TAB"}; rest=${rest#*"$TAB"}; ak=${rest%%"$TAB"*}
          [ "$ak" = external ] && break
          ap=$(port_digits "$ap") && { ra_wait_port "$ap" 60 || { echo "ERROR: $a not listening on $ap (needed by $F_NAME)" >&2; exit 1; }; }
          break
        done
      done
      split_list "$F_ENV"; envs=()
      for e in "${LIST[@]}"; do envs+=("$(expand_home "$e")"); done
      split_list "$F_CMD"; cmd=()
      for t in "${LIST[@]}"; do cmd+=("$(expand_home "$t")"); done
      [ "${#cmd[@]}" -gt 0 ] || continue
      if alive_one "$F_NAME"; then printf '  Already running %s\n' "$F_NAME"; continue; fi
      env "${envs[@]}" "${cmd[@]}" < /dev/null >> "$PROCESS_LOG_DIR/startup.log" 2>&1 &
      echo $! > "$PID_DIR/$F_NAME"
      printf '  Started %-12s [%s]\n' "$F_NAME" "$F_PORT"
    done ;;

  down)
    names=()
    for line in "${ROWS[@]}"; do read_row "$line"; row_is_run && names+=("$F_NAME"); done
    i=${#names[@]}
    while [ "$i" -gt 0 ]; do i=$((i-1)); stop_one "${names[$i]}"; done ;;

  status)
    bad=0
    for line in "${ROWS[@]}"; do
      read_row "$line"; row_is_run || continue
      if alive_one "$F_NAME"; then printf '  [OK]   %s\n' "$F_NAME"
      else printf '  [DEAD] %s\n' "$F_NAME"; bad=$((bad+1)); fi
    done
    exit "$bad" ;;
esac
