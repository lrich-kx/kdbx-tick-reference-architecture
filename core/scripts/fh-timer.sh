#!/bin/bash
# Start or stop the feedhandler publish timer without restarting the FH process.
# Source this file to expose start_fh_timer and stop_fh_timer:
#
#   source ./core/scripts/fh-timer.sh            # or: ENV_FILE=.env source ./core/scripts/fh-timer.sh
#   start_fh_timer   # publish every $FH_TIMER ms
#   stop_fh_timer    # pause publishing
#
# FH_PORT / FH_TIMER are the installed stack's settings (`stack.sh env`, with your ENV_FILE).
eval "$("$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/stack.sh" env ${ENV_FILE:+-e "$ENV_FILE"})"

start_fh_timer() {
  echo "fh:hopen \`::$FH_PORT; fh\"\\\\t $FH_TIMER\";exit 0" | q -q
  echo "FH timer started on port $FH_PORT at $FH_TIMER ms"
}

stop_fh_timer() {
  echo "fh:hopen \`::$FH_PORT; fh\"\\\\t 0\";exit 0" | q -q
  echo "FH timer stopped on port $FH_PORT"
}
