#!/usr/bin/env bats
#
# Every row of tests/scenarios.txt, through scripts/finish.sh or scripts/claim.sh.
#
#   TEST_BASH   the bash the scripts run under, e.g. /bin/bash for macOS's 3.2. Default: bash
#   TEST_KEEP   set it to keep the boxes, and print where they are
#
# bats tests/finish.bats

ROOT=$(CDPATH='' cd -- "$BATS_TEST_DIRNAME/.." && pwd)
TEST_BASH="${TEST_BASH:-bash}"
SCENARIO="$ROOT/tests/lib/scenario.sh"

# Runs one step and prints what is wrong with it.
run_step() {
  local id="$1" step="$2" box="$3" rc=0
  "$TEST_BASH" "$SCENARIO" prepare "$id" "$step" "$box" sh || return 2
  (
    BOX="$box"
    # shellcheck source=tests/lib/fixture.sh
    . "$ROOT/tests/lib/fixture.sh"
    fx_isolate
    set --
    while IFS= read -r a; do set -- "$@" "$a"; done < "$box/args"
    cd "$(cat "$box/cwd")" || exit 99
    "$TEST_BASH" "./scripts/$(cat "$box/script").sh" "$@" > "$box/out" 2> "$box/err" < /dev/null
  ) || rc=$?
  "$TEST_BASH" "$SCENARIO" judge "$id" "$step" "$box" "$rc"
}

scenario() {
  local id="$1" status="$2" box step steps
  box="$BATS_TEST_TMPDIR/the box"
  mkdir -p "$box"
  box=$(CDPATH='' cd -- "$box" && pwd -P)
  [ -z "${TEST_KEEP:-}" ] || echo "# $id: $box" >&3
  export TEST_CACHE="$BATS_FILE_TMPDIR/cache"
  steps=$("$TEST_BASH" "$SCENARIO" steps "$id")
  for ((step = 1; step <= steps; step++)); do
    run run_step "$id" "$step" "$box"
    if [ "$status" -ne 0 ]; then break; fi
  done
  verdict "$2"
}

verdict() {
  if [ "$1" = live ]; then
    [ "$status" -eq 0 ] || { printf '%s\n' "$output"; return 1; }
  elif [ "$status" -eq 0 ]; then
    echo 'this pending scenario passes: make its row live in tests/scenarios.txt'
    return 1
  elif [ "$status" -ne 1 ]; then
    printf '%s\n' "$output"
    return 1
  else
    [ -z "${GITHUB_STEP_SUMMARY:-}" ] || echo "- ${BATS_TEST_DESCRIPTION}, and fails as recorded" >> "$GITHUB_STEP_SUMMARY"
    skip "PENDING, and fails as recorded: $(sed -n 3p <<<"$output")"
  fi
}

while IFS=$'\t' read -r id status; do
  bats_test_function --description "$status: $id" -- scenario "$id" "$status"
done < <("$TEST_BASH" "$SCENARIO" list sh)
