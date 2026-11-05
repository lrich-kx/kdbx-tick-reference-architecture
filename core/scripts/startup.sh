#!/bin/bash
# Start the core tick architecture, plus any attached components: `stack.sh up` under its older name.
#
# Usage: ./core/scripts/startup.sh [-e envfile] [-s secondaries] [-c components] [-m scale] [-x extra-dirs]
#   -e  your settings (plain `export X=value` lines); every component's defaults fill the gaps
#   -s  secondary threads per process (S_FLAG; default 0)
#   -c  comma-separated components to attach (dependencies are added), or "all"
#   -m  scale handed to components that scale (RA_SCALE; default 1)
#
#   ./core/scripts/startup.sh -e .env -c intraday-writedown      # tick-x equivalent
# shutdown.sh, restart.sh, monitor.sh and `stack.sh status` act on the stack this installs.
args=()
while getopts 'e:s:c:m:x:h' flag; do
  case $flag in
    s) export S_FLAG=$OPTARG ;;
    e|c|m|x) args+=("-$flag" "$OPTARG") ;;
    *) sed -n '4,8p' "$0"; exit 1 ;;
  esac
done
exec "$(dirname "${BASH_SOURCE[0]}")/stack.sh" up ${args[@]+"${args[@]}"}
