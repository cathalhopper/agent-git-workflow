#!/usr/bin/env bash
#
# Everything about a scenario except running the script, so that the two runners share it.
#
#   scenario.sh list <sh|ps1>                    the ids that apply here, with live or pending
#   scenario.sh steps <id>                       how many steps it has
#   scenario.sh prepare <id> <step> <box> <sh|ps1>
#                                                builds the box, and writes $box/args, one
#                                                argument a line, $box/cwd, $box/env and
#                                                $box/script, which is finish or claim
#   scenario.sh judge <id> <step> <box> <exit code>
#                                                reads $box/out and $box/err. Prints every
#                                                expectation that does not hold, and exits 1
#                                                if there is one
#
# Between prepare and judge the runner runs the script in $box/cwd with $box/env exported
# and tests/fakes first on PATH.

set -euo pipefail

LIB=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/lib/fixture.sh
. "$LIB/fixture.sh"
# shellcheck source=tests/lib/setups.sh
. "$LIB/setups.sh"
# shellcheck source=tests/lib/checks.sh
. "$LIB/checks.sh"

TABLE="${TEST_SCENARIOS:-$FX_REPO/tests/scenarios.txt}"

usage() { sed -n '3,19p' "${BASH_SOURCE[0]}" >&2; exit 2; }

# The table without comments, blanks and padding, tab separated, id repeated on each step.
rows() {
  tr -d '\r' < "$TABLE" | awk -F'|' '
    /^[[:space:]]*(#|$)/ { next }
    NF != 9 && !(NF == 10 && $10 ~ /^[[:space:]]*$/) {
      print "scenarios.txt:" NR ": " NF " fields, not 9" > "/dev/stderr"; exit 2
    }
    { line = ""
      for (i = 1; i <= 9; i++) { gsub(/^[[:space:]]+|[[:space:]]+$/, "", $i); line = line (i > 1 ? "\t" : "") $i }
      print line }'
}

# True on a git without `merge-tree --write-tree`, which arrived in 2.38.
old_git() {
  local v major minor
  v=$(git --version | sed 's/[^0-9]*\([0-9]*\.[0-9]*\).*/\1/')
  major="${v%%.*}"; minor="${v#*.}"
  [ "$major" -lt 2 ] || { [ "$major" -eq 2 ] && [ "$minor" -lt 38 ]; }
}

has_word() { case ",$1," in *",$2,"*) return 0 ;; *) return 1 ;; esac; }

list() {
  local shell="$1" other="ps1" id group rest last='' status all n=0
  [ "$shell" = 'ps1' ] && other="sh"
  all=$(rows)
  while IFS=$'\t' read -r id group rest; do
    [ "$id" != "$last" ] || continue
    last="$id"
    if has_word "$group" old-git; then old_git || continue; else ! old_git || continue; fi
    # TEST_ONLY is a regular expression over the ids.
    if [ -n "${TEST_ONLY:-}" ] && ! [[ "$id" =~ $TEST_ONLY ]]; then continue; fi
    # TEST_SHARD=2/3 is every third scenario, starting at the second.
    n=$((n + 1))
    if [ -n "${TEST_SHARD:-}" ] && [ $(((n - ${TEST_SHARD%/*}) % ${TEST_SHARD#*/})) -ne 0 ]; then continue; fi
    status="live"
    if has_word "$group" pending; then
      # Named for the other shell alone, it is live in this one.
      if has_word "$group" "$shell" || ! has_word "$group" "$other"; then status=pending; fi
    fi
    printf '%s\t%s\n' "$id" "$status"
  done <<<"$all"
  [ -z "${TEST_ONLY:-}" ] || [ "$n" -gt 0 ] || { echo "no scenario matches TEST_ONLY: $TEST_ONLY" >&2; exit 2; }
}

steps() { rows | awk -F'\t' -v id="$1" '$1 == id { n++ } END { print n + 0 }'; }

# Sets SETUP, ARGS, EXIT, STATE, STOP, SAYS and CHECKS from step $2 of scenario $1. One
# field a line, because read folds the empty fields of a tab separated one.
load_row() {
  local row
  row=$(rows | awk -F'\t' -v id="$1" -v step="$2" '$1 == id && ++n == step { for (i = 3; i <= 9; i++) print $i; print "." }')
  [ -n "$row" ] || { echo "no step $2 of scenario '$1'" >&2; exit 2; }
  { IFS= read -r SETUP; IFS= read -r ARGS; IFS= read -r EXIT; IFS= read -r STATE
    IFS= read -r STOP; IFS= read -r SAYS; IFS= read -r CHECKS; } <<<"$row"
  case "$EXIT/$STATE" in [0123]/same|[0123]/moved) : ;; *) echo "scenario '$1': bad exit or state" >&2; exit 2 ;; esac
  [ "$EXIT" -ne 1 ] || [ -n "$STOP" ] || { echo "scenario '$1': exit 1 needs its Stop: line" >&2; exit 2; }
}

