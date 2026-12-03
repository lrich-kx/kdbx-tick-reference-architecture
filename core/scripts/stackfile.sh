#!/bin/bash
# core/scripts/stackfile.sh — read a stack file: one file that names a stack (ADDONS.md, Reference, Stack files).
#
#   . core/scripts/stackfile.sh; stackfile_load <file>      from a bash script (stack.sh -f does this)
#   core/scripts/stackfile.sh <file>                        from anything else: prints what the file composes
#
# A stack file is a settings file, as `stack.sh -e` takes (shell `NAME=value` lines, with or without `export`),
# in which three names say what the stack is made of:
#
#   STACK_COMPONENTS   the repository's components, as -c takes them (comma or space separated; `all`)
#   STACK_ADDONS       add-on directories, as -x takes them; a relative one is relative to the file's directory
#   STACK_SCALE        the scale, as -m takes it
#
# Every other line is a setting of the stack. stackfile_load sources the file with its settings exported, so they
# override the components' defaults, and leaves the composition in SF_FILE (the file, absolute), SF_COMPONENTS
# (comma separated), SF_ADDONS (absolute directories, comma separated) and SF_SCALE; the three STACK_ names are
# unset again, so they reach no process. It returns 1, with a message that names the file, when the file is
# missing or does not source, when a component it names is not a component's name (letters, digits, `_` and `-`,
# so never a path) or is not in this repository, when an add-on directory is missing or has no component.q, or when
# its scale is not a positive whole number. The two lists are split without pathname expansion, so a `*` in one is
# a character, never the files it matches. It needs RA_HOME (the
# repository), which it works out from its own place when unset. Run as a command it prints four lines
# (file=, components=, addons=, scale=) and exports nothing. Bash 3.2 compatible.

stackfile_load() {
  local f=$1 dir c d a home cs ds
  home="${RA_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
  SF_FILE=""; SF_COMPONENTS=""; SF_ADDONS=""; SF_SCALE=""
  [ -f "$f" ] || { echo "Stack file not found: $f" >&2; return 1; }
  dir=$(cd "$(dirname "$f")" && pwd) || return 1
  SF_FILE="$dir/$(basename "$f")"
  unset STACK_COMPONENTS STACK_ADDONS STACK_SCALE
  set -a
  # shellcheck disable=SC1090
  . "$SF_FILE" || { set +a; echo "Stack file $SF_FILE: it does not source as shell (NAME=value lines)" >&2; return 1; }
  set +a
  # read -a splits on blanks and globs nothing, which a bare $(...) in a for would
  IFS=' ' read -r -a cs <<< "$(printf '%s' "${STACK_COMPONENTS:-}" | tr ',\n\t' '   ')"
  IFS=' ' read -r -a ds <<< "$(printf '%s' "${STACK_ADDONS:-}" | tr ',\n\t' '   ')"
  for c in ${cs[@]+"${cs[@]}"}; do
    case $c in
      ''|[!A-Za-z0-9]*|*[!A-Za-z0-9_-]*)
        echo "Stack file $SF_FILE: '$c' in STACK_COMPONENTS is not a component's name (letters, digits, _ and -; an add-on directory goes in STACK_ADDONS)" >&2; return 1 ;;
    esac
    [ "$c" = all ] || [ -f "$home/components/$c/component.q" ] ||
      { echo "Stack file $SF_FILE: unknown component $c in STACK_COMPONENTS (no components/$c/component.q in $home)" >&2; return 1; }
    SF_COMPONENTS="${SF_COMPONENTS:+$SF_COMPONENTS,}$c"
  done
  for d in ${ds[@]+"${ds[@]}"}; do
    case $d in /*) a=$d ;; *) a="$dir/$d" ;; esac
    [ -d "$a" ] || { echo "Stack file $SF_FILE: add-on directory $d in STACK_ADDONS not found (looked for $a)" >&2; return 1; }
    a=$(cd "$a" && pwd) || return 1
    [ -f "$a/component.q" ] || { echo "Stack file $SF_FILE: add-on directory $d in STACK_ADDONS has no component.q ($a)" >&2; return 1; }
    SF_ADDONS="${SF_ADDONS:+$SF_ADDONS,}$a"
  done
  case ${STACK_SCALE:-} in
    '') ;;
    0*|*[!0-9]*) echo "Stack file $SF_FILE: STACK_SCALE takes a positive whole number of instances (got '$STACK_SCALE')" >&2; return 1 ;;
    *) SF_SCALE=$STACK_SCALE ;;
  esac
  unset STACK_COMPONENTS STACK_ADDONS STACK_SCALE
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  [ $# -eq 1 ] || { echo "Usage: stackfile.sh <file>" >&2; exit 2; }
  stackfile_load "$1" || exit 1
  printf 'file=%s\ncomponents=%s\naddons=%s\nscale=%s\n' "$SF_FILE" "$SF_COMPONENTS" "$SF_ADDONS" "$SF_SCALE"
fi
