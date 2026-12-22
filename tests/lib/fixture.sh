#!/usr/bin/env bash
#
# Throwaway repositories for the tests. Source this file; it runs nothing itself.
#
# Everything lives in one directory, the box:
#
#   $BOX/remotes/widget.git   origin: a bare repository behind a GitHub URL
#   $BOX/<name>/              one clone per person, with its own repo-local identity
#   $BOX/trees/<name>/        worktrees
#   $BOX/gh.json              the fake gh's state, and gh.json.log, every call it received
#   $BOX/vars/<NAME>          what the helpers share: CLONE, CWD, BRANCH and so on
#   $BOX/env                  NAME=value lines the runner exports for the script under test
#
# Nothing outside the box is read or written: the machine's git configuration, its real gh
# and the Claude Code session variables are all out of reach once fx_isolate has run.
#
# bash 3.2, and Git Bash on Windows, where the PowerShell runner calls it.

FX_LIB=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# Git Bash rewrites arguments that look like paths for a native program. Every path here is
# already in the C:/ form git prints, and rewriting breaks it.
export MSYS2_ARG_CONV_EXCL='*'

# A path as git prints it: C:/... on Windows, physical everywhere, so that paths compare.
fx_path() {
  local p
  p=$(CDPATH='' cd -- "$1" && pwd -P)
  if command -v cygpath >/dev/null 2>&1; then cygpath -m -l "$p"; else printf '%s\n' "$p"; fi
}

FX_REPO=$(fx_path "$FX_LIB/../..")
FX_FAKES="$FX_REPO/tests/fakes"
# The scripts a box is built with. Point it at a broken copy to prove the suite notices.
FX_SCRIPTS="${TEST_SCRIPTS_DIR:-$FX_REPO/scripts}"

# shellcheck disable=SC2034  # setups.sh uses it
ALICE='Alice Example <alice@example.com>'   # runs the scripts; the gh login is alice
BOB='Bob Example <bob@example.com>'         # somebody else

set_var() { printf '%s\n' "$2" > "$BOX/vars/$1"; }
get_var() { cat "$BOX/vars/$1" 2>/dev/null || true; }

# --------------------------------------------------------------------------- isolation

# Cuts this shell off from the machine it runs on. The runners give the script under test
# the same treatment from $BOX/env.
fx_isolate() {
  local v
  for v in $(env | sed -nE 's/^((CLAUDE|GIT_|GH_|AGW_)[A-Z_]*)=.*/\1/p'); do unset "$v"; done
  while IFS= read -r v; do
    [ -n "$v" ] && export "${v?}"
  done < "$BOX/env"
  PATH="$FX_LIB/../fakes:$PATH"   # not $FX_FAKES: a C:/ in PATH reads as two entries
}

# Starts a box in the empty directory $1 and enters its isolation.
make_box() {
  BOX=$(fx_path "$1")
  mkdir -p "$BOX/vars" "$BOX/remotes" "$BOX/trees"
  : > "$BOX/gitconfig"
  cat > "$BOX/env" <<EOF
FAKE_GH_STATE=$BOX/gh.json
GIT_CONFIG_GLOBAL=$BOX/gitconfig
GIT_CONFIG_NOSYSTEM=1
GIT_TERMINAL_PROMPT=0
EOF
  fx_isolate
}

# --------------------------------------------------------------------------- repositories