# A row whose arguments start with the word claim runs claim.*, and every other runs finish.*.
# --dry-run is -DryRun in PowerShell. Only the flag is respelled, never a value.
write_args() {
  local shell="$1" name a flag word
  while [ "${ARGS#*\{}" != "$ARGS" ]; do
    name="${ARGS#*\{}"; name="${name%%\}*}"
    ARGS="${ARGS%%\{*}$(get_var "$name")${ARGS#*\}}"
  done
  eval "set -- $ARGS"
  echo finish > "$BOX/script"
  if [ "${1:-}" = claim ]; then shift; echo claim > "$BOX/script"; fi
  for a in ${1+"$@"}; do
    if [ "$shell" = 'ps1' ] && [ "${a#--}" != "$a" ]; then
      flag=''
      for word in $(printf '%s' "${a#--}" | tr '-' ' '); do
        flag="$flag$(printf '%s' "${word%"${word#?}"}" | tr '[:lower:]' '[:upper:]')${word#?}"
      done
      a="-$flag"
    fi
    printf '%s\n' "$a"
  done > "$BOX/args"
}

# Runs setup $1. Most rows start from the same one, and starting a process is slow on
# Windows, so with TEST_CACHE set the first setup of a box is built once and copied after.
run_setup() {
  local word="$1" first="$2" old f text
  if [ -z "${TEST_CACHE:-}" ] || [ "$first" -ne 1 ]; then
    "setup_$(printf '%s' "$word" | tr '-' '_')"
    return 0
  fi
  if [ ! -d "$TEST_CACHE/$word" ]; then
    "setup_$(printf '%s' "$word" | tr '-' '_')"
    printf '%s\n' "$BOX" > "$BOX/built-in"
    mkdir -p "$TEST_CACHE"
    cp -R "$BOX" "$TEST_CACHE/$word"
    return 0
  fi
  cp -R "$TEST_CACHE/$word/." "$BOX/"
  # The copy still names the box it was built in.
  old=$(cat "$BOX/built-in")
  for f in "$BOX/env" "$BOX/gh.json" "$BOX"/vars/* "$BOX"/*/.git/config; do
    text=$(cat "$f")
    printf '%s\n' "${text//"$old"/$BOX}" > "$f"
  done
}

