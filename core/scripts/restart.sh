#!/bin/bash
# Restart one instance without taking down the stack: `stack.sh restart` under its older name.
#
# Usage: ./core/scripts/restart.sh <NAME> [-e envfile]    (the name before or after the options)
#   NAME: any instance of the installed stack (TP, RDB, GW, IDB, QP_0, ...), restarted with its installed command
usage() { sed -n '4,5p' "$0" >&2; exit 1; }
name=""; args=()
while [ $# -gt 0 ]; do
  case $1 in
    -e) [ $# -ge 2 ] || usage; args+=(-e "$2"); shift 2 ;;
    -e*) args+=(-e "${1#-e}"); shift ;;
    -*) echo "Unknown option: $1" >&2; usage ;;
    *) [ -z "$name" ] || { echo "Only one instance name is accepted (got $name and $1)" >&2; usage; }; name=$1; shift ;;
  esac
done
[ -n "$name" ] || usage
exec "$(dirname "${BASH_SOURCE[0]}")/stack.sh" restart "$name" ${args[@]+"${args[@]}"}
