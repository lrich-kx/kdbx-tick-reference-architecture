#!/bin/bash
# tests/resolver/install-systemd.sh -- install.sh for the systemd target (ticket 58): render the systemd fixture, install
# it under a temporary root, and check what an operator can see: the files, their messages, and the exit status.
# Usage: tests/resolver/install-systemd.sh     (needs q on PATH)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
FIX="$HERE/render-fixtures/systemd"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FAILS=0
ok()   { echo "PASS $1"; }
bad()  { echo "FAIL $1"; FAILS=$((FAILS+1)); }
check() { # name command...
  local name=$1; shift
  if "$@" >/dev/null 2>&1; then ok "$name"; else bad "$name"; fi
}

OUT="$WORK/out"; RA="$WORK/ra"; TREE="$WORK/root"; FQ="$WORK/fakeq"
mkdir -p "$RA" "$FQ/bin"
printf '#!/bin/sh\nexit 0\n' >"$FQ/bin/q"; chmod +x "$FQ/bin/q"

q "$ROOT/core/scripts/render.q" -in "$FIX" -target systemd -out "$OUT" -raHome /opt/unused </dev/null >"$WORK/render.log" 2>&1
check "the systemd fixture renders" test -f "$OUT/kdbx-tick.target"

# a stack resolved with a GPU or requests is refused by the renderer, not installed
q "$ROOT/core/scripts/render.q" -in "$ROOT/tests/resolver/render-fixtures/local" -target systemd -out "$WORK/refused" </dev/null >"$WORK/refused.log" 2>&1
check "requests are refused by the renderer" grep -q "requests, which a unit has no equivalent of" "$WORK/refused.log"

# ---- first install ---------------------------------------------------------------------------------------------
sh "$OUT/install.sh" --ra-home "$RA" --qhome "$FQ" --user nobody --root "$TREE" >"$WORK/first.log" 2>&1
check "the first install succeeds" test $? -eq 0
ENVF="$TREE/etc/kdbx-tick/kdbx-tick.env"
check "the project environment names QHOME" grep -qx "QHOME=$FQ" "$ENVF"
check "the project environment names QBIN" grep -qx "QBIN=$FQ/bin/q" "$ENVF"
check "the project environment names RA_HOME" grep -qx "RA_HOME=$RA" "$ENVF"
check "an instance environment has \$RA_HOME expanded" bash -c "! grep -q '\\\$RA_HOME' '$TREE/etc/kdbx-tick/rdb.env' && grep -q '$RA' '$TREE/etc/kdbx-tick/rdb.env'"
check "the units name no machine path" bash -c "! grep -rq -e '$RA' -e '$FQ' -e '$WORK' '$TREE/etc/systemd/system/kdbx-tick-rdb.service' '$TREE/etc/systemd/system/kdbx-tick.target'"
DROP="$TREE/etc/systemd/system/kdbx-tick-rdb.service.d/ra.conf"
check "the drop-in holds the account" grep -qx "User=nobody" "$DROP"
check "the drop-in holds the working directory" grep -qx "WorkingDirectory=$RA" "$DROP"
check "the drop-in holds the writable sandbox paths" grep -q "ReadWritePaths=$RA/app/hdb" "$DROP"
check "the drop-in holds the read-only sandbox paths" grep -q "ReadOnlyPaths=$RA/app/tplogs" "$DROP"
check "the shared directories exist" test -d "$RA/app/hdb"
check "the target and the ready unit are installed" test -f "$TREE/etc/systemd/system/kdbx-tick-ready.service"

# ---- a re-run changes nothing -------------------------------------------------------------------------------
sh "$OUT/install.sh" --root "$TREE" >"$WORK/again.log" 2>&1
check "a re-run exits 0" test $? -eq 0
check "a re-run reports nothing installed or updated" bash -c "! grep -Eq '^(installed|updated) ' '$WORK/again.log'"

# ---- a changed value prints its diff and changes the file, but starts nothing -------------------------------
NEWRA="$WORK/ra2"; mkdir -p "$NEWRA"
sh "$OUT/install.sh" --ra-home "$NEWRA" --root "$TREE" >"$WORK/changed.log" 2>&1
check "a changed RA_HOME prints a diff line" grep -q "^-RA_HOME=$RA" "$WORK/changed.log"
check "a changed RA_HOME updates the environment file" grep -qx "RA_HOME=$NEWRA" "$ENVF"
check "a changed RA_HOME reports the update" grep -q "^updated " "$WORK/changed.log"

# ---- refusals ----------------------------------------------------------------------------------------------
PATH=/usr/bin:/bin sh "$OUT/install.sh" --ra-home "$RA" --user nobody --root "$WORK/noq" >"$WORK/noq.log" 2>&1
rc=$?
check "no q on PATH and no --qhome is refused with a nonzero exit" test "$rc" -ne 0
check "the refusal names --qhome" grep -q -- "--qhome" "$WORK/noq.log"
check "a missing q leaves nothing behind" test ! -e "$WORK/noq/etc/kdbx-tick"

printf 'hand written\n' >"$TREE/etc/systemd/system/kdbx-tick-tp.service"
sh "$OUT/install.sh" --root "$TREE" >"$WORK/hand.log" 2>&1
check "a unit it did not render is refused" grep -q "refusing to overwrite" "$WORK/hand.log"
check "the hand-written unit is left as it was" grep -qx "hand written" "$TREE/etc/systemd/system/kdbx-tick-tp.service"

if [ "$(id -u)" -ne 0 ]; then
  sh "$OUT/install.sh" --ra-home "$RA" --qhome "$FQ" --user nobody >/dev/null 2>&1
  check "a non-root run without --root is refused" test $? -ne 0
fi
check "nothing is written under /etc/kdbx-tick outside the temporary root" test ! -e /etc/kdbx-tick/kdbx-tick.env

echo "install-systemd: $FAILS failure(s)"
[ "$FAILS" -eq 0 ]
