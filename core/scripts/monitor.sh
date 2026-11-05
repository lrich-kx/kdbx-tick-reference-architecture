#!/bin/bash
# Watchdog: check every instance of the installed stack is alive and restart the dead ones.
# Designed to run from cron (e.g. */1 * * * *) or by hand.
#
# Usage: ./core/scripts/monitor.sh [status] [-e envfile]
#   status   read-only: report [OK]/[DEAD], exit non-zero if anything is down, restart nothing
#
# The stack is the one `stack.sh up` (or startup.sh) installed in $PROCESS_LOG_DIR/.stack. Safety: a lock
# makes concurrent runs exit instead of double-launching; the pause flag `stack.sh down` leaves stops the
# watchdog resurrecting a stack that was stopped on purpose (`stack.sh up` clears it).
STACK="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/stack.sh"
status_mode=0; args=()
while [ $# -gt 0 ]; do
  case $1 in status) status_mode=1; shift ;; -e) args+=(-e "$2"); shift 2 ;; *) echo "Unknown option: $1" >&2; exit 1 ;; esac
done
eval "$("$STACK" env ${args[@]+"${args[@]}"})" || exit 1
[ -f "$PROCESS_LOG_DIR/.stack/stack.tsv" ] || { echo "No stack installed under $PROCESS_LOG_DIR — start it with stack.sh up first." >&2; exit 1; }
ts=$(date '+%Y-%m-%dT%H:%M:%S')
pause="${MONITOR_PAUSE_FILE:-${MONITOR_STATE_DIR:-$PROCESS_LOG_DIR}/.monitor-paused}"
lock="${MONITOR_LOCK_FILE:-${MONITOR_STATE_DIR:-$PROCESS_LOG_DIR}/.monitor.lock}"

if [ "$status_mode" != 1 ]; then
  if command -v flock >/dev/null 2>&1; then
    exec 9>"$lock" 2>/dev/null || true
    if ! flock -n 9; then echo "[$ts] another monitor run holds the lock — skipping this tick"; exit 0; fi
  elif [ -f "$lock" ] && kill -0 "$(cat "$lock" 2>/dev/null)" 2>/dev/null; then
    echo "[$ts] another monitor run (pid $(cat "$lock")) is active — skipping this tick"; exit 0
  else
    echo $$ > "$lock"; trap 'rm -f "$lock"' EXIT
  fi
  if [ -f "$pause" ]; then
    echo "[$ts] monitor paused ($pause exists) — not restarting anything."
    echo "  The stack was stopped deliberately. Run stack.sh up (which clears the flag), or delete the file to re-arm."
    exit 0
  fi
fi

report=$("$STACK" status ${args[@]+"${args[@]}"}); dead=$?
if [ "$status_mode" = 1 ]; then
  echo "$report" | sed "s/^ */[$ts] /"
  if [ "$dead" -eq 0 ]; then echo "[$ts] All processes healthy."; exit 0; fi
  echo "[$ts] $dead process(es) DOWN (status mode — nothing restarted)."; exit 1
fi
echo "$report" | sed -n "s/^ *\(\[OK\].*\)/[$ts] \1/p"
for n in $(echo "$report" | sed -n 's/^ *\[DEAD\] //p'); do
  echo "[$ts] [DEAD] $n — restarting..."
  "$STACK" restart "$n" ${args[@]+"${args[@]}"}
done
if [ "$dead" -eq 0 ]; then echo "[$ts] All processes healthy."; else echo "[$ts] Restarted $dead process(es)."; fi
