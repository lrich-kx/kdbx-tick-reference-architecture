#!/bin/bash
# Stop the installed stack: `stack.sh down` under its older name.
#
# Usage: ./core/scripts/shutdown.sh [-e envfile]    (the same -e used at startup, so PROCESS_LOG_DIR matches)
#
# Only this stack's processes are stopped: q, this user, this checkout, its -procName and its port. A watchdog
# pause flag is left so a cron'd monitor.sh does not resurrect the stack; startup.sh clears it.
args=()
while getopts 'e:' flag; do
  case $flag in e) args+=(-e "$OPTARG") ;; *) exit 1 ;; esac
done
exec "$(dirname "${BASH_SOURCE[0]}")/stack.sh" down ${args[@]+"${args[@]}"}
