#!/usr/bin/env bash
#
# Builds the throwaway repository that stop.tape records, and leaves the shell in it.
# Source it from the root of this repository:
#
#   . docs/demo/setup.sh
#
# origin is a bare repository in a temporary directory, so nothing reaches the network. The
# scripts are this checkout's own copies, unmodified. The directory is deleted when the
# shell exits.

demo_setup() {
  local root hours_ago
  root=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd) || return 1
  DEMO=$(mktemp -d) || return 1
  trap 'rm -rf "$DEMO"' EXIT

  # Neither this machine's git configuration nor its agent session shows in the recording.
  : > "$DEMO/gitconfig"
  export GIT_CONFIG_GLOBAL="$DEMO/gitconfig" GIT_CONFIG_NOSYSTEM=1
  unset CLAUDE_CODE_REMOTE CLAUDECODE AGW_CLAIMANT

  # main, with the scripts and one source file.
  git init -q --bare "$DEMO/origin.git" &&
    git --git-dir="$DEMO/origin.git" symbolic-ref HEAD refs/heads/main &&
    git clone -q "$DEMO/origin.git" "$DEMO/agent-a" 2>/dev/null &&
    cd "$DEMO/agent-a" || return 1
  git symbolic-ref HEAD refs/heads/main
  git config user.name 'Agent A' && git config user.email 'agent-a@example.com'
  mkdir -p scripts src/api
  cp "$root"/scripts/* scripts/
  echo 'export const limit = 100' > src/api/limits.ts
  git add -A && git commit -q -m 'chore: first commit' && git push -q origin HEAD:main

  # Agent A's claim, made three hours ago.
  hours_ago="@$(($(date +%s) - 3 * 3600)) +0000"
  git switch -q --no-track -c feat/api-rate-limiting origin/main
  GIT_AUTHOR_DATE="$hours_ago" GIT_COMMITTER_DATE="$hours_ago" git commit -q --allow-empty \
    -m 'claim: rate limiting on the public API' \
    -m 'Scope: Token-bucket rate limiting per API key.' \
    -m 'Touches: src/api/*' \
    -m 'Split: No'
  git push -q origin feat/api-rate-limiting

  # Agent B, in a clone of its own, about to start on something else.
  git clone -q "$DEMO/origin.git" "$DEMO/agent-b" && cd "$DEMO/agent-b" || return 1
  git config user.name 'Agent B' && git config user.email 'agent-b@example.com'
}

demo_setup
