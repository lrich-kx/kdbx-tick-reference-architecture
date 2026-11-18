#!/bin/bash
# Start the core tick architecture, plus any attached components: `stack.sh up` under its older name.
#
# Usage: ./core/scripts/startup.sh [-e envfile] [-s secondaries] [-c components] [-m scale] [-x extra-dirs] [-n]
#   -e  your settings (plain `export X=value` lines); every component's defaults fill the gaps
#   -s  secondary threads per process (S_FLAG; default 0)
#   -c  comma-separated components to attach (dependencies are added); "all" alone or in the list
#   -m  scale handed to components that scale (RA_SCALE; default 1), a positive whole number
#   -n  dry run: resolve and print the stack (stack.sh print), start nothing
#
#   ./core/scripts/startup.sh -e .env -c intraday-writedown      # tick-x equivalent
# shutdown.sh, restart.sh, monitor.sh and `stack.sh status` act on the stack this installs.
args=(); action=up
while getopts 'e:s:c:m:x:nh' flag; do
  case $flag in
    s) export S_FLAG=$OPTARG ;;
    e|c|m|x) args+=("-$flag" "$OPTARG") ;;
    n) action=print ;;
    *) sed -n '4,9p' "$0" >&2; exit 1 ;;
  esac
done
shift $((OPTIND-1))
[ $# -eq 0 ] || { echo "Unexpected argument(s): $*" >&2; sed -n '4,9p' "$0" >&2; exit 1; }
exec "$(dirname "${BASH_SOURCE[0]}")/stack.sh" "$action" ${args[@]+"${args[@]}"}