prepare() {
  local word rc first=0
  load_row "$1" "$2"
  if [ "$2" -eq 1 ]; then
    make_box "$3"; first=1
  else
    BOX="$3"; fx_isolate
  fi
  # Setups say nothing unless they fail. Not `setup || ...`: that switches errexit off
  # inside the setup, and a command failing halfway would build the wrong box quietly.
  for word in $SETUP; do
    [ "$word" != '+' ] || continue
    set +e
    ( set -e; run_setup "$word" "$first" ) > "$BOX/setup.log" 2>&1
    rc=$?
    set -e
    [ "$rc" -eq 0 ] || { echo "setup '$word' failed:" >&2; cat "$BOX/setup.log" >&2; exit 2; }
    first=0
  done
  write_args "$4"
  get_var CWD > "$BOX/cwd"
  if [ -d "$BOX/remotes/widget.git" ]; then
    set_var MAIN_BEFORE "$(origin_git rev-parse main)"
    fx_tracking_fetched > "$BOX/tracking.fetched"
  fi
  fx_tracking > "$BOX/tracking.before"
  fx_snapshot > "$BOX/snapshot.before"
}

judge() {
  local got rc="$4" word wrong='' said
  load_row "$1" "$2"
  BOX="$3"; fx_isolate
  complain() { wrong="$wrong$1
"; }

  # Colours are off when nothing is a terminal, except that pwsh may keep them.
  cat "$BOX/out" "$BOX/err" | tr -d '\r' | sed $'s/\033\\[[0-9;]*m//g' > "$BOX/said"

  [ "$rc" = "$EXIT" ] || complain "exit code $rc, expected $EXIT"

  got=$(sed -n 's/^Stop: //p' "$BOX/said" | sed -n 1p)
  [ "$got" = "$STOP" ] || complain "Stop: line '$got', expected '$STOP'"

  if [ -n "$SAYS" ]; then
    said=$(cat "$BOX/said")
    case "$said" in *"$SAYS"*) : ;; *) complain "the output does not hold: $SAYS" ;; esac
  fi

  fx_snapshot > "$BOX/snapshot.after"
  if cmp -s "$BOX/snapshot.before" "$BOX/snapshot.after"; then
    [ "$STATE" = same ] || complain 'nothing changed, and something should have'
  else
    [ "$STATE" = moved ] || complain "something changed:
$(diff "$BOX/snapshot.before" "$BOX/snapshot.after" || true)"
    # Whatever the row expects, a run may not claim it changed nothing when it did.
    if grep -iE 'nothing (was|has been) changed' "$BOX/said" > /dev/null; then
      complain "the run said nothing was changed, and something was:
$(diff "$BOX/snapshot.before" "$BOX/snapshot.after" || true)"
    fi
  fi

  # A run that changed nothing still fetches. Its remote-tracking refs are then exactly
  # origin's branches; without a fetch, or with one that reached nothing, exactly as before.
  if [ "$STATE" = same ]; then
    fx_tracking > "$BOX/tracking.after"
    if grep '+ git fetch' "$BOX/said" > /dev/null && [ -d "$BOX/remotes/widget.git" ]; then
      cmp -s "$BOX/tracking.fetched" "$BOX/tracking.after" || complain "the remote-tracking refs are not what the fetch leaves:
$(diff "$BOX/tracking.fetched" "$BOX/tracking.after" || true)"
    else
      cmp -s "$BOX/tracking.before" "$BOX/tracking.after" || complain "the remote-tracking refs moved without a fetch:
$(diff "$BOX/tracking.before" "$BOX/tracking.after" || true)"
    fi
  fi

  for word in $CHECKS; do
    got=$("check_$(printf '%s' "$word" | tr '-' '_')")
    [ -z "$got" ] || complain "$word: $got"
  done

  [ -n "$wrong" ] || return 0
  printf 'scenario %s, step %s: %s\n\n%s\n' "$1" "$2" "$(cat "$BOX/script") $(tr '\n' ' ' < "$BOX/args")" "$wrong"
  printf -- '---- what the run said\n'
  cat "$BOX/said"
  if [ -f "$BOX/gh.json.log" ]; then
    printf -- '---- what gh was asked\n'
    cat "$BOX/gh.json.log"
  fi
  exit 1
}

case "${1:-}/$#" in
  list/2)            list "$2" ;;
  steps/2)           steps "$2" ;;
  prepare/5|judge/5) "$@" ;;
  *)                 usage ;;
esac
