#!/usr/bin/env bash
# tests/resolver/systemd-check.sh -- render the systemd target (tickets 56, 57) for the systemd fixture, install it into a Rocky 9
# container with install.sh, and have systemd's own checker verify every unit (systemd-analyze verify), and check the drop-in
# (systemctl is not run: there is no systemd as PID 1 in the container). Needs docker.
# Usage: tests/resolver/systemd-check.sh
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
IMAGE="${SYSTEMD_CHECK_IMAGE:-rockylinux:9}"
WORK="$(mktemp -d "$ROOT/.systemd-check.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

q "$ROOT/core/scripts/render.q" -in "$HERE/render-fixtures/systemd" -target systemd -out "$WORK/out" -raHome /opt/ra </dev/null >"$WORK/render.log" 2>&1 \
  || { echo "FAIL systemd render"; sed 's/^/    /' "$WORK/render.log" | tail -20; exit 1; }

cat >"$WORK/check.sh" <<'SH'
set -e
dnf -y -q install systemd >/dev/null 2>&1
mkdir -p /opt/ra /opt/q/bin && printf '#!/bin/sh\nexit 0\n' >/opt/q/bin/q && chmod +x /opt/q/bin/q
sh /conf/install.sh --ra-home /opt/ra --qhome /opt/q --user root >/tmp/install.log 2>&1 || { cat /tmp/install.log; exit 1; }
cd /etc/systemd/system
units=$(ls kdbx-tick*.service kdbx-tick.target)
out=$(systemd-analyze verify $units 2>&1 || true)
# a unit with a problem prints a line naming it; ignore only the notes about this container having no systemd running
# (a missing program, "Command ... is not executable", is a real failure: the unit would not start)
bad=$(echo "$out" | grep -v -e "^$" -e "Failed to connect to bus" -e "Running in chroot" || true)
if [ -n "$bad" ]; then echo "systemd-analyze verify:"; echo "$bad"; exit 1; fi
n=$(echo "$units" | wc -w)
echo "verified $n units"
grep -q '^ExecStart="/opt/q/bin/q" ' kdbx-tick-rdb.service || { echo "ExecStart does not run the installed q:"; grep ^ExecStart= kdbx-tick-rdb.service; exit 1; }
echo "ExecStart runs the installed q"
d=/etc/systemd/system/kdbx-tick-rdb.service.d/ra.conf
if grep -q "^User=root" $d && grep -q "^WorkingDirectory=/opt/ra" $d; then echo "the drop-in holds the account and the working directory"; else echo "the drop-in is wrong:"; cat $d; exit 1; fi
SH
if docker run --rm -v "$WORK/out:/conf:ro" -v "$WORK/check.sh:/check.sh:ro" "$IMAGE" sh /check.sh >"$WORK/check.log" 2>&1; then
  echo "PASS systemd units verify in $IMAGE"
  sed 's/^/    /' "$WORK/check.log" | tail -5
else
  echo "FAIL systemd units"
  sed 's/^/    /' "$WORK/check.log" | tail -30
  exit 1
fi
