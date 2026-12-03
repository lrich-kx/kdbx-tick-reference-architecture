#!/bin/bash
# tests/resolver/stack-file.sh — the stack file (ADDONS.md, Stack files): `stack.sh -f <file>` resolves what the same
# flags do, a flag beside -f wins over the file's line, add-on directories are relative to the file, and a file that
# names a missing add-on directory, an unknown component or one that is not a name (a path, a pattern) is refused by
# name. Also stack.json's `addons` (each add-on and its directory), and `stack.sh scale` re-reading the stack file
# `up` was given. Nothing is started: every case is `stack.sh print` or `env`, the resolver, or a scale that is
# refused before it changes anything.
#
# Usage: bash tests/resolver/stack-file.sh        (exits non-zero on any failed check)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RA_HOME="$(cd "$HERE/../.." && pwd)"
Q="${Q:-$HOME/.kx/bin/q}"; PATH="$(dirname "$Q"):$PATH"; export PATH
STACK="$RA_HOME/core/scripts/stack.sh"; SF="$RA_HOME/core/scripts/stackfile.sh"
PROBE="$HERE/fixtures/probe"
T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$T"' EXIT
export PROCESS_LOG_DIR="$T/proclogs" HDB_DIR="$T/hdb" TPLOG_DIR="$T/tplogs"
unset RA_SCALE FH_TIMER PROBE_PORT PROBE_INTERVAL STACK_COMPONENTS STACK_ADDONS STACK_SCALE
pass=0; fail=0
ok() { if [ "$1" = 0 ]; then echo "PASS $2"; pass=$((pass+1)); else echo "FAIL $2"; fail=$((fail+1)); fi; }
names() { grep -v -e '^    ' -e '^NAME ' -e '^resolve: ' | awk '{print $1}' | tr '\n' ' '; }

# a stack file in a directory of its own, beside a copy of the probe add-on: the add-on path is relative to the file
mkdir -p "$T/team/addons"; cp -R "$PROBE" "$T/team/addons/probe"
cat > "$T/team/qs.stack.env" <<'EOF'
# a team's stack
STACK_COMPONENTS=query-scaling
STACK_ADDONS=addons/probe
STACK_SCALE=2
export PROBE_PORT=5990
PROBE_INTERVAL=250
EOF
f="$T/team/qs.stack.env"

# 1. -f resolves the stack the same flags do (run from another directory: nothing depends on where it is run)
a=$(cd / && "$STACK" print -f "$f" 2>&1)
b=$(PROBE_PORT=5990 PROBE_INTERVAL=250 "$STACK" print -c query-scaling -x "$T/team/addons/probe" -m 2 2>&1)
[ -n "$a" ] && [ "$a" = "$b" ] && echo "$a" | grep -q '^PROBE  *5990' && echo "$a" | grep -q -- '-interval 250'
ok $? "-f resolves what -c -x -m and the settings do: $(echo "$a" | names)"

# 2. the helper, run as a command: the file, its components, its add-on directories made absolute, its scale
got=$(cd / && "$SF" "$f" 2>&1)
want=$(printf 'file=%s\ncomponents=query-scaling\naddons=%s\nscale=2' "$f" "$T/team/addons/probe")
[ "$got" = "$want" ]; ok $? "stackfile.sh prints the composition, add-ons absolute: $(echo "$got" | tr '\n' ' ')"

# 3. flags beside -f win: -m, -c, -x each replace the file's line; -e is sourced after the file
n=$("$STACK" print -f "$f" -m 3 2>&1 | names)
case " $n " in *" HDB_2 "*" PROBE "*) r=0 ;; *) r=1 ;; esac; ok $r "-m beside -f replaces STACK_SCALE: $n"
n=$("$STACK" print -f "$f" -c "" 2>&1 | names)
case " $n " in *" QR "*|*" HDB_0 "*) r=1 ;; *" PROBE "*) r=0 ;; *) r=1 ;; esac; ok $r "-c beside -f replaces STACK_COMPONENTS (core and the add-on): $n"
n=$("$STACK" print -f "$f" -x "" 2>&1 | names)
case " $n " in *" PROBE "*) r=1 ;; *" QP_1 "*) r=0 ;; *) r=1 ;; esac; ok $r "-x beside -f replaces STACK_ADDONS (none): $n"
echo 'export PROBE_INTERVAL=750' > "$T/over.env"
e=$("$STACK" env -f "$f" -e "$T/over.env" 2>&1)
echo "$e" | grep -q '^export PROBE_INTERVAL=750$' && echo "$e" | grep -q '^export PROBE_PORT=5990$'
ok $? "-e beside -f overrides the file's settings, and the file's others stand"
e=$(PROBE_INTERVAL=1 "$STACK" env -f "$f" 2>&1); echo "$e" | grep -q '^export PROBE_INTERVAL=250$'
ok $? "the file's settings override the caller's environment, as -e's do"
e=$("$STACK" env -f "$f" 2>&1); ! echo "$e" | grep -q STACK_
ok $? "the STACK_ names are not settings of the stack"

# 4. stack.json says which components are add-ons and where each lives (and keeps extras)
( cd /; set -a; . "$f"; set +a; unset STACK_COMPONENTS STACK_ADDONS STACK_SCALE
  "$Q" "$RA_HOME/core/scripts/resolve.q" -out "$T/out" -components query-scaling -extra "$T/team/addons/probe" -scale 2 < /dev/null > /dev/null 2>&1 )
