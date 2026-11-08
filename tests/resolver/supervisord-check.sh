#!/usr/bin/env bash
# tests/resolver/supervisord-check.sh -- render the supervisord target (ticket 59) for the systemd fixture, then check the
# config with supervisor's own parser inside a Python container: it must load, every program must split into a shell
# command that the shell accepts, and the priorities must follow the start order. Needs docker.
# Usage: tests/resolver/supervisord-check.sh
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
SUPERVISOR="${SUPERVISOR:-supervisor==4.2.5}"
WORK="$(mktemp -d "$ROOT/.supervisord-check.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

q "$ROOT/core/scripts/render.q" -in "$HERE/render-fixtures/systemd" -target supervisord -out "$WORK/out" -raHome /opt/ra </dev/null >"$WORK/render.log" 2>&1 \
  || { echo "FAIL supervisord render"; sed 's/^/    /' "$WORK/render.log" | tail -20; exit 1; }

cat >"$WORK/check.py" <<'PY'
import shlex, subprocess, sys
from supervisor.options import ServerOptions
# a host's supervisord.conf has the [supervisord] section and includes conf.d; the stack's file is the include
with open("/tmp/supervisord.conf", "w") as f:
    f.write("[supervisord]\n[include]\nfiles = /conf/kdbx-tick.conf\n")
o = ServerOptions()
o.realize(args=["-c", "/tmp/supervisord.conf"])
groups = o.process_group_configs
# no [group:], on purpose: supervisor restarts every program of a group when one changes, so each program is its own
procs = [pc for g in groups for pc in g.process_configs]
assert all(len(g.process_configs) == 1 for g in groups), "a program shares a group: a scale would restart the stack"
assert all(p.name.startswith("kdbx-tick-") for p in procs), "a program is not named after the project"
assert len(procs) == 8, "expected 8 programs, got %d" % len(procs)
for p in procs:
    assert p.autorestart, p.name + " does not restart"
    assert p.stdout_logfile.startswith("/var/log/kdbx-tick/"), p.name + " logs outside the project log directory"
    assert p.stdout_logfile_maxbytes > 0 and p.stdout_logfile_backups > 0, p.name + " has no log rotation"
    argv = shlex.split(p.command)
    assert argv[:2] == ["/bin/sh", "-c"], p.name + " does not run through a shell"
    syntax = subprocess.run(["sh", "-n", "-c", argv[2]], capture_output=True, text=True)
    assert syntax.returncode == 0, p.name + " has a shell syntax error: " + syntax.stderr
    assert "exec " in argv[2] and "set -a" in argv[2], p.name + " does not load its environment and exec q"
prio = {p.name: p.priority for p in procs}
# a program starts after its upstreams: the sources (tp, idb) first, the gateway (after everything) last
assert prio["kdbx-tick-tp"] == prio["kdbx-tick-idb"] == min(prio.values()), "the sources do not start first"
assert prio["kdbx-tick-hdb"] > prio["kdbx-tick-tp"], "hdb does not start after tp"
assert prio["kdbx-tick-rdb"] > prio["kdbx-tick-idb"], "rdb does not start after idb"
assert prio["kdbx-tick-gw"] == max(prio.values()) and prio["kdbx-tick-gw"] > prio["kdbx-tick-rdb"], "gw does not start last"
print("loaded %d programs; priorities %s" % (len(procs), sorted(prio.items(), key=lambda kv: kv[1])))
PY

if docker run --rm -v "$WORK/out:/conf:ro" -v "$WORK/check.py:/check.py:ro" python:3.12-slim \
    sh -c "pip install -q --disable-pip-version-check '$SUPERVISOR' 'setuptools<81' && mkdir -p /var/log/kdbx-tick && PYTHONWARNINGS=ignore python /check.py" >"$WORK/check.log" 2>&1; then
  echo "PASS supervisord config loads in supervisor"
  sed 's/^/    /' "$WORK/check.log"
else
  echo "FAIL supervisord config"
  sed 's/^/    /' "$WORK/check.log" | tail -30
  exit 1
fi
