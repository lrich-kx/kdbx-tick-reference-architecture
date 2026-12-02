#!/bin/sh
# wait-ready.sh -- block until one instance passes its readiness check, or fail on timeout (ADDONS.md, Readiness).
#
#   wait-ready.sh KIND VALUE PORT [TIMEOUT]
#
# KIND is one of:
#   q     VALUE is a q expression; ready.q asks the instance on PORT for it and it must answer 1b
#   cmd   VALUE is a shell line, run with this environment; ready when it exits 0
#   http  VALUE is a path, GET on 127.0.0.1:PORT with curl; ready on a 2xx answer
#   none  no check: ready once PORT accepts a connection (ready.q with 1b)
# TIMEOUT is in seconds (default 300). Exit 0 when ready; 1 on timeout, naming the check and the wait; 2 on bad usage.
# Needs RA_HOME (for ready.q) and, for the q and none kinds, QBIN (the q binary; default q on PATH).
# Dependents run this before their own q process starts, so a late upstream makes the dependent fail and restart.
set -u

usage() { echo "usage: wait-ready.sh q|cmd|http|none VALUE PORT [TIMEOUT]" >&2; exit 2; }
[ $# -ge 3 ] || usage
kind=$1; value=$2; port=$3; timeout=${4:-300}
case $kind in q|cmd|http|none) ;; *) echo "wait-ready: unknown readiness kind $kind" >&2; usage ;; esac
case $timeout in ''|*[!0-9]*) echo "wait-ready: timeout must be a whole number of seconds" >&2; exit 2 ;; esac
# a check whose tool is missing would only time out: say what to install instead
if [ "$kind" = http ] && ! command -v curl >/dev/null 2>&1; then echo "wait-ready: an http check needs curl, which is not installed on this host" >&2; exit 2; fi

check() {
  case $kind in
    q)    "${QBIN:-q}" "${RA_HOME:?wait-ready: RA_HOME is not set}/core/scripts/ready.q" -port "$port" -expr "$value" -q </dev/null >/dev/null 2>&1 ;;
    none) "${QBIN:-q}" "${RA_HOME:?wait-ready: RA_HOME is not set}/core/scripts/ready.q" -port "$port" -expr "1b" -q </dev/null >/dev/null 2>&1 ;;
    cmd)  sh -c "$value" </dev/null >/dev/null 2>&1 ;;
    http) curl -sf -o /dev/null --max-time 5 "http://127.0.0.1:$port$value" ;;
  esac
}

start=$(date +%s)
until check; do
  if [ $(( $(date +%s) - start )) -ge "$timeout" ]; then
    echo "wait-ready: the $kind check on port $port was not ready after ${timeout}s" >&2
    exit 1
  fi
  sleep 1
done
echo "wait-ready: the $kind check on port $port passed" >&2