python3 -I - "$T/out/stack.json" "$T/team/addons/probe" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); p = sys.argv[2]
assert d["addons"] == {"probe": p} and d["extras"] == [p], (d["addons"], d["extras"])
assert d["components"] == ["query-scaling", "probe"], d["components"]
by = {i["name"]: i for i in d["instances"]}
assert by["PROBE"]["from"] == ["probe"] and by["GW"]["from"][-1] == "probe" and "probe" not in by["TP"]["from"]
PY
ok $? "stack.json: addons maps each add-on to its directory; from names it on its instances"
( cd /; "$Q" "$RA_HOME/core/scripts/resolve.q" -out "$T/out0" -components query-scaling < /dev/null > /dev/null 2>&1 )
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["addons"] == {} and d["extras"] == []' "$T/out0/stack.json"
ok $? "stack.json: addons is {} when the stack has none"

# 5. refusals name the file
refused() {   # LABEL WANT... ; the stack file is on stdin
  local label=$1 msg rc w; shift
  cat > "$T/team/bad.stack.env"
  msg=$("$STACK" print -f "$T/team/bad.stack.env" 2>&1); rc=$?
  [ "$rc" -eq 1 ] || { ok 1 "$label (rc=$rc): $msg"; return; }
  for w in "$T/team/bad.stack.env" "$@"; do
    case $msg in *"$w"*) ;; *) ok 1 "$label: no '$w' in: $msg"; return ;; esac
  done
  ok 0 "$label: $(echo "$msg" | head -1 | sed "s|$T|<tmp>|g" | cut -c1-150)"
}
refused "a missing add-on directory" "add-on directory addons/gone" <<'EOF'
STACK_ADDONS=addons/probe,addons/gone
EOF
refused "an add-on directory with no component.q" "add-on directory addons in STACK_ADDONS has no component.q" <<'EOF'
STACK_ADDONS=addons
EOF
refused "an unknown component" "unknown component nonesuch" <<'EOF'
STACK_COMPONENTS=intraday-writedown,nonesuch
EOF
refused "a component that is a path, not a name" "'../../x' in STACK_COMPONENTS is not a component's name" <<'EOF'
STACK_COMPONENTS=intraday-writedown,../../x
EOF
refused "a component that is a pattern (it is not expanded)" "'*' in STACK_COMPONENTS is not a component's name" <<'EOF'
STACK_COMPONENTS=*
EOF
refused "an add-on directory that is a pattern (it is not expanded)" "add-on directory addons/* in STACK_ADDONS not found" <<'EOF'
STACK_ADDONS=addons/*
EOF
refused "a scale that is not a number" "STACK_SCALE" <<'EOF'
STACK_SCALE=two
EOF
msg=$("$STACK" print -f "$T/team/none.stack.env" 2>&1); rc=$?
[ "$rc" -eq 1 ] && case $msg in *"Stack file not found: $T/team/none.stack.env"*) true ;; *) false ;; esac
ok $? "a stack file that is not there: $(echo "$msg" | sed "s|$T|<tmp>|g")"

# 6. the sample in config/ resolves
n=$("$STACK" print -f "$RA_HOME/config/sample.stack.env" 2>&1 | names)
case " $n " in *" QP_1 "*" PROBE "*) r=0 ;; *) r=1 ;; esac; ok $r "config/sample.stack.env resolves: $n"

[ -e "$PROCESS_LOG_DIR/.stack" ] && ok 1 "print and env installed a stack"

# 7. scale re-reads the stack file `up` was given as up read it (stackfile_load): gone or broken, it is refused by
#    the file's name before anything is stopped or started. The installed stack is a stand-in: the resolver's output
#    and the stack.args `up` would have written, with no process behind it.
PL="$T/pl-scale"; mkdir -p "$PL/.stack"; was="$T/team/was.stack.env"; cp "$f" "$was"
( cd /; export PROCESS_LOG_DIR="$PL"; set -a; . "$f"; set +a; unset STACK_COMPONENTS STACK_ADDONS STACK_SCALE
  "$Q" "$RA_HOME/core/scripts/resolve.q" -out "$PL/.stack" -components query-scaling -extra "$T/team/addons/probe" -scale 2 < /dev/null > /dev/null 2>&1 )
printf 'comps=query-scaling\nextra=%s\nscale=2\nstackfile=%s\nenvfile=\n' "$T/team/addons/probe" "$was" > "$PL/.stack/stack.args"
cp "$PL/.stack/stack.tsv" "$T/tsv-before"
rm "$was"
msg=$(PROCESS_LOG_DIR="$PL" "$STACK" scale RA_SCALE=3 2>&1); rc=$?
[ "$rc" -eq 1 ] && case $msg in *"Stack file not found: $was"*"Nothing was changed"*) true ;; *) false ;; esac && ! echo "$msg" | grep -q -e 'resolve failed' -e '^  scale '
ok $? "scale, the stack file gone: refused by its name (rc=$rc): $(echo "$msg" | head -1 | sed "s|$T|<tmp>|g" | cut -c1-120)"
printf 'STACK_COMPONENTS=query-scaling\nSTACK_ADDONS=addons/gone\n' > "$was"
msg=$(PROCESS_LOG_DIR="$PL" "$STACK" scale RA_SCALE=3 2>&1); rc=$?
[ "$rc" -eq 1 ] && case $msg in *"Stack file $was: add-on directory addons/gone"*"Nothing was changed"*) true ;; *) false ;; esac && ! echo "$msg" | grep -q '^  scale '
ok $? "scale, the stack file broken: refused by its name (rc=$rc): $(echo "$msg" | head -1 | sed "s|$T|<tmp>|g" | cut -c1-120)"
cmp -s "$PL/.stack/stack.tsv" "$T/tsv-before" && [ ! -e "$PL/.pids" ]
ok $? "... and the installed stack is as it was, nothing started"
echo "---- stack-file: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