# origin, seeded by someone who is neither Alice nor Bob with the scripts under test and
# one source file.
make_origin() {
  local seed="$BOX/seed"
  git init -q --bare "$BOX/remotes/widget.git"
  git --git-dir="$BOX/remotes/widget.git" symbolic-ref HEAD refs/heads/main
  git init -q "$seed"
  git -C "$seed" symbolic-ref HEAD refs/heads/main
  set_identity "$seed" 'Sam Seed <sam@example.com>'
  mkdir -p "$seed/src" "$seed/scripts"
  cp "$FX_SCRIPTS"/* "$seed/scripts/"
  cp "$FX_REPO/.gitattributes" "$seed/"
  printf 'one\ntwo\nthree\n' > "$seed/src/limits.txt"
  git -C "$seed" add -A
  git -C "$seed" commit -q -m 'chore: seed the repository'
  git -C "$seed" push -q "$BOX/remotes/widget.git" main
  rm -rf "$seed"
  printf '%s\n' "{\"login\": \"alice\", \"auth\": true, \"host\": \"github.com\",
    \"origin\": \"$BOX/remotes/widget.git\", \"fail\": {}, \"defaults\": {}, \"prs\": []}" > "$BOX/gh.json"
}

origin_git() { git --git-dir="$BOX/remotes/widget.git" "$@"; }

# set_identity <repository> <name <email>>, repo-local
set_identity() {
  git -C "$1" config user.name "${2%% <*}"
  git -C "$1" config user.email "$(printf '%s' "$2" | sed 's/^.*<\(.*\)>$/\1/')"
}

# make_clone <name> <name <email>>: $BOX/<name>, with a GitHub URL that ssh-local serves.
make_clone() {
  git clone -q -c "core.sshCommand=\"$FX_FAKES/ssh-local\" \"$BOX/remotes\"" -c ssh.variant=simple \
    'git@github.com:acme/widget.git' "$BOX/$1"
  set_identity "$BOX/$1" "$2"
}

# commit_file <checkout> <path> <content> <subject>
commit_file() {
  mkdir -p "$1/$(dirname "$2")"
  printf '%s\n' "$3" > "$1/$2"
  git -C "$1" add -f -- "$2"
  git -C "$1" commit -q -m "$4"
}

# claim_branch <checkout> <branch>: cut from origin/main, with a claim commit
claim_branch() {
  git -C "$1" switch -q --no-track -c "$2" origin/main
  git -C "$1" commit -q --allow-empty -m 'claim: rate limiting on the public API' \
    -m 'Scope: Token-bucket rate limiting per API key.' -m 'Touches: src/limits.txt' -m 'Split: No'
}

push_branch() { git -C "$1" push -q -u origin HEAD; }

# land_on_main <path> <content> <subject>: Bob puts a commit on main behind Alice's back
land_on_main() {
  [ -d "$BOX/bob" ] || make_clone bob "$BOB"
  git -C "$BOX/bob" fetch -q
  git -C "$BOX/bob" switch -q main
  git -C "$BOX/bob" merge -q --ff-only origin/main
  commit_file "$BOX/bob" "$1" "$2" "$3"
  push_branch "$BOX/bob"
}

# make_worktree <clone> <branch> <name>: prints the path. The clone is left on main.
make_worktree() {
  git -C "$1" switch -q main
  git -C "$1" worktree add -q "$BOX/trees/$3" "$2"
  printf '%s\n' "$BOX/trees/$3"
}

make_dirty() {
  printf 'half an idea\n' >> "$1/src/limits.txt"
  printf 'scratch\n' > "$1/notes.txt"
}

# The checkout's branch and main both rewrite src/limits.txt.
make_conflicted() {
  commit_file "$1" src/limits.txt "$(printf 'one\nmine\nthree')" 'feat: limit the second line'
  push_branch "$1"
  land_on_main src/limits.txt "$(printf 'one\ntheirs\nthree')" 'fix: a different second line'
}

make_detached() { git -C "$1" switch -q --detach; }

# --------------------------------------------------------------------------- the fake gh

# gh_state <jq filter> [jq arguments]: edits the fake gh's state
gh_state() {
  local filter="$1"; shift
  jq "$@" "$filter" "$BOX/gh.json" > "$BOX/gh.json.new"
  mv "$BOX/gh.json.new" "$BOX/gh.json"
}

# --------------------------------------------------------------------------- snapshots

# Everything a run could change, except the remote-tracking refs: refs, HEADs, working
# trees and what is in them, stashes, worktrees, configuration, origin, and the fake
# GitHub. fx_tracking holds the refs left out, so that the one legitimate change a
# read-only run makes, its fetch, is checked rather than ignored.
fx_snapshot() {
  local clone wt
  clone=$(get_var CLONE)
  export GIT_OPTIONAL_LOCKS=0
  echo '# clone refs'
  git -C "$clone" for-each-ref --format='%(refname) %(objectname) %(symref)' | grep -v '^refs/remotes/' || true
  echo '# origin refs'
  if [ -d "$BOX/remotes/widget.git" ]; then
    origin_git for-each-ref --format='%(refname) %(objectname)'
  else
    echo 'unreachable'
  fi
  echo '# stashes'
  git -C "$clone" stash list
  echo '# worktrees'
  git -C "$clone" worktree list --porcelain
  git -C "$clone" worktree list --porcelain | sed -n 's/^worktree //p' | while IFS= read -r wt; do
    [ -d "$wt" ] || continue
    echo "# working tree $wt"
    git -C "$wt" status --porcelain
    git -C "$wt" rev-parse -q --verify MERGE_HEAD || true
    git -C "$wt" diff --binary HEAD | git hash-object --stdin
    git -C "$wt" ls-files --others --exclude-standard | while IFS= read -r f; do
      git hash-object --no-filters -- "$wt/$f"
    done
  done
  echo '# claimants'
  find "$clone/.git" -name agw-claimant | sort | while IFS= read -r f; do echo "$f $(cat "$f")"; done
  echo '# configuration'
  git -C "$clone" config --local --list
  echo '# GitHub'
  cat "$BOX/gh.json"
}

# The clone's remote-tracking refs as they are.
fx_tracking() {
  git -C "$(get_var CLONE)" for-each-ref --format='%(refname) %(objectname) %(symref)' refs/remotes | sort
}

# The same refs as a successful `git fetch --prune` of origin leaves them: one per branch
# on origin, origin/HEAD resolving through its symref, and other remotes' refs untouched.
fx_tracking_fetched() {
  local head
  { origin_git for-each-ref --format='refs/remotes/origin/%(refname:lstrip=2) %(objectname) ' refs/heads
    head=$(git -C "$(get_var CLONE)" symbolic-ref -q refs/remotes/origin/HEAD || true)
    if [ -n "$head" ]; then
      printf 'refs/remotes/origin/HEAD %s %s\n' \
        "$(origin_git rev-parse "refs/heads/${head#refs/remotes/origin/}")" "$head"
    fi
    fx_tracking | grep -v '^refs/remotes/origin/' || true
  } | sort
}
