#!/bin/bash
# Restart one instance without taking down the stack: `stack.sh restart` under its older name.
#
# Usage: ./core/scripts/restart.sh <NAME> [-e envfile]
#   NAME: any instance of the installed stack (TP, RDB, GW, IDB, QP_0, ...), restarted with its installed command
name=$1; shift || true
[ -n "$name" ] || { sed -n '4,5p' "$0"; exit 1; }
args=()
while getopts 'e:' flag; do
  case $flag in e) args+=(-e "$OPTARG") ;; *) exit 1 ;; esac
done
exec "$(dirname "${BASH_SOURCE[0]}")/stack.sh" restart "$name" ${args[@]+"${args[@]}"}
