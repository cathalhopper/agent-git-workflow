#!/usr/bin/env bash
#
# Takes a finished branch from "the code works" to "squash-merged and cleaned up".
# This is docs/development/finishing-work.md sections 1 to 7, mechanised.
#
# Usage:
#   ./scripts/finish.sh                        sections 1-2. Reports. Changes nothing
#   ./scripts/finish.sh --pr --testing "..."   sections 3-4. Updates from base, pushes, opens the PR
#   ./scripts/finish.sh --merge                sections 5-6. Verifies, squash-merges, cleans up
#   ./scripts/finish.sh --cleanup              section 6 only. Recovery path after a merge
#
# Add --dry-run to any stage to print the commands without running them.
# Run with -h for the full flag list.
#
# WHAT THE BARE RUN GUARANTEES
#   It creates no commit, no branch and no pull request; it deletes nothing; it changes no
#   local branch, no working tree and nothing on the remote. It does update your
#   remote-tracking refs, because every answer it gives depends on them being current -
#   and section 1 of the document is explicit that a check against a stale remote is worse
#   than no check, since it returns "all clear" with authority.
#
# WHAT IT DELIBERATELY WILL NOT DO
#   It will not judge your diff, run your tests, resolve a merge conflict, or decide whether
#   a change a project scan stopped on was intended. It surfaces those and stops. Section 2
#   of the document is a human judgement and this script gathers the evidence for it,
#   nothing more.
#
# WHAT THE PROJECT SUPPLIES
#   scripts/workflow.conf      KEY=value settings: the base branches, the branch-name
#                              prefixes and any base a prefix maps to, the check
#                              command quoted in messages, and the
#                              path classes flagged for --acknowledge. Every key has a
#                              default, so a missing file changes nothing.
#   scripts/finish-project.sh  optional. Sourced if present; defines project_scans, which
#                              runs after the built-in scans. A scan that needs a human
#                              assertion asks for one by name with is_declared, and the
#                              run supplies it with --declare <name>; the declaration is
#                              written into the pull request body. A name no scan asked
#                              for is a usage error. finish-project.sh.example carries
#                              the contract.
#
# THE COMPLETE SET OF COMMANDS THAT CHANGE ANYTHING
#   Fourteen, and `git fetch` is the only one that is not behind run() - it runs even
#   under --dry-run, because every answer this script gives depends on it. Nothing else
#   in this file mutates anything.
#
#     git fetch --prune <remote>                 origin, then every other remote
#     git merge origin/<base>
#     git merge --abort
#     git push -u origin <branch>
#     gh pr create --base <base> --title <t> --body-file <f> [--draft]
#     gh pr edit <n> --body-file <f>
#     gh pr ready <n>
#     gh pr merge <n> --squash --subject <t> --body-file <f> --match-head-commit <sha>
#     git push origin --delete <branch>
#     git switch <base>
#     git merge --ff-only origin/<base>
#     git worktree remove <path>
#     git worktree prune
#     git branch -D <branch>
#
#   Proving that a branch landed also runs git merge-tree and git commit-tree, and the bare
#   run predicts a conflict with git merge-tree. Both write
#   objects that no ref reaches, and move no ref, no index and no working tree.
#
#   No command this script runs forces, rebases, resets or stashes. The words themselves
#   appear further down, in comments and in the messages that refuse those actions, so the
#   audit is a grep and a read of each hit:
#     grep -n -- '--force\|force-with-lease\|rebase\|reset --hard\|stash' scripts/finish.sh
#   Every hit outside this block is a comment or a refusal message, never a command.
#
# WHY THERE IS NO --force, --skip-checks OR --yes, AND WHY YOU MUST NOT ADD ONE
#   Permission systems match on command prefixes. The moment "finish.sh --merge" is approved,
#   "finish.sh --merge --force" is approved too - by the same rule, without anyone deciding
#   it should be. An override flag on this script is therefore not an escape hatch used in
#   emergencies; it is effectively always on from the moment the tool is trusted. Every stop
#   in this script corresponds to a rule in section 9 of the document. If one fires, the
#   answer is to fix the branch, or to report the stop and wait - never to do the same
#   operation by hand.
#
# See docs/development/finishing-work.md for what this does and why.

set -euo pipefail

# --------------------------------------------------------------------------- arguments

STAGE='report'
STAGE_SET=0
DRYRUN=0
DRAFT=0
TESTING=''
NOTES=''
BASE_ARG=''
SCOPE_ARG=''
TITLE_ARG=''
DECLARE=''
ACK=''
BRANCH_ARG=''
SHA_ARG=''

usage() {
  echo "usage: $0 [--pr --testing <text> | --merge | --cleanup] [--dry-run] [options]" >&2
  echo "       run '$0 -h' for the full list" >&2
}

set_stage() {
  if [ "$STAGE_SET" -eq 1 ]; then
    echo "two stage flags given: only one of --pr, --merge, --cleanup per run" >&2
    echo "each stage does one thing, so that what a run will do is knowable before it runs" >&2
    exit 2
  fi
  STAGE="$1"
  STAGE_SET=1
}

# $1 is the flag name, $2 the count of remaining arguments including the flag, and $3 the
# argument after it. Another flag there is a value left out: taken as text, it would turn
# --testing --dry-run into a run that pushes.
need_value() {
  local missing=0
  [ "$2" -ge 2 ] || missing=1
  case "${3:-}" in
    --pr|--merge|--cleanup|--dry-run|--draft|--testing|--notes|--base|--scope|--title) missing=1 ;;
    --declare|--acknowledge|--branch|--sha|-h|--help) missing=1 ;;
  esac
  if [ "$missing" -eq 1 ]; then
    echo "$1 needs a value" >&2
    exit 2
  fi
}

while [ $# -gt 0 ]; do
  case "$1" in
    --pr)          set_stage pr ;;
    --merge)       set_stage merge ;;
    --cleanup)     set_stage cleanup ;;
    --dry-run)     DRYRUN=1 ;;
    --draft)       DRAFT=1 ;;
    --testing)     need_value "$1" $# "${2:-}"; TESTING="$2"; shift ;;
    --notes)       need_value "$1" $# "${2:-}"; NOTES="$2"; shift ;;
    --base)        need_value "$1" $# "${2:-}"; BASE_ARG="$2"; shift ;;
    --scope)       need_value "$1" $# "${2:-}"; SCOPE_ARG="$2"; shift ;;
    --title)       need_value "$1" $# "${2:-}"; TITLE_ARG="$2"; shift ;;
    --declare)     need_value "$1" $# "${2:-}"; DECLARE="$2"; shift ;;
    --acknowledge) need_value "$1" $# "${2:-}"; ACK="$2"; shift ;;
    --branch)      need_value "$1" $# "${2:-}"; BRANCH_ARG="$2"; shift ;;
    --sha)         need_value "$1" $# "${2:-}"; SHA_ARG="$2"; shift ;;
    -h|--help)
      # Print the header comment block: every comment line after the shebang, up to the
      # first line that is not a comment. No line numbers to drift.
      awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "$0"
      exit 0
      ;;
    *)
      echo "unknown argument: $1" >&2
      usage
      exit 2
      ;;
  esac
  shift
done

# --------------------------------------------------------------------------- output

if [ -t 1 ]; then
  BOLD=$(printf '\033[1m'); DIM=$(printf '\033[2m'); RED=$(printf '\033[31m')
  GREEN=$(printf '\033[32m'); YELLOW=$(printf '\033[33m'); CYAN=$(printf '\033[36m')
  RESET=$(printf '\033[0m')
else
  BOLD=''; DIM=''; RED=''; GREEN=''; YELLOW=''; CYAN=''; RESET=''
fi

# Named 'section', not 'head' - a function called head would shadow the head command.
section() {
  printf '\n%s%s%s\n' "$CYAN" "$1" "$RESET"
  printf '%s%s%s\n' "$DIM" "$(printf '%*s' "${#1}" '' | tr ' ' '-')" "$RESET"
}
fine()   { printf '  %s%s%s\n' "$DIM" "$1" "$RESET"; }
action() { printf '  %s%s%s\n' "$YELLOW" "$1" "$RESET"; }
good()   { printf '  %s%s%s\n' "$GREEN" "$1" "$RESET"; }
plain()  { printf '  %s\n' "$1"; }

have() { command -v "$1" >/dev/null 2>&1; }

# Plain strings rather than arrays: macOS still ships bash 3.2, where ${#arr[@]} on an
# empty array under `set -u` is an unbound-variable error. Same constraint as setup.sh.
FINDINGS=0
FLAGGED=''        # newline separated paths from the suspicious-path scan
CLEANUP_NOTES=''  # comma separated, becomes the Cleanup: line of the section 7 report
NOTES_EXTRA=''    # newline separated, appended to the Notes: field of the pull request
DECLARED=''       # newline separated names given with --declare
DECLARED_ASKED='' # newline separated names a scan asked is_declared about this run
DECLARED_USED=''  # comma separated names a scan asked about and found declared
RAN=''            # newline separated, every state-changing command run() completed
CUR_SECTION=1     # cites finishing-work.md section 1 to 6 by number, one per stage

add_flagged() { FLAGGED="${FLAGGED}${FLAGGED:+$'\n'}$1"; }
add_cleanup() { CLEANUP_NOTES="${CLEANUP_NOTES}${CLEANUP_NOTES:+, }$1"; }
add_note()    { NOTES_EXTRA="${NOTES_EXTRA}${NOTES_EXTRA:+$'\n'}$1"; }

# True when --declare named $1. Only a scan that is about to stop asks, so the set of
# names asked about this run is exactly the set --declare may name: a declaration that
# nothing asked for is refused after the scans, which is what stops --declare being a
# way to pre-authorise a stop that has not fired.
is_declared() {
  local name="$1" d
  DECLARED_ASKED="${DECLARED_ASKED}${DECLARED_ASKED:+$'\n'}$name"
  while IFS= read -r d; do
    if [ "$d" = "$name" ]; then
      DECLARED_USED="${DECLARED_USED}${DECLARED_USED:+, }$name"
      return 0
    fi
  done <<EOF
$DECLARED
EOF
  return 1
}

finding() {
  FINDINGS=$((FINDINGS + 1))
  printf '  %s%-18s%s %s\n' "$YELLOW" "$1" "$RESET" "$2"
}

# Every stop in this script ends here. Nothing is attempted after it. It names what this
# run already changed: a stop after a push that says nothing changed would be believed.
stop() {
  printf '\n%sStop: %s%s\n' "$RED" "$1" "$RESET" >&2
  shift
  # Indent every line of every argument, not just the first: several call sites pass a
  # captured multi-line list and the continuations have to line up with it.
  while [ $# -gt 0 ]; do printf '%s\n' "$1" | sed 's/^/       /' >&2; shift; done
  echo '' >&2
  if [ -z "$RAN" ]; then
    printf '%sNothing was changed.%s\n' "$DIM" "$RESET" >&2
  else
    printf '%sAlready done in this run, and not undone:%s\n' "$YELLOW" "$RESET" >&2
    printf '%s\n' "$RAN" | sed 's/^/  /' >&2
  fi
  printf '%sSee docs/development/finishing-work.md section %s%s\n\n' "$DIM" "$CUR_SECTION" "$RESET" >&2
  exit 1
}

# Not yet, rather than no. Exit 3 so a caller can tell "wait" from "stop".
retry_later() {
  printf '\n%sNot yet: %s%s\n' "$YELLOW" "$1" "$RESET" >&2
  shift
  while [ $# -gt 0 ]; do printf '%s\n' "$1" | sed 's/^/         /' >&2; shift; done
  printf '\n' >&2
  if [ -n "$RAN" ]; then
    printf '%sAlready done in this run, and not undone:%s\n' "$YELLOW" "$RESET" >&2
    printf '%s\n\n' "$RAN" | sed '/./s/^/  /' >&2
  fi
  exit 3
}

# ----------------------------------------------------------------- project settings

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

# scripts/workflow.conf is the one file a project edits. KEY=value lines, no quoting, no
# expansion, read with a loop rather than sourced so that a settings file can never run
# code. Every key has a default here, so a missing file changes nothing.
PROJECT_NAME='this repository'
DEFAULT_BASE=''
ALT_BASES=''
BASE_BY_PREFIX=''
BRANCH_TYPES='feat,fix,spike,docs,chore'
CHECK_COMMAND='./scripts/check.sh'
LOCKFILES='Cargo.lock,package-lock.json,pnpm-lock.yaml,yarn.lock,poetry.lock,Gemfile.lock,go.sum,composer.lock'
GOVERNING_PATHS='.gitattributes,.gitignore,.github/*,scripts/*'
SCAFFOLDING_PATTERN=''
LARGE_DIFF_LINES=2000

load_config() {
  local conf="$SCRIPT_DIR/workflow.conf" line key value
  [ -r "$conf" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in
      *=*) : ;;
      *) echo "workflow.conf: not a KEY=value line: $line" >&2; exit 2 ;;
    esac
    key="${line%%=*}"
    value="${line#*=}"
    case "$key" in
      PROJECT_NAME)          [ -n "$value" ] && PROJECT_NAME="$value" ;;
      DEFAULT_BASE)          DEFAULT_BASE="$value" ;;
      ALT_BASES)             ALT_BASES="$value" ;;
      BASE_BY_PREFIX)        BASE_BY_PREFIX="$value" ;;
      BRANCH_TYPES)          [ -n "$value" ] && BRANCH_TYPES="$value" ;;
      CHECK_COMMAND)         [ -n "$value" ] && CHECK_COMMAND="$value" ;;
      CHECK_COMMAND_WINDOWS) : ;;   # read by the PowerShell twin
      WORKFLOW_VERSION)      : ;;   # for whoever upgrades the scripts
      LOCKFILES)             LOCKFILES="$value" ;;
      GOVERNING_PATHS)       GOVERNING_PATHS="$value" ;;
      SCAFFOLDING_PATTERN)   SCAFFOLDING_PATTERN="$value" ;;
      LARGE_DIFF_LINES)      [ -n "$value" ] && LARGE_DIFF_LINES="$value" ;;
      *)
        echo "workflow.conf: unknown key '$key'" >&2
        exit 2 ;;
    esac
  done < "$conf"

  case "$LARGE_DIFF_LINES" in
    ''|*[!0-9]*) echo 'workflow.conf: LARGE_DIFF_LINES must be a whole number' >&2; exit 2 ;;
  esac

  check_scaffolding_pattern

  local pair
  while IFS= read -r pair; do
    [ -n "$pair" ] || continue
    case "$pair" in
      ?*:?*) : ;;
      *) echo "workflow.conf: BASE_BY_PREFIX entries are prefix:base, not '$pair'" >&2; exit 2 ;;
    esac
    if ! safe_ref "${pair%%:*}" || ! safe_ref "${pair#*:}"; then
      echo "workflow.conf: BASE_BY_PREFIX holds an invalid branch name: $pair" >&2
      exit 2
    fi
  done <<EOF
$(each_item "$BASE_BY_PREFIX")
EOF
}

# SCAFFOLDING_PATTERN is read by grep -E here and by .NET in the paired script. A pattern
# the two read differently, or one grep rejects - which would otherwise make the whole scan
# report nothing - is refused. scripts/workflow.conf states what a pattern may hold.
check_scaffolding_pattern() {
  local bare rc=0
  [ -n "$SCAFFOLDING_PATTERN" ] || return 0
  bare=$(printf '%s\n' "$SCAFFOLDING_PATTERN" | sed 's/\\[^[:alnum:]]//g')
  case "$bare" in
    *\\*|*'(?'*)
      echo 'workflow.conf: SCAFFOLDING_PATTERN holds \ before a letter or digit, or (?, which bash and PowerShell read differently' >&2
      exit 2 ;;
  esac
  grep -E -e "$SCAFFOLDING_PATTERN" >/dev/null 2>&1 <<<'' || rc=$?
  if [ "$rc" -gt 1 ]; then
    echo "workflow.conf: SCAFFOLDING_PATTERN is not a valid extended regular expression: $SCAFFOLDING_PATTERN" >&2
    exit 2
  fi
}

# Prints "prefix base" for each BASE_BY_PREFIX pair, one per line.
each_mapping() {
  local pair
  while IFS= read -r pair; do
    [ -n "$pair" ] && printf '%s %s\n' "${pair%%:*}" "${pair#*:}"
  done <<EOF
$(each_item "$BASE_BY_PREFIX")
EOF
  return 0
}

# Prints a comma-separated value one item per line, trimmed, blanks dropped.
each_item() {
  printf '%s' "$1" | tr ',' '\n' | sed 's/^ *//; s/ *$//' | grep -v '^$' || true
}

# Sourced if present. It defines project_scans, which finished_checks calls after the
# built-in scans. finish-project.sh.example carries the contract.
load_project_scans() {
  if [ -r "$SCRIPT_DIR/finish-project.sh" ]; then
    # shellcheck source=/dev/null
    . "$SCRIPT_DIR/finish-project.sh"
  fi
}

# Runs after the scans. Every name --declare gave must be one a scan asked about.
check_declarations() {
  [ -n "$DECLARE" ] || return 0
  local item found d
  while IFS= read -r item; do
    [ -n "$item" ] || continue
    found=0
    while IFS= read -r d; do
      [ "$d" = "$item" ] && found=1
    done <<EOF
$DECLARED_ASKED
EOF
    if [ "$found" -eq 0 ]; then
      echo "--declare names something no scan asked for: $item" >&2
      echo 'it can only declare what a scan stopped on this run, so that it cannot be used' >&2
      echo 'to pre-authorise anything.' >&2
      if [ -n "$DECLARED_ASKED" ]; then
        echo 'Asked for this run:' >&2
        printf '%s\n' "$DECLARED_ASKED" | sed 's/^/  /' >&2
      else
        echo 'Nothing asked for a declaration this run.' >&2
      fi
      exit 2
    fi
  done <<EOF
$DECLARED
EOF
}

# ------------------------------------------------------------ environment capabilities

# scripts/env-capabilities.sh answers "what can this session actually do", so that a
# session which cannot run gh is routed to the tool that does work there instead of being
# handed an install instruction it cannot follow. See the header of that file for why it
# probes the tool rather than trusting an environment variable.
#
# Sourced lazily: it runs `gh auth status`, which is a network call, and `-h` should not
# pay for one.
CAPS_LOADED=0

load_capabilities() {
  [ "$CAPS_LOADED" -eq 1 ] && return 0
  if [ -r "$SCRIPT_DIR/env-capabilities.sh" ]; then
    # shellcheck source=scripts/env-capabilities.sh
    . "$SCRIPT_DIR/env-capabilities.sh"
  else
    # The probe improves the message; it is never a precondition for the script. A
    # checkout missing it behaves exactly as this script did before the file existed.
    ENV_TIER='workstation-incomplete'
    ENV_LABEL='workstation without a usable gh'
    ENV_ROUTE='gh is not installed, or is installed but not authenticated.

  install     see docs/development/setting-up.md section 3.3
  then        gh auth login'
    CAP_GH=0
    if have gh && gh auth status >/dev/null 2>&1; then
      ENV_TIER='workstation'; ENV_LABEL='workstation with an authenticated gh'
      ENV_ROUTE=''; CAP_GH=1
    fi
  fi
  CAPS_LOADED=1
}

# The gh gate. Whether it stops depends on what this session can do and on which stage
# needs it: a session with no use for an install instruction is not given one.
#
# The bare run is read-only and wants gh for one line of display, so it proceeds everywhere
# and says what it could not show - a session that cannot open a pull request can still get
# the whole of sections 1 and 2, which is the part that carries the judgement.
#
# This grants nothing. --pr stops short of opening the pull request, and --merge cannot
# proceed without a route to GitHub; both name the route that exists here.
require_github_route() {
  [ "$CAP_GH" -eq 1 ] && return 0

  if [ "$STAGE" = 'report' ]; then
    fine "github        no gh here - $ENV_LABEL"
    fine 'every check below is local, so the report is complete either way'
    return 0
  fi

  # --pr without gh is worth running rather than refusing. Section 3 and the push are pure
  # git and work anywhere; what cannot run is the last command of the stage. Stopping in
  # preflight would throw away the part of this stage that is hardest to do by hand - the
  # title and the body, which are where the evidence and the Testing line live - so the
  # stage proceeds and open_pull_request hands off at the point where gh would have run.
  if [ "$STAGE" = 'pr' ]; then
    fine "github        no gh here - $ENV_LABEL"
    fine 'this stage will update from the base, push, and build the pull request, then'
    fine 'hand the pull request itself to you'
    return 0
  fi

  case "$ENV_TIER" in
    cloud-agent|no-github-remote)
      stop \
        "this stage needs a route to GitHub, and there is none in a $ENV_LABEL" \
        '' \
        "$ENV_ROUTE"
      ;;
    *)
      stop \
        'gh is not installed, or is not authenticated' \
        "$ENV_ROUTE"
      ;;
  esac
}

# --------------------------------------------------------------------------- commands

# Read-only query. Never gated by --dry-run: a rehearsal that reports fiction is worse
# than no rehearsal. Failure is the caller's to handle.
q() { "$@"; }

# $1 as one word a shell reads back unchanged: as it is where every character is plain, and
# in single quotes otherwise. Every value a message puts on a command line goes through it.
shell_quote() {
  local quoted
  case "$1" in
    ''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/=:-]*)
      # Captured, because the sed on macOS ends its last line whether or not the input did.
      quoted=$(printf '%s\n' "$1" | sed "s/'/'\\\\''/g")
      printf "'%s'" "$quoted" ;;
    *) printf '%s' "$1" ;;
  esac
}

# THE ONLY PLACE IN THIS FILE THAT RUNS SOMETHING WHICH CHANGES STATE.
# Grep for '^\s*run ' and you have every mutation site in the script. Keep it that way.
run() {
  # Quoted for display only. The real call below passes every argument as a discrete word,
  # so the quoting is never part of what git or gh receives.
  local shown='' a
  for a in "$@"; do shown="$shown $(shell_quote "$a")"; done
  shown="${shown# }"

  if [ "$DRYRUN" -eq 1 ]; then
    printf '  %s[dry-run]%s %s\n' "$DIM" "$RESET" "$shown"
    return 0
  fi
  printf '  %s+ %s%s\n' "$DIM" "$shown" "$RESET"
  local rc=0
  "$@" || rc=$?
  [ "$rc" -eq 0 ] && RAN="${RAN}${RAN:+$'\n'}$shown"
  return "$rc"
}

# Refs and SHAs are validated before they are ever handed to git. No git subcommand or
# flag is ever built from a variable anywhere in this file - variables only ever occupy
# value positions, passed as discrete arguments. There is no eval and no command built
# by string concatenation.
#
# The characters are spelled out because a range such as A-Z in a case pattern follows the
# locale's collation. No pipe into grep -q: it exits at the first match, and under pipefail
# the SIGPIPE that gives the writer reads as a refusal.
safe_ref() {
  case "$1" in
    ''|-*|*..*) return 1 ;;
    *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/-]*) return 1 ;;
  esac
  return 0
}

safe_title() {
  # PowerShell 5.1's native-argument quoting is genuinely broken for embedded quotes, so
  # the paired script validates rather than escapes. This one matches it so that the two
  # files behave identically rather than merely similarly.
  case "$1" in
    *'"'*|*$'\n'*|*$'\r'*) return 1 ;;
  esac
  [ -n "$1" ]
}

BODY_FILE=''
SQUASH_FILE=''
ERR_FILE=$(mktemp)
cleanup_temp() {
  [ -n "$BODY_FILE" ] && rm -f "$BODY_FILE"
  [ -n "$SQUASH_FILE" ] && rm -f "$SQUASH_FILE"
  rm -f "$ERR_FILE"
  return 0
}
trap cleanup_temp EXIT

# The first line gh wrote to stderr on its last call, unless it only said there is no pull
# request - which the caller reports in its own words. Anything else is the real reason,
# such as origin not being a GitHub host, and hiding it would make the stop lie.
gh_error() {
  local line
  line=$(grep -v '^[[:space:]]*$' "$ERR_FILE" 2>/dev/null | head -1 || true)
  case "$line" in
    *'no pull requests found'*|*'no open pull requests'*) line='' ;;
  esac
  printf '%s' "$line"
}

# Everything git wrote to stderr on its last call, blank lines dropped. A stop whose cause
# cannot be read from the repository quotes this instead of naming one: git's words are
# evidence, and they are never matched against, because they are translated.
git_said() {
  # Trimmed, so that the indentation git puts on a command it suggests does not land on
  # top of the stop's own. The paired script reads the same lines the same way.
  sed 's/^[[:space:]]*//; s/[[:space:]]*$//' "$ERR_FILE" 2>/dev/null \
    | grep -v '^$' | head -10 || true
}

# The fetch is the one mutating command --dry-run still performs; the header says why.
# origin is the only remote anything here reads, so origin is the only one whose failure
# stops the run. Every other remote is fetched too and a failure there is a warning: a fork
# whose upstream no longer resolves has nothing to do with this branch. Why origin failed is
# read from origin with a read-only `git ls-remote`, never from git's message. $1 is a
# phrase the headline ends with, empty everywhere but after the merge.
fetch_all() {
  local phrase="$1" fetch_said said='' name
  printf '  %s+ git fetch --prune origin%s\n' "$DIM" "$RESET"
  if ! git fetch --prune origin >/dev/null 2>"$ERR_FILE" </dev/null; then
    fetch_said=$(git_said)

    if ! git ls-remote --heads origin >/dev/null 2>"$ERR_FILE" </dev/null; then
      said=$(git_said)
      stop \
        "git fetch could not reach origin$phrase" \
        ${said:+"git said:"} ${said:+"$said"} \
        'your view of the remote is stale, so every check that reads it would be answering' \
        'from old information. Fix the connection and re-run - do not proceed on this'
    fi

    stop \
      "git fetch --prune origin failed$phrase" \
      ${fetch_said:+"git said:"} ${fetch_said:+"$fetch_said"} \
      'origin answers, so the connection is not what failed. Act on what git said, then' \
      're-run - the refs every check below reads are the ones this fetch could not update'
  fi

  while IFS= read -r name; do
    [ -n "$name" ] && [ "$name" != 'origin' ] || continue
    safe_ref "$name" || continue
    # The setting that keeps a remote out of `git fetch --all` keeps it out of this.
    [ "$(git config --type=bool --get "remote.$name.skipFetchAll" 2>/dev/null || true)" != 'true' ] || continue
    printf '  %s+ git fetch --prune %s%s\n' "$DIM" "$name" "$RESET"
    git fetch --prune "$name" >/dev/null 2>"$ERR_FILE" </dev/null && continue
    said=$(git_said)
    action "warning       git fetch could not update $name. Nothing here reads it, so the run goes on"
    if [ -n "$said" ]; then
      printf '%s\n' "$said" | while IFS= read -r line; do fine "              $line"; done
    fi
  done <<EOF
$(git remote)
EOF
}

# --------------------------------------------------------------------------- context

# git merge-tree --write-tree, which cleanup proves a branch landed with, arrived in 2.38.
GIT_NEEDS='2.38'

# Runs before repo_context, whose own commands an old enough git rejects. Only the first
# two numbers are read, so "2.39.3 (Apple Git-146)" and "2.47.1.windows.1" both parse.
check_git_version() {
  local said version major minor
  said=$(git --version 2>/dev/null || true)
  version=$(printf '%s\n' "$said" | sed -n '1s/^[^0-9]*\([0-9][0-9]*\.[0-9][0-9]*\).*/\1/p')
  [ -n "$version" ] || stop \
    "git's version could not be read" \
    ${said:+"git --version said: $said"} \
    "this script needs git $GIT_NEEDS or newer on PATH. docs/development/setting-up.md" \
    'section 3.1 has the install commands'

  major="${version%%.*}"
  minor="${version#*.}"
  if [ "$major" -lt "${GIT_NEEDS%%.*}" ] ||
     { [ "$major" -eq "${GIT_NEEDS%%.*}" ] && [ "$minor" -lt "${GIT_NEEDS#*.}" ]; }; then
    stop \
      "git $version is too old: this script needs $GIT_NEEDS or newer" \
      "git --version said: $said" \
      'cleanup proves a branch landed with git merge-tree --write-tree, which an older git' \
      'does not have. docs/development/setting-up.md section 3.1 has the install commands'
  fi
}

IN_WORKTREE=0
PRIMARY=''
WT_PATH=''
WT_LOCKED=''
ROOT=''
MY_CLAIMANT=''    # who this checkout claims as. claim.* writes it, and check_owner compares it
CLAIMANT_FILE=''
BRANCH=''
BASE=''
BASE_WHY=''
BASE_FROM='HEAD'  # the commit the base is resolved from. --cleanup sets the tip of its branch
RESOLVED_DEFAULT=''
BASE_NOTES=''     # newline separated, printed by preflight under the base line

repo_context() {
  # Every reason git refuses to read a repository here arrives as the same exit code, and
  # only git knows which one this is: a path outside a repository, and a checkout owned by
  # another user, read identically from here. So git's own line is what the stop carries.
  local said=''
  if ! git rev-parse --git-dir >/dev/null 2>"$ERR_FILE"; then
    said=$(git_said)
    stop \
      'git will not read a repository here' \
      ${said:+"git said:"} ${said:+"$said"} \
      'run the script from inside the repository you are finishing work in. Where git' \
      'names dubious ownership, the checkout belongs to another user - which a container,' \
      'a sandbox, and a network or cloud-synced path all produce - and git reads it once' \
      'the path is listed as safe, with the command it prints above'
  fi

  local gitdir commondir
  gitdir=$(git rev-parse --path-format=absolute --git-dir)
  commondir=$(git rev-parse --path-format=absolute --git-common-dir)
  if [ "$gitdir" != "$commondir" ]; then IN_WORKTREE=1; fi

  # Read here, once: cleanup leaves the worktree it is run from, and the file is that
  # worktree's own.
  CLAIMANT_FILE="$gitdir/agw-claimant"
  MY_CLAIMANT="${AGW_CLAIMANT:-}"
  if [ -z "$MY_CLAIMANT" ] && [ -r "$CLAIMANT_FILE" ]; then
    MY_CLAIMANT=$(tr -d '\r' < "$CLAIMANT_FILE")
  fi

  ROOT=$(git rev-parse --path-format=absolute --show-toplevel)

  # The primary checkout is always the first record of the porcelain output, from anywhere
  # including inside a worktree. Read paths from here and never construct them: worktree
  # directory names have no reliable relationship to branch names.
  local line path=''
  while IFS= read -r line; do
    case "$line" in
      'worktree '*)
        path="${line#worktree }"
        [ -n "$PRIMARY" ] || PRIMARY="$path"
        ;;
      'locked'*)
        if [ "$path" = "$ROOT" ]; then
          WT_LOCKED="${line#locked}"
          WT_LOCKED="${WT_LOCKED# }"
          [ -n "$WT_LOCKED" ] || WT_LOCKED='(no reason recorded)'
        fi
        ;;
    esac
  done <<EOF
$(git worktree list --porcelain)
EOF

  [ "$IN_WORKTREE" -eq 1 ] && WT_PATH="$ROOT"
  return 0
}

# Prints the worktree path holding a given branch, or nothing.
worktree_for_branch() {
  local want="refs/heads/$1" line path=''
  while IFS= read -r line; do
    case "$line" in
      'worktree '*) path="${line#worktree }" ;;
      'branch '*)   [ "${line#branch }" = "$want" ] && { printf '%s' "$path"; return 0; } ;;
    esac
  done <<EOF
$(git worktree list --porcelain)
EOF
  return 0
}

# Prints the path of the worktree whose claimant file holds $1, or nothing.
worktree_for_claimant() {
  local line path dir
  while IFS= read -r line; do
    case "$line" in 'worktree '*) path="${line#worktree }" ;; *) continue ;; esac
    dir=$(git -C "$path" rev-parse --path-format=absolute --git-dir 2>/dev/null) || continue
    [ -r "$dir/agw-claimant" ] || continue
    if [ "$(tr -d '\r' < "$dir/agw-claimant")" = "$1" ]; then printf '%s' "$path"; return 0; fi
  done <<EOF
$(git worktree list --porcelain)
EOF
  return 0
}

# Prints the lock reason for a given worktree path, or nothing.
lock_reason_for() {
  local want="$1" line path=''
  while IFS= read -r line; do
    case "$line" in
      'worktree '*) path="${line#worktree }" ;;
      'locked'*)
        if [ "$path" = "$want" ]; then
          local r="${line#locked}"
          r="${r# }"
          [ -n "$r" ] || r='(no reason recorded)'
          printf '%s' "$r"
          return 0
        fi
        ;;
    esac
  done <<EOF
$(git worktree list --porcelain)
EOF
  return 0
}

# Which branch this work merges into. Never hardcoded: workflow.conf's DEFAULT_BASE names
# the default (or origin/HEAD does), and ALT_BASES names every long-lived branch a feature
# branch may target instead. A branch whose history contains an alternate base is finished
# onto it. Where the answer is ambiguous the script refuses rather than guessing, because
# pointing a pull request at the wrong base is the one outcome the alternate-base rule
# exists to prevent. See finishing-work.md section 3 and starting-new-work.md section 4.3.
resolve_base() {
  if [ -n "$BASE_ARG" ]; then
    safe_ref "$BASE_ARG" || { echo "--base is not a valid branch name: $BASE_ARG" >&2; exit 2; }
    git rev-parse --verify -q "refs/remotes/origin/$BASE_ARG" >/dev/null 2>&1 || stop \
      "origin/$BASE_ARG does not exist" \
      "--base must name a branch that exists on the remote"
    BASE="$BASE_ARG"
    BASE_WHY='given with --base'
    return 0
  fi

  local default
  if [ -n "$DEFAULT_BASE" ]; then
    safe_ref "$DEFAULT_BASE" || { echo "workflow.conf: DEFAULT_BASE is not a valid branch name: $DEFAULT_BASE" >&2; exit 2; }
    default="$DEFAULT_BASE"
  else
    default=$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)
    default="${default#origin/}"
    [ -n "$default" ] || default='main'
  fi
  RESOLVED_DEFAULT="$default"

  # A prefix BASE_BY_PREFIX maps names its base outright - a hotfix/ branch that lands on
  # main while everything else lands on develop. Nothing in the history can say that as
  # reliably as the name the branch was given when it was claimed.
  local prefix mapped
  while read -r prefix mapped; do
    [ -n "$prefix" ] || continue
    case "$BRANCH" in
      "$prefix"/*)
        git rev-parse --verify -q "refs/remotes/origin/$mapped" >/dev/null 2>&1 || stop \
          "origin/$mapped does not exist" \
          "BASE_BY_PREFIX in scripts/workflow.conf maps $prefix/ branches to it"
        BASE="$mapped"
        BASE_WHY="the $prefix/ prefix maps to $mapped in workflow.conf"
        return 0 ;;
    esac
  done <<EOF
$(each_mapping)
EOF

  # Every alternate base that exists on the remote and has diverged from the default is a
  # candidate. One that has not diverged is indistinguishable from the default, and the
  # default is the safe reading. So is one the default contains, such as a main that
  # develop merges from: every branch off the default contains it too.
  local alt candidates='' default_sha alt_sha
  default_sha=$(git rev-parse -q --verify "refs/remotes/origin/$default" 2>/dev/null || true)
  while IFS= read -r alt; do
    [ -n "$alt" ] || continue
    safe_ref "$alt" || { echo "workflow.conf: ALT_BASES holds an invalid branch name: $alt" >&2; exit 2; }
    alt_sha=$(git rev-parse -q --verify "refs/remotes/origin/$alt" 2>/dev/null || true)
    [ -n "$alt_sha" ] || continue
    [ "$alt_sha" != "$default_sha" ] || continue
    if [ -n "$default_sha" ] && git merge-base --is-ancestor "$alt_sha" "$default_sha" 2>/dev/null; then
      BASE_NOTES="${BASE_NOTES}${BASE_NOTES:+$'\n'}ALT_BASES lists $alt, which origin/$default contains, so it is ignored: name its branches with BASE_BY_PREFIX"
      continue
    fi
    candidates="${candidates}${candidates:+$'\n'}$alt"
  done <<EOF
$(each_item "$ALT_BASES")
EOF

  if [ -z "$candidates" ]; then
    BASE="$default"
    BASE_WHY='the default branch'
    return 0
  fi

  # An alternate base in this branch's history means the branch was cut from it.
  local contained='' n_contained=0
  while IFS= read -r alt; do
    [ -n "$alt" ] || continue
    if git merge-base --is-ancestor "refs/remotes/origin/$alt" "$BASE_FROM" 2>/dev/null; then
      contained="${contained}${contained:+$'\n'}$alt"
      n_contained=$((n_contained + 1))
    fi
  done <<EOF
$candidates
EOF

  if [ "$n_contained" -eq 1 ]; then
    BASE="$contained"
    BASE_WHY="this branch contains origin/$contained, an alternate base"
    return 0
  fi

  if [ "$n_contained" -eq 0 ] && git merge-base --is-ancestor "refs/remotes/origin/$default" "$BASE_FROM" 2>/dev/null; then
    BASE="$default"
    BASE_WHY='the default branch'
    return 0
  fi

  # Either several alternate bases are in the history, or the branch is behind every tip.
  # Fall back to whichever it diverged from most recently, and refuse a tie.
  local pool best='' best_n='' n tie=0
  pool="$default"$'\n'"$candidates"
  [ "$n_contained" -gt 1 ] && pool="$contained"
  while IFS= read -r alt; do
    [ -n "$alt" ] || continue
    n=$(git rev-list --count "refs/remotes/origin/$alt..$BASE_FROM")
    if [ -z "$best_n" ] || [ "$n" -lt "$best_n" ]; then
      best="$alt"; best_n="$n"; tie=0
    elif [ "$n" -eq "$best_n" ]; then
      tie=1
    fi
  done <<EOF
$pool
EOF

  if [ "$tie" -eq 1 ]; then
    stop \
      'cannot tell which base branch this branch targets' \
      'more than one of these is equally distant from HEAD, and guessing would risk' \
      'pointing the pull request at the wrong branch:' \
      "$(printf '%s\n' "$pool" | sed 's/^/  origin\//')" \
      '' \
      'Say which, explicitly:' \
      '  ./scripts/finish.sh --base <branch> ...'
  fi

  BASE="$best"
  if [ "$best" = "$default" ]; then
    BASE_WHY='the default branch'
  else
    BASE_WHY="this branch diverged from origin/$best, an alternate base"
  fi
}

# True when $1 is a branch this script must never finish from: main, master, the
# resolved base, the configured default, or any alternate base.
is_base_branch() {
  local b
  case "$1" in main|master) return 0 ;; esac
  [ "$1" = "$BASE" ] && return 0
  [ -n "$DEFAULT_BASE" ] && [ "$1" = "$DEFAULT_BASE" ] && return 0
  while IFS= read -r b; do
    [ -n "$b" ] && [ "$1" = "$b" ] && return 0
  done <<EOF
$(long_lived_branches)
EOF
  return 1
}

# Every branch this repository treats as long-lived: the default, main and master, the
# alternate bases and the bases BASE_BY_PREFIX maps to. One per line, possibly repeated.
long_lived_branches() {
  local prefix mapped
  printf '%s\n' "$RESOLVED_DEFAULT" main master
  each_item "$ALT_BASES"
  while read -r prefix mapped; do
    [ -n "$mapped" ] && printf '%s\n' "$mapped"
  done <<EOF
$(each_mapping)
EOF
  return 0
}

# A branch cut from one long-lived branch but resolving to another would have the wrong
# base merged into it by section 3, and its pull request would land it on the wrong
# branch. The sign is a fork point with another long-lived branch that the resolved base
# does not contain: the branch carries commits of that branch which are not on the base.
check_cut_from() {
  [ "$BASE_WHY" = 'given with --base' ] && return 0
  local other fork seen=''
  while IFS= read -r other; do
    [ -n "$other" ] && [ "$other" != "$BASE" ] || continue
    case "$seen" in *" $other "*) continue ;; esac
    seen="$seen $other "
    git rev-parse --verify -q "refs/remotes/origin/$other" >/dev/null 2>&1 || continue
    fork=$(git merge-base "$BASE_FROM" "refs/remotes/origin/$other" 2>/dev/null || true)
    [ -n "$fork" ] || continue
    git merge-base --is-ancestor "$fork" "refs/remotes/origin/$BASE" 2>/dev/null && continue
    stop \
      "this branch was cut from origin/$other, but resolves to origin/$BASE" \
      "origin/$BASE is the base here ($BASE_WHY), but the branch" \
      "carries commits of origin/$other that origin/$BASE does not have. Section 3 would" \
      "merge origin/$BASE into it, and its pull request would land all of it on $BASE." \
      '' \
      "If it belongs on $other, say so:  ./scripts/finish.sh --base $(shell_quote "$other") ..." \
      "or give such branches a prefix that BASE_BY_PREFIX in scripts/workflow.conf maps to $other." \
      "If it belongs on $BASE, it was cut from the wrong branch: tell the user and wait"
  done <<EOF
$(long_lived_branches)
EOF
  return 0
}

# --------------------------------------------------------------- section 1: preflight

CLAIM_SHA=''
CLAIM_SUBJECT=''
CLAIM_BODY=''
CLAIM_AUTHOR=''
CLAIM_CLAIMANT=''
SCOPE=''
CLAIM_TOUCHES=''
COMMITS=0
GH_LOGIN=''

# Pulls one "Field: value" block out of the claim commit body, joined onto one line. It runs
# to a blank line, the next field, or a trailer such as Co-Authored-By:.
claim_field() {
  printf '%s\n' "$CLAIM_BODY" | awk -v want="$1:" '
    !inblock && index($0, want) == 1 { inblock = 1; sub(/^[^:]*:[ \t]*/, ""); buf = $0; next }
    inblock && (!NF || /^(Scope|Touches|Split|Claimant|Acknowledged):/ || /^[A-Za-z]+(-[A-Za-z]+)+: /) { exit }
    inblock                          { buf = buf " " $0 }
    END                              { if (buf != "") print buf }
  '
}

# Stops unless you created the branch whose tip is $1, any name git resolves to a commit.
# The claim commit is the first commit off the base branch, and its author is the owner;
# a branch from before the workflow has no claim commit, and its first commit is read the
# same way. Sets CLAIM_*. Preflight and cleanup both call it, so neither merges nor deletes
# a branch the other would refuse.
#
# Agents sharing one git identity all pass the author check, so where the claim commit has a
# Claimant: trailer this checkout has to be that claimant as well. A claim without one is
# judged by its author alone.
check_owner() {
  local tip="$1" me_name me_email me where=''
  me_name=$(git config user.name || true)
  me_email=$(git config user.email || true)
  me="$me_name <$me_email>"

  if [ -z "$me_name" ] || [ -z "$me_email" ]; then
    stop \
      'your git identity is not set' \
      'the claim-commit author check cannot run without it:' \
      '  git config --global user.name "Your Name"' \
      '  git config --global user.email "you@example.com"'
  fi

  CLAIM_SHA=$(git rev-list --reverse --topo-order "origin/$BASE..$tip" | sed -n '1p')
  [ -n "$CLAIM_SHA" ] || stop \
    'cannot tell who created this branch' \
    "origin/$BASE ($BASE_WHY) already contains its tip:" \
    "  $(git log -1 --format='%h %s' "$tip")" \
    'so there is no claim commit to read the owner from, and this script does not guess.' \
    'If the base is wrong, name it with --base. If you know the branch is yours, git deletes' \
    'a branch the base contains without being forced:  git branch -d <branch>'
  CLAIM_SUBJECT=$(git log -1 --format='%s' "$CLAIM_SHA")
  CLAIM_BODY=$(git log -1 --format='%B' "$CLAIM_SHA")
  CLAIM_AUTHOR=$(git log -1 --format='%an <%ae>' "$CLAIM_SHA")

  if [ "$CLAIM_AUTHOR" != "$me" ]; then
    stop \
      'you did not create this branch' \
      "the claim commit was written by $CLAIM_AUTHOR" \
      "you are $me" \
      "the claim commit is the first commit after origin/$BASE ($BASE_WHY)" \
      '' \
      "finishing someone else's work is their decision and their timing - they may know" \
      'something about it that you do not. Tell them it looks ready and wait'
  fi

  CLAIM_CLAIMANT=$(claim_field 'Claimant')
  if [ -n "$CLAIM_CLAIMANT" ] && [ "$CLAIM_CLAIMANT" != "$MY_CLAIMANT" ]; then
    where=$(worktree_for_claimant "$CLAIM_CLAIMANT")
    stop \
      'this branch was claimed from another checkout' \
      "  claimed by     $CLAIM_CLAIMANT" \
      "  this checkout  ${MY_CLAIMANT:-(no claimant)}" \
      'the git identity is the same, so another agent of yours may be working on it.' \
      ${where:+"It was claimed in this worktree, so run the script from there:"} ${where:+"  $where"} \
      '' \
      'Report it to the user and wait. Taking the branch over is their decision, once they' \
      'know nobody is working on it. It makes this checkout that claimant, and branches' \
      'claimed as the present one stop matching:' \
      '' \
      "  printf '%s\n' $(shell_quote "$CLAIM_CLAIMANT") > $(shell_quote "$CLAIMANT_FILE")"
  fi
}

preflight() {
  CUR_SECTION=1
  section 'Preflight'

  git remote get-url origin >/dev/null 2>&1 || stop \
    'there is no remote called origin' \
    'this script talks to origin by name, as the whole document does'

  BRANCH=$(git symbolic-ref -q --short HEAD) || stop \
    'HEAD is detached' \
    'you are not on a branch, so there is nothing to finish' \
    'git switch <your-branch> first'

  load_capabilities
  require_github_route

  # The fetch is the one mutating command --dry-run still performs. Every answer below,
  # the base branch included, depends on remote-tracking refs being current, and the
  # document's own rule is that a check against a stale remote is worse than no check
  # because it answers with authority.
  fetch_all ''

  resolve_base

  if is_base_branch "$BRANCH"; then
    stop \
      "you are on $BRANCH" \
      'this script finishes a feature branch. It never pushes to a base branch, and' \
      'section 5 of the document is explicit that there is no situation where pushing' \
      'straight to a base branch is the answer'
  fi

  if [ -n "$(git status --porcelain)" ]; then
    stop \
      'the working tree is not clean' \
      'uncommitted work exists in exactly one place, so this script will not stash it,' \
      'sweep it into a commit, or switch branches over it. Decide what those changes are' \
      'for, then re-run:' \
      '' \
      "$(git -c core.quotePath=false status --porcelain | head -10 | sed 's/^/  /')"
  fi

  git rev-parse --verify -q "refs/remotes/origin/$BASE" >/dev/null 2>&1 || stop \
    "origin/$BASE does not exist" \
    'name the base branch with DEFAULT_BASE in scripts/workflow.conf'

  check_cut_from

  COMMITS=$(git rev-list --count "origin/$BASE..HEAD")
  if [ "$COMMITS" -eq 0 ]; then
    stop \
      "this branch has no commits that origin/$BASE does not already have" \
      'there is nothing here to finish'
  fi

  check_owner HEAD

  SCOPE="$SCOPE_ARG"
  if [ -z "$SCOPE" ]; then
    SCOPE=$(claim_field 'Scope')
  fi
  CLAIM_TOUCHES=$(claim_field 'Touches')

  case "$CLAIM_SUBJECT" in
    claim:*) : ;;
    *)
      if [ -z "$SCOPE" ]; then
        stop \
          'the first commit on this branch is not a claim commit' \
          "its subject is: $CLAIM_SUBJECT" \
          'starting-new-work.md section 4.4 says the first commit off the base branch' \
          'declares the scope, and this script reads it to write the pull request body.' \
          'Either that step was skipped, or the base branch resolved wrongly.' \
          '' \
          'If the branch is genuinely fine, supply the scope directly:' \
          '  ./scripts/finish.sh --scope "what this branch does"'
      fi
      ;;
  esac

  # Only reachable without gh on the bare run, which require_github_route lets through.
  # Left empty rather than guessed: merge_pull_request compares it against the pull
  # request's author to enforce "never merge a pull request you did not open", and a
  # fabricated login would defeat that check rather than degrade it.
  if [ "$CAP_GH" -eq 1 ]; then
    local gh_said
    # Judged by exit code and by what came back, so that a gh which fails quietly is
    # caught with the one that says why.
    GH_LOGIN=$(gh api user --jq .login 2>"$ERR_FILE") || GH_LOGIN=''
    if [ -z "$GH_LOGIN" ]; then
      gh_said=$(gh_error)
      stop \
        'gh could not read your GitHub login' \
        ${gh_said:+"gh said: $gh_said"} \
        'it is the gh session that failed here, not your identity: the token may be missing' \
        'the read:user scope, an SSO authorisation may have lapsed, or GitHub may have' \
        'answered with an error. Check the session, and log in again if it asks you to:' \
        '' \
        '  gh auth status' \
        '  gh auth login' \
        '' \
        'docs/development/setting-up.md section 3.3 has the prompts and the answers. The' \
        "merge stage compares this login against the pull request's author to enforce" \
        '"never merge a pull request you did not open", so it is never guessed'
    fi
  fi

  fine "branch        $BRANCH"
  fine "base          origin/$BASE  ($BASE_WHY)"
  if [ -n "$BASE_NOTES" ]; then
    printf '%s\n' "$BASE_NOTES" | while IFS= read -r line; do action "note          $line"; done
  fi
  fine "commits       $COMMITS ahead of origin/$BASE"
  fine "claim         $CLAIM_SUBJECT"
  fine "author        $CLAIM_AUTHOR"
  [ -n "$CLAIM_CLAIMANT" ] && fine "claimant      $CLAIM_CLAIMANT"
  [ -n "$GH_LOGIN" ] && fine "github        $GH_LOGIN"
  if [ "$IN_WORKTREE" -eq 1 ]; then
    fine "worktree      $WT_PATH"
    fine "primary       $PRIMARY"
  fi
}

# ------------------------------------------------------- section 2: is it finished?

HAS_CI=0
HAS_BUILD=''

# Prints the paths `git diff --name-only` names for the arguments given, one per line. Asked
# for with -z, because git otherwise puts quotes round a path holding a byte outside ASCII,
# and "caf\303\251.key" ends in a quote rather than in .key: every pattern misses it.
diff_paths() {
  git diff --name-only -z "$@" | tr '\0' '\n'
}

# Emits one line per added line in the diff, as "path:lineno<TAB>content".
added_lines() {
  # git ends the path of a file whose name holds a space with a tab.
  git -c core.quotePath=false diff "origin/$BASE...HEAD" -U0 | awk '
    /^\+\+\+ / { f = $0; sub(/^\+\+\+ b\//, "", f); sub(/\t$/, "", f); next }
    /^@@ /     { if (match($0, /\+[0-9]+/)) { ln = substr($0, RSTART + 1, RLENGTH - 1) + 0 } next }
    /^\+/      { print f ":" ln "\t" substr($0, 2); ln++ }
  '
}

# Prints "path:lineno" for every added line whose content matches the extended regular
# expression $1, in diff order. $2 is 'i' for a case-insensitive match and empty otherwise.
#
# The path is not part of the match. added_lines emits "path:lineno<TAB>content", so a
# pattern handed the whole line matches the path too, and a repository with a directory
# named home/ or Users/ has every added line under it reported as scaffolding. The
# PowerShell twin matches the content field, and this is the same rule.
#
# The match stays in grep rather than moving into awk: these patterns use interval
# expressions such as {36}, and the awk that ships with macOS does not support them, so an
# awk secret scan matches nothing there and says so no more loudly than an empty diff.
match_added_content() {
  local re="$1" fold="$2" lines nums
  lines=$(added_lines)
  [ -n "$lines" ] || return 0

  # grep -n numbers the content stream, which holds one line per added line, so the number
  # it prints is the index back into $lines.
  if [ "$fold" = 'i' ]; then
    nums=$(printf '%s\n' "$lines" | cut -f2- | grep -inE "$re" || true)
  else
    nums=$(printf '%s\n' "$lines" | cut -f2- | grep -nE "$re" || true)
  fi
  nums=$(printf '%s\n' "$nums" | cut -d: -f1 | grep -v '^$' || true)
  [ -n "$nums" ] || return 0

  # The numbers, a blank line, then the lines they count. The numbers are input rather than
  # an awk -v variable: the awk that ships with macOS refuses a value holding a newline.
  printf '%s\n\n%s\n' "$nums" "$lines" | awk '
    !body && $0 == "" { body = 1; next }
    !body             { want[$0 + 0] = 1; next }
    (++n in want)     { i = index($0, "\t"); print (i ? substr($0, 1, i - 1) : $0) }
  '
}

# True when $1 is one of workflow.conf's LOCKFILES, by file name anywhere in the tree.
is_lockfile() {
  local lf
  while IFS= read -r lf; do
    [ -n "$lf" ] || continue
    case "$1" in
      "$lf"|*/"$lf") return 0 ;;
    esac
  done <<EOF
$(each_item "$LOCKFILES")
EOF
  return 1
}

# True when $1 matches one of workflow.conf's GOVERNING_PATHS, which are glob patterns
# from the repository root. An unquoted variable in a case pattern is matched as a glob,
# and in a case pattern `*` also matches `/`, so `.github/*` covers the whole tree.
is_governing_path() {
  local gp
  while IFS= read -r gp; do
    [ -n "$gp" ] || continue
    # shellcheck disable=SC2254
    case "$1" in
      $gp) return 0 ;;
    esac
  done <<EOF
$(each_item "$GOVERNING_PATHS")
EOF
  return 1
}

# True when $1 is a name credentials are kept under, and when it is one an editor or an
# operating system writes. In any case: a file called ID_RSA or prod.PEM holds what id_rsa
# and prod.pem do. The names workflow.conf lists are the project's own and match exactly.
is_credential_path() {
  local rc=1
  shopt -s nocasematch
  case "$1" in
    .env|.env.*|*/.env|*/.env.*|*.pem|*.key|id_rsa*|*/id_rsa*|*.p12|*.pfx) rc=0 ;;
  esac
  shopt -u nocasematch
  return "$rc"
}

is_editor_path() {
  local rc=1
  shopt -s nocasematch
  case "$1" in
    .vscode/*|.idea/*|*.swp|.DS_Store|*/.DS_Store|Thumbs.db|*/Thumbs.db) rc=0 ;;
  esac
  shopt -u nocasematch
  return "$rc"
}

scan_paths() {
  local added changed path attr
  added=$(diff_paths --diff-filter=A "origin/$BASE...HEAD")
  changed=$(diff_paths "origin/$BASE...HEAD")

  while IFS= read -r path; do
    [ -n "$path" ] || continue
    if is_credential_path "$path"; then
      finding 'credentials' "$path - credentials do not belong in the repository"
      add_flagged "$path"
    elif is_editor_path "$path"; then
      finding 'editor or OS' "$path - personal config, not a project change"
      add_flagged "$path"
    elif is_lockfile "$path"; then
      finding 'lockfile' "$path - a new dependency is a review question, not housekeeping"
      add_flagged "$path"
    elif is_governing_path "$path"; then
      finding 'repo-governing' "$path - changes the rules everyone else works under"
      add_flagged "$path"
    fi
  done <<EOF
$changed
EOF

  # Binary additions, read from the repository's own .gitattributes rather than a
  # hardcoded extension list that would drift away from it. The `binary` attribute is
  # shorthand for -diff -merge -text, and the -merge half is what makes these files a
  # human decision under section 3.
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    attr=$(git check-attr binary -- "$path" 2>/dev/null || true)
    case "$attr" in
      *": binary: set")
        finding 'binary file' "$path - marked unmergeable by .gitattributes; single-writer file"
        add_flagged "$path" ;;
    esac
  done <<EOF
$added
EOF

  local shortstat total
  shortstat=$(git diff --shortstat "origin/$BASE...HEAD" || true)
  # `|| true`: an empty diff gives grep nothing to match, and under pipefail that would
  # end the run silently.
  total=$(printf '%s' "$shortstat" | grep -oE '[0-9]+ insertion|[0-9]+ deletion' | grep -oE '[0-9]+' | awk '{s+=$1} END {print s+0}' || true)
  if [ "${total:-0}" -gt "$LARGE_DIFF_LINES" ]; then
    finding 'large diff' "$total changed lines - large diffs hide things"
  fi
}

scan_scaffolding() {
  local re hits
  # Language-neutral leftovers first, then the common per-language ones. A project adds
  # its own with SCAFFOLDING_PATTERN in workflow.conf rather than by editing this line.
  re='TODO:? ?remove|FIXME|XXX|HACK|debugger;|\.only\(|console\.log\(|C:\\\\|/Users/|/home/'
  re="$re"'|dbg!\(|println!\(|eprintln!\(|todo!\(|unimplemented!\(|#\[ignore\]'
  re="$re"'|breakpoint\(\)|pdb\.set_trace|binding\.pry|byebug'
  [ -n "$SCAFFOLDING_PATTERN" ] && re="$re|$SCAFFOLDING_PATTERN"
  # The shipped scripts quote these patterns in their own text, so adopting or updating
  # them would otherwise report the workflow's own files as leftovers.
  hits=$(match_added_content "$re" '' \
    | grep -vE '^scripts/((finish|setup|env-capabilities)\.(sh|ps1)|finish-project\.(sh|ps1)\.example):' \
    || true)
  if [ -n "$hits" ]; then
    local n
    n=$(printf '%s\n' "$hits" | wc -l | tr -d ' ')
    finding 'debug scaffolding' "$n added line(s) look like leftovers:"
    printf '%s\n' "$hits" | sed -n '1,12p' | while IFS= read -r h; do plain "  $h"; done
  fi
}

# Prints "path:lineno" for every added line that assigns a literal credential to a name
# holding secret, token, password or api_key: a quoted value of 16 characters or more with
# a letter and a digit among them. The files whose syntax leaves a value unquoted are the
# only ones where an unquoted value counts; anywhere else it is an identifier or a call.
#
# Every assignment on a line is tried, and the value alone is tested. The length is counted
# rather than written as {16,}, which the awk that ships with macOS does not support.
match_literal_secrets() {
  added_lines | awk '
    BEGIN {
      ws = "[ \t\r\f\v]*"
      name = "(secret|token|passwd|password|api[_-]?key)[a-z0-9_]*[\"\047]?" ws "[:=]" ws
    }
    function is_literal(s, unquoted,   at, rest, quoted, v) {
      while (match(s, name)) {
        at = RSTART
        rest = substr(s, RSTART + RLENGTH)
        quoted = (rest ~ /^["\047]/)
        if (quoted) rest = substr(rest, 2)
        if ((quoted || unquoted) && match(rest, /^[a-z0-9_+\/=.-]+/)) {
          v = substr(rest, 1, RLENGTH)
          if (length(v) >= 16 && v ~ /[0-9]/ && v ~ /[a-z]/ &&
              (!quoted || substr(rest, RLENGTH + 1, 1) ~ /["\047]/)) return 1
        }
        s = substr(s, at + 1)
      }
      return 0
    }
    {
      i = index($0, "\t")
      where = substr($0, 1, i - 1)
      file = tolower(where)
      sub(/:[0-9]+$/, "", file)
      sub(/^.*\//, "", file)
      if (is_literal(tolower(substr($0, i + 1)), file ~ /^\.env|\.(ini|properties|cfg)$/)) print where
    }
  '
}

# The matched text is never printed, by the finding or by the stop. A script that echoes a
# credential into a terminal log, a CI log or an agent transcript has made the problem worse.
scan_secrets() {
  local vendor key hits literals n h
  # A vendor prefix with enough of a token after it, or a private key header, is
  # unambiguous: the line is a stop whatever else it says, and no flag clears it. The
  # trailing length is what keeps npm_config_registry, or a prefix named in prose, out.
  vendor='ghp_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{22,}|gh[ousr]_[A-Za-z0-9]{36}|AKIA[0-9A-Z]{16}|-----BEGIN [A-Z ]*PRIVATE KEY-----|xox[baprs]-[A-Za-z0-9-]{20,}|AIza[0-9A-Za-z_-]{35}'
  key='sk-(ant|proj)-[A-Za-z0-9_-]{32,}|[sr]k_live_[A-Za-z0-9]{24,}|glpat-[A-Za-z0-9_-]{20,}|npm_[A-Za-z0-9]{36}|xoxe-[A-Za-z0-9-]{20,}'
  vendor="$vendor|(^|[^A-Za-z0-9])($key)"

  # In the C locale: both patterns are ASCII, and a line holding bytes that are not valid
  # in the locale's encoding is otherwise one grep calls binary and does not number.
  hits=$(export LC_ALL=C; match_added_content "$vendor" 'i')

  # A literal is a claim about a value, and one that can be wrong: a fixture, a public
  # identifier. It is a finding --acknowledge clears, by path and line.
  literals=$(export LC_ALL=C; match_literal_secrets)
  if [ -n "$hits" ] && [ -n "$literals" ]; then
    literals=$(printf '%s\n' "$literals" | grep -vxF -e "$hits" || true)
  fi
  if [ -n "$literals" ]; then
    n=$(printf '%s\n' "$literals" | wc -l | tr -d ' ')
    finding 'possible secret' "$n added line(s) assign what reads as a literal credential, text not shown:"
    while IFS= read -r h; do
      plain "  secret:$h"
      add_flagged "secret:$h"
    done <<EOF
$literals
EOF
  fi

  if [ -n "$hits" ]; then
    stop \
      'an added line looks like a credential' \
      'the matched text is deliberately not shown - printing it would spread it further.' \
      'Look at these lines yourself:' \
      '' \
      "$(printf '%s\n' "$hits" | sed -n '1,20s/^/  /p')" \
      '' \
      'Remove the credential, and rotate it if it was ever pushed: a pushed credential is' \
      'spent, whatever happens to the branch. A commit that removes it leaves it in the' \
      "branch's history, and this workflow never force-pushes, so ask the user how to get it" \
      'out of there. No flag clears this stop'
  fi
}

probe_build_system() {
  local f
  HAS_BUILD=''
  for f in Cargo.toml package.json pyproject.toml go.mod pom.xml Makefile; do
    [ -e "$ROOT/$f" ] && HAS_BUILD="${HAS_BUILD}${HAS_BUILD:+, }$f"
  done
  # The project's own check command counts when it is a file in the repository, as the
  # default ./scripts/check.sh is: a repository with one has something to run.
  f="${CHECK_COMMAND%% *}"
  f="${f#./}"
  case "$f" in
    ''|/*|*..*) : ;;
    *) [ -f "$ROOT/$f" ] && HAS_BUILD="${HAS_BUILD}${HAS_BUILD:+, }$f" ;;
  esac
  [ -d "$ROOT/.github/workflows" ] && HAS_CI=1
  return 0
}

# Where the branch stands against origin: how far behind its base it is, what
# `git merge-tree` predicts a merge would conflict in, and which commits exist only here.
# Findings, never stops, and only on the bare run: --pr merges the base in and pushes. The
# prediction writes its result to the object store and touches no ref, index or file.
scan_branch_state() {
  local behind out rc=0 files unpushed
  behind=$(git rev-list --count "HEAD..origin/$BASE")
  if [ "$behind" -gt 0 ]; then
    # 0 is a clean merge and 1 is a conflict. Anything else is no answer at all, which is
    # what histories with nothing in common give.
    out=$(git merge-tree --write-tree --name-only --no-messages -z HEAD "origin/$BASE" 2>"$ERR_FILE" | tr '\0' '\n') || rc=$?
    case "$rc" in
      0) finding 'behind the base' "$behind behind origin/$BASE; merge-tree predicts no conflicts" ;;
      1)
        # The first line is the tree. Every line after it is a conflicted path.
        files=$(printf '%s\n' "$out" | sed 1d | grep -v '^$' | paste -sd, - | sed 's/,/, /g' || true)
        finding 'behind the base' \
          "$behind behind origin/$BASE; merge-tree predicts conflicts in: ${files:-(git names no file)}" ;;
      *)
        finding 'behind the base' \
          "$behind behind origin/$BASE; git merge-tree could not say whether it conflicts"
        git_said | sed -n '1,3p' | while IFS= read -r line; do fine "                   $line"; done ;;
    esac
  fi

  if git rev-parse --verify -q "refs/remotes/origin/$BRANCH" >/dev/null 2>&1; then
    unpushed=$(git rev-list --count "refs/remotes/origin/$BRANCH..HEAD")
    [ "$unpushed" -eq 0 ] || \
      finding 'not pushed' "$unpushed local commit(s) not on origin/$BRANCH"
  elif [ "$(remote_branch_state "$BRANCH")" = 'gone' ]; then
    finding 'not pushed' "origin has no branch $BRANCH, so its $COMMITS commit(s) are only here"
  else
    finding 'not pushed' "origin/$BRANCH is not fetched here, so what is not pushed is unknown"
  fi
}

finished_checks() {
  CUR_SECTION=2
  local found=''

  section 'Evidence for you to judge - not a verdict'

  plain 'Claim:'
  printf '%s\n' "$CLAIM_BODY" | sed 's/^/    /'
  echo ''

  plain 'Files actually changed:'
  git -c core.quotePath=false diff --stat "origin/$BASE...HEAD" | sed 's/^/    /'
  echo ''

  # Claim Touches versus reality, both directions. The difference between the two is
  # often the most informative thing about a branch.
  if [ -n "$CLAIM_TOUCHES" ]; then
    fine "claimed to touch: $CLAIM_TOUCHES"
  else
    finding 'no Touches' 'the claim commit has no Touches: field to compare against'
  fi

  [ "$STAGE" != 'report' ] || scan_branch_state
  scan_paths
  scan_scaffolding
  scan_secrets
  if command -v project_scans >/dev/null 2>&1; then
    project_scans
  fi
  check_declarations
  # The title is built here rather than at section 4, so that a branch name it cannot use
  # is a finding in the bare report, while there is still time to pass --title.
  build_title
  probe_build_system

  if [ -z "$HAS_BUILD" ] && [ "$HAS_CI" -eq 0 ]; then
    fine 'checks        no build system and no CI on this branch - there is nothing to run'
  else
    found="$HAS_BUILD"
    [ "$HAS_CI" -eq 1 ] && found="${found}${found:+, }.github/workflows"
    fine "checks        found ${found:-none}${found:+ }- this script did not run them, and does not claim to"
    if [ "$HAS_CI" -eq 1 ]; then
      fine '              CI runs them on the pull request, and --merge refuses to land on a failing one'
    fi
  fi

  echo ''
  if [ "$FINDINGS" -eq 0 ]; then
    good 'No findings. That is not an approval - read the diff above.'
  else
    printf '  %s%s finding(s). None of this is an approval.%s\n' "$YELLOW" "$FINDINGS" "$RESET"
  fi
}

# The acknowledgement gate. Not an override: it can only name what this run flagged,
# it has to be re-supplied every run because the flagged set is recomputed from the
# actual diff, and what was acknowledged is written into the pull request body where a
# human reviewer sees it. Scaffolding findings deliberately do not gate - gating on them
# would train people to acknowledge reflexively, which is how a gate stops working.
ACK_OK=''
check_acknowledgements() {
  local acked='' item found f
  if [ -n "$ACK" ]; then
    while IFS= read -r item; do
      [ -n "$item" ] || continue
      found=0
      while IFS= read -r f; do
        [ "$f" = "$item" ] && found=1
      done <<EOF
$FLAGGED
EOF
      if [ "$found" -eq 0 ]; then
        echo "--acknowledge names a path this run did not flag: $item" >&2
        echo "it can only acknowledge findings that actually appeared, so that it cannot be" >&2
        if [ -n "$FLAGGED" ]; then
          echo "used to pre-authorise anything. Flagged this run:" >&2
          printf '%s\n' "$FLAGGED" | sed 's/^/  /' >&2
        else
          echo "used to pre-authorise anything. Nothing was flagged this run." >&2
        fi
        exit 2
      fi
      acked="${acked}${acked:+$'\n'}$item"
    done <<EOF
$(printf '%s' "$ACK" | tr ',' '\n' | sed 's/^ *//; s/ *$//')
EOF
  fi

  local unacked=''
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case $'\n'"$acked"$'\n'"$unacked"$'\n' in
      *$'\n'"$f"$'\n'*) : ;;
      *) unacked="${unacked}${unacked:+$'\n'}$f" ;;
    esac
  done <<EOF
$FLAGGED
EOF

  if [ -n "$unacked" ]; then
    stop \
      'some changed files need a decision before this opens a pull request' \
      'these were flagged above:' \
      '' \
      "$(printf '%s\n' "$unacked" | sed 's/^/  /')" \
      '' \
      'Name each one you have looked at and mean to include, comma-separated, on the same' \
      '--pr run:' \
      '' \
      '  --acknowledge "<path,...>"' \
      '' \
      'What you acknowledge goes into the pull request body, where a reviewer sees it'
  fi

  ACK_OK=$(printf '%s\n' "$acked" | paste -sd, - | sed 's/,/, /g')
}

# --------------------------------------------------- section 3: bring up to date

# Whether a merge is in progress. Git sets MERGE_HEAD for the duration of one and removes
# it when the merge ends, whichever way it ends, so the ref is the whole answer. Read from
# the ref, never from git's message, which is translated.
merge_in_progress() {
  git rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1
}

update_from_base() {
  CUR_SECTION=3
  section "Bringing the branch up to date with origin/$BASE"

  # Section 3 opens with `git fetch origin`; preflight already did a wider fetch seconds
  # ago, so repeating it would only add a second way to fail.
  if run git merge "origin/$BASE"; then
    # Do not claim a clean merge that was never attempted. A dry run that reports
    # success it did not earn is worse than no dry run at all.
    if [ "$DRYRUN" -eq 1 ]; then
      fine 'not attempted (dry run) - whether this merges cleanly is still unknown'
    else
      good 'merged cleanly'
    fi
    return 0
  fi

  # Capture the conflict before aborting - afterwards there is nothing left to report. The
  # exit code alone does not say a merge conflicted: a hook that refuses it, histories with
  # nothing in common, a merge driver and local changes the merge would overwrite all fail
  # with no file conflicted. This list is what tells the two apart.
  local conflicted path attr who abort_rc=0 recovery
  conflicted=$(diff_paths --diff-filter=U || true)

  if [ -n "$conflicted" ]; then
    echo '' >&2
    printf '%sConflicts:%s\n' "$RED" "$RESET" >&2
    while IFS= read -r path; do
      [ -n "$path" ] || continue
      attr=$(git check-attr binary -- "$path" 2>/dev/null || true)
      who=$(git log -1 --format='%an' "origin/$BASE" -- "$path" 2>/dev/null || true)
      case "$attr" in
        *": binary: set")
          printf '  %-50s binary - these do not merge, one side wins\n' "$path" >&2 ;;
        *)
          printf '  %-50s other side last written by %s\n' "$path" "${who:-unknown}" >&2 ;;
      esac
    done <<EOF
$conflicted
EOF
  fi

  run git merge --abort || abort_rc=$?

  # What the abort left behind is read from the repository, not assumed from having asked
  # for it. An abort can fail - on Windows a process holding one of the files open is
  # enough - and a branch called untouched while a merge is still in progress is a branch
  # walked away from in that state.
  if merge_in_progress; then
    recovery=$(printf '%s\n' \
      'git merge --abort did not end the merge: MERGE_HEAD is still set, so the merge is' \
      'still in progress and the working tree holds part of it. Nothing here touches it' \
      'further. Read what is in the tree, then end the merge yourself:' \
      '  git status' \
      '  git merge --abort')
  elif [ "$abort_rc" -ne 0 ]; then
    recovery=$(printf '%s\n' \
      'git merge --abort failed, and no merge is in progress: what the working tree holds' \
      'is what git left in it. Read that before anything else:' \
      '  git status')
  else
    recovery='the merge has been aborted, so the branch is exactly as it was.'
  fi

  if [ -z "$conflicted" ]; then
    stop \
      'the merge failed without conflicting' \
      "$recovery" \
      '' \
      'No file is conflicted, so there is nothing here to resolve. What refused the merge is' \
      'in git'"'"'s own output above this stop - a hook, histories with nothing in common, a' \
      'merge driver, or local changes the merge would overwrite. This script does not read' \
      'that message for you: it is translated, and a guess at the cause sends you after the' \
      'wrong one.' \
      '' \
      'Act on what git said, following section 3, then run this stage again'
  fi

  stop \
    'the merge conflicts' \
    "$recovery" \
    '' \
    'This script does not resolve conflicts, including in files you wrote. A conflict is a' \
    'question about intent, and resolving one by picking whichever side looks more complete' \
    'is how half a feature disappears without a single error message.' \
    '' \
    'Resolve it yourself following section 3, or talk to whoever wrote the other side'
}

# ------------------------------------------------------ section 4: open the pull request

PR_NUMBER=''
PR_URL=''
PR_TITLE=''
PR_IS_DRAFT=''

# The branch-name prefix, from workflow.conf's BRANCH_TYPES. Empty when none matches.
pr_type() {
  local t
  while IFS= read -r t; do
    [ -n "$t" ] || continue
    case "$BRANCH" in
      "$t"/*) printf '%s' "$t"; return 0 ;;
    esac
  done <<EOF
$(each_item "$BRANCH_TYPES")
$(each_mapping | cut -d' ' -f1)
EOF
  printf ''
}

build_title() {
  if [ -n "$TITLE_ARG" ]; then
    safe_title "$TITLE_ARG" || { echo '--title must not contain a double quote or a newline' >&2; exit 2; }
    PR_TITLE="$TITLE_ARG"
    return 0
  fi
  local type outcome
  type=$(pr_type)
  outcome="${CLAIM_SUBJECT#claim:}"
  outcome="${outcome#"${outcome%%[! ]*}"}"
  if [ -z "$type" ]; then
    finding 'branch name' "$BRANCH does not start with a type from workflow.conf ($BRANCH_TYPES)"
    fine "                   the title will be \"$outcome\" - pass --title to choose it"
    PR_TITLE="$outcome"
  else
    PR_TITLE="$type: $outcome"
  fi
  safe_title "$PR_TITLE" || stop \
    'the claim commit subject cannot be used as a pull request title' \
    'it contains a double quote or a newline. Pass one with --title'
}

# Writes a "Label: value" block, wrapped at 88 columns, with continuations lined up under
# the value. The wrap is words, never characters: a word longer than the width takes a line
# of its own rather than being cut in half, because the long words here are paths and URLs
# and half of one is not a path. A line carries no trailing blank. The paired script wraps
# the same text into the same lines, so the two write the same pull request body.
field() {
  local label="$1" text="$2"
  [ -n "$text" ] || return 0
  printf '%s\n' "$text" | awk -v l="$label" -v w=88 '
    function emit(s) { printf "%-10s%s\n", (done ? "" : l), s; done = 1 }
    {
      out = ""
      for (i = 1; i <= NF; i++) {
        if (out == "")                                  out = $i
        else if (length(out) + 1 + length($i) <= w)     out = out " " $i
        else                                          { emit(out); out = $i }
      }
      if (out != "") emit(out)
    }
  '
}

build_pr_body() {
  local touches shortstat plus minus notes
  touches=$(diff_paths "origin/$BASE...HEAD" | paste -sd, - | sed 's/,/, /g' || true)
  shortstat=$(git diff --shortstat "origin/$BASE...HEAD" || true)
  plus=$(printf '%s' "$shortstat" | grep -oE '[0-9]+ insertion' | grep -oE '[0-9]+' || echo 0)
  minus=$(printf '%s' "$shortstat" | grep -oE '[0-9]+ deletion' | grep -oE '[0-9]+' || echo 0)

  notes="$NOTES"
  [ -n "$ACK_OK" ] && notes="${notes}${notes:+$'\n'}Reviewed and intended: $ACK_OK"
  [ -n "$DECLARED_USED" ] && notes="${notes}${notes:+$'\n'}Declared with --declare: $DECLARED_USED"
  [ -n "$NOTES_EXTRA" ] && notes="${notes}${notes:+$'\n'}$NOTES_EXTRA"
  if [ -z "$HAS_BUILD" ] && [ "$HAS_CI" -eq 0 ]; then
    notes="${notes}${notes:+$'\n'}No build system or CI on this branch - nothing to run locally."
  fi

  BODY_FILE=$(mktemp)
  {
    field 'Scope:'   "$SCOPE"
    field 'Touches:' "${touches:+$touches }(+${plus:-0} -${minus:-0})"
    field 'Testing:' "$TESTING"
    local line first=1
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      if [ "$first" -eq 1 ]; then field 'Notes:' "$line"; first=0; else field '' "$line"; fi
    done <<EOF
$notes
EOF
  } > "$BODY_FILE"
}

# Reads the pull request this branch already has into PR_NUMBER and PR_URL, and leaves both
# empty when there is none. Stops on one this run may not touch: opened by someone else, or
# no longer open. Called before the branch is updated and pushed, so that such a stop
# changes nothing, and again where the answer is acted on.
read_existing_pr() {
  local existing='' state author stage_section="$CUR_SECTION"
  PR_NUMBER=''
  PR_URL=''
  PR_IS_DRAFT=''
  [ "$CAP_GH" -eq 1 ] || return 0
  existing=$(gh pr view "$BRANCH" --json number,state,url,isDraft,author \
    --jq '[.number,.state,.url,(.isDraft|tostring),.author.login]|@tsv' 2>/dev/null) || existing=''
  [ -n "$existing" ] || return 0
  CUR_SECTION=4
  IFS=$'\t' read -r PR_NUMBER state PR_URL PR_IS_DRAFT author <<EOF
$existing
EOF

  [ "$state" != 'MERGED' ] || stop \
    'a pull request already exists for this branch and its state is MERGED' \
    "$PR_URL" \
    'the work landed, so what is left is the cleanup:' \
    "  ./scripts/finish.sh --cleanup --branch $(shell_quote "$BRANCH")"

  [ "$state" = 'OPEN' ] || stop \
    "a pull request already exists for this branch and its state is $state" \
    "$PR_URL" \
    'this script will not reopen it'

  [ "$author" = "$GH_LOGIN" ] || stop \
    "pull request #$PR_NUMBER was opened by ${author:-an unknown author}, not by you ($GH_LOGIN)" \
    "$PR_URL" \
    'this stage would push to its branch and rewrite its body. Never change a pull request' \
    'you did not open: tell its author what you have, and wait'
  CUR_SECTION="$stage_section"
}

open_pull_request() {
  CUR_SECTION=4
  section 'Opening the pull request'

  read_existing_pr
  if [ -n "$PR_NUMBER" ]; then
    # Refresh the body rather than leaving it as it was. Touches and the diff counts
    # are computed from the branch, so after another commit the old body is quietly
    # wrong - and a stale Touches line is exactly what section 4 says the body exists
    # to get right.
    [ -n "$PR_TITLE" ] || build_title
    build_pr_body
    run gh pr edit "$PR_NUMBER" --body-file "$BODY_FILE" || stop \
      "gh pr edit failed for pull request #$PR_NUMBER"
    # run() returns success under --dry-run without running anything, so this reports
    # the push and the refresh only where they happened.
    if [ "$DRYRUN" -eq 1 ]; then
      fine "pull request #$PR_NUMBER is already open - not updated (dry run)"
      fine 'a real run pushes the branch and refreshes its body'
    else
      good "pull request #$PR_NUMBER already open - pushed the update and refreshed its body"
    fi
    # claim.* opens a draft with the claim, and this stage is where its work is finished.
    # read_existing_pr has just checked that the pull request is yours.
    if [ "$PR_IS_DRAFT" = 'true' ] && [ "$DRAFT" -eq 0 ]; then
      run gh pr ready "$PR_NUMBER" || stop \
        "gh pr ready failed for pull request #$PR_NUMBER" \
        'the branch is pushed and the body is refreshed, and the pull request is still a draft,' \
        'which --merge refuses. Act on what gh printed above, then re-run this stage'
      [ "$DRYRUN" -eq 1 ] || good "pull request #$PR_NUMBER is no longer a draft"
    fi
    plain "$PR_URL"
    return 0
  fi

  [ -n "$PR_TITLE" ] || build_title
  build_pr_body

  plain "title  $PR_TITLE"
  echo ''
  sed 's/^/    /' "$BODY_FILE"
  echo ''

  # The hand-off. Everything section 4 needs has been computed and the branch is pushed;
  # only the call that opens the pull request cannot be made from here. Print exactly what
  # to open it with, then exit 3 - "not yet", the same code retry_later uses, so a caller
  # can tell an unfinished stage from a refused one.
  if [ "$CAP_GH" -ne 1 ]; then
    section 'Opening it from here'
    if [ "$DRYRUN" -eq 1 ]; then
      plain 'Dry run: nothing was pushed, so there is nothing to open yet. Re-run without'
      plain '--dry-run first. What that would print is:'
    elif [ "$ENV_TIER" = 'cloud-agent' ]; then
      plain 'The branch is pushed and the body above is what the pull request needs. gh'
      plain "is not usable in this $ENV_LABEL, so open it with the GitHub tools your agent"
      plain 'has, with these values:'
    else
      plain 'The branch is pushed and the body above is what the pull request needs. gh'
      plain 'cannot open it from here, so open it by hand with these values:'
    fi
    echo ''
    plain "    base   $BASE"
    plain "    head   $BRANCH"
    plain "    title  $PR_TITLE"
    plain "    body   the block printed above, verbatim"
    [ "$DRAFT" -eq 1 ] && plain '    draft  true'
    echo ''
    if [ "$ENV_TIER" = 'cloud-agent' ]; then
      plain 'Then merge it with --merge from a workstation, or from here with the same tools'
      plain 'and the squash method -'
    else
      plain 'Then merge it with --merge once gh works here, or squash-merge it by hand and'
      plain "retire the branch with --cleanup --branch $(shell_quote "$BRANCH") -"
    fi
    plain 'after reading the checks. finishing-work.md section 9 binds either way: never'
    plain 'merge with checks failing, and never merge a pull request you did not open.'
    echo ''
    exit 3
  fi

  if [ "$DRAFT" -eq 1 ]; then
    run gh pr create --base "$BASE" --title "$PR_TITLE" --body-file "$BODY_FILE" --draft || stop 'gh pr create failed'
  else
    run gh pr create --base "$BASE" --title "$PR_TITLE" --body-file "$BODY_FILE" || stop 'gh pr create failed'
  fi

  if [ "$DRYRUN" -eq 1 ]; then
    PR_NUMBER='(none - dry run)'
    return 0
  fi

  # The pull request is open by here, so a read that fails is a stop that says so, never a
  # silent end to the run.
  local opened='' gh_said
  opened=$(gh pr view "$BRANCH" --json number,url --jq '[.number,.url]|@tsv' 2>"$ERR_FILE") || opened=''
  IFS=$'\t' read -r PR_NUMBER PR_URL <<EOF
$opened
EOF
  if [ -z "$PR_NUMBER" ] || [ -z "$PR_URL" ]; then
    gh_said=$(gh_error)
    stop \
      'opened the pull request but could not read it back' \
      ${gh_said:+"gh said: $gh_said"} \
      'gh pr create succeeded, so do not open another. Read it once gh answers, and check its' \
      'title and body before you merge it:' \
      "  gh pr view $(shell_quote "$BRANCH")"
  fi
  good "opened #$PR_NUMBER"
  plain "$PR_URL"
}

# --------------------------------------------------------------- section 5: merge it

CHECK_LINE=''

# Check state never comes from `gh pr checks`. That command exits 1 when a repository has
# no checks at all, which is indistinguishable from "checks failed" - and with no CI in
# this repository yet, no checks is the normal case. statusCheckRollup gives an empty
# array instead, which is a third state that can be told apart from the other two.
resolve_check_state() {
  local total pending failing failing_names
  total=$(gh pr view "$PR_NUMBER" --json statusCheckRollup --jq '.statusCheckRollup | length' || true)
  if [ -z "$total" ]; then
    stop \
      'could not read the check status for this pull request' \
      'this script does not merge on an answer it failed to obtain'
  fi
  pending=$(gh pr view "$PR_NUMBER" --json statusCheckRollup --jq '
    [ .statusCheckRollup[]
      | select(.status == "QUEUED" or .status == "IN_PROGRESS" or .status == "WAITING"
               or .status == "PENDING" or .state == "PENDING") ] | length')
  failing=$(gh pr view "$PR_NUMBER" --json statusCheckRollup --jq '
    [ .statusCheckRollup[]
      | select(.conclusion == "FAILURE" or .conclusion == "TIMED_OUT" or .conclusion == "CANCELLED"
               or .conclusion == "ACTION_REQUIRED" or .conclusion == "STARTUP_FAILURE"
               or .state == "FAILURE" or .state == "ERROR") ] | length')

  if [ "$total" -eq 0 ]; then
    if [ "$HAS_CI" -eq 1 ]; then
      stop \
        'this repository has workflows but the pull request has no check runs' \
        'workflows are configured and produced nothing. That is broken CI, not a green' \
        'branch, and merging on it would mean merging unverified'
    fi
    CHECK_LINE='none configured on this repository - nothing was verified'
    fine "checks        $CHECK_LINE"
    return 0
  fi

  if [ "$failing" -gt 0 ]; then
    failing_names=$(gh pr view "$PR_NUMBER" --json statusCheckRollup --jq '
      .statusCheckRollup[]
      | select(.conclusion == "FAILURE" or .conclusion == "TIMED_OUT" or .conclusion == "CANCELLED"
               or .conclusion == "ACTION_REQUIRED" or .conclusion == "STARTUP_FAILURE"
               or .state == "FAILURE" or .state == "ERROR")
      | (.name // .context // "unnamed")')
    stop \
      "$failing of $total checks are failing" \
      "$(printf '%s\n' "$failing_names" | sed 's/^/  /')" \
      '' \
      'Fix it on the branch and push. Never merge red'
  fi

  if [ "$pending" -gt 0 ]; then
    retry_later \
      "$pending of $total checks are still running" \
      'nothing has been changed. Re-run --merge when they finish'
  fi

  CHECK_LINE="$total check(s) passed"
  good "checks        $CHECK_LINE"
}

SQUASH_SHA=''
MERGED_HEAD=''    # the branch commit a merged pull request squashed, when gh named one

merge_pull_request() {
  CUR_SECTION=5
  section 'Merging'

  # One call, one line back, tab separated. gh embeds its own jq, so nothing extra needs
  # to be installed and no JSON is parsed by hand here. read folds an empty field into the
  # next one, so a pull request nobody has to review reads as NONE.
  local json
  json=$(gh pr view "$BRANCH" \
    --json number,state,isDraft,author,baseRefName,headRefOid,mergeable,mergeStateStatus,reviewDecision,url,title \
    --jq '[.number, .state, (.isDraft|tostring), .author.login, .baseRefName, .headRefOid,
           .mergeable, .mergeStateStatus, (.reviewDecision | if . == null or . == "" then "NONE" else . end),
           .url, .title] | @tsv' 2>"$ERR_FILE" || true)
  if [ -z "$json" ]; then
    local gh_said
    gh_said=$(gh_error)
    [ -z "$gh_said" ] || stop \
      'gh could not read the pull request for this branch' \
      "gh said: $gh_said"
    stop \
      'there is no pull request for this branch' \
      'open one first:  ./scripts/finish.sh --pr --testing "..."'
  fi

  local state isdraft author baseref headoid mergeable mergestate review
  IFS=$'\t' read -r PR_NUMBER state isdraft author baseref headoid mergeable mergestate review PR_URL PR_TITLE <<EOF
$json
EOF

  [ "$state" = 'OPEN' ] || stop \
    "pull request #$PR_NUMBER is $state, not OPEN" "$PR_URL"

  [ "$isdraft" != 'true' ] || stop \
    "pull request #$PR_NUMBER is a draft" \
    'a draft says the work is visible but not landable. Mark it ready first:' \
    "  gh pr ready $PR_NUMBER"

  [ "$author" = "$GH_LOGIN" ] || stop \
    "pull request #$PR_NUMBER was opened by $author, not by you ($GH_LOGIN)" \
    'never merge or close a pull request you did not open. Tell them it looks ready'

  [ "$baseref" = "$BASE" ] || stop \
    "pull request #$PR_NUMBER targets $baseref, but this branch resolves to $BASE" \
    'merging it would put this work on the wrong branch. If the pull request is right and' \
    "the resolution is wrong, re-run with --base $(shell_quote "$baseref")"

  local head_local
  head_local=$(git rev-parse HEAD)
  [ "$headoid" = "$head_local" ] || stop \
    'the pull request head is not what you have locally' \
    "  pull request  $headoid" \
    "  your HEAD     $head_local" \
    'either you have commits you did not push, or someone pushed to the branch. Either way' \
    'this script would be merging code it never looked at'

  [ "$mergeable" != 'CONFLICTING' ] || stop \
    "GitHub reports pull request #$PR_NUMBER has conflicts" \
    'bring the branch up to date first:  ./scripts/finish.sh --pr --testing "..."' \
    'do not resolve conflicts in the GitHub web editor'

  # A required check that is running or failing blocks the merge too, and is the cause worth
  # naming first: a running one is "not yet", and nothing below is. Everything BLOCKED that
  # gets past it ends in one of the stops here.
  [ "$mergestate" != 'BLOCKED' ] || resolve_check_state

  case "$mergestate/$review" in
    BEHIND/*)
      retry_later \
        "pull request #$PR_NUMBER is behind $BASE" \
        'bring it up to date and push, then re-run:' \
        '  ./scripts/finish.sh --pr --testing "..."' ;;
    BLOCKED/REVIEW_REQUIRED)
      stop \
        "pull request #$PR_NUMBER is waiting for an approving review" \
        "$PR_URL" \
        'GitHub blocks the merge until a reviewer approves it. Ask for the review and wait,' \
        'then re-run --merge' ;;
    BLOCKED/CHANGES_REQUESTED)
      stop \
        "a reviewer asked for changes on pull request #$PR_NUMBER" \
        "$PR_URL" \
        'GitHub blocks the merge until they approve it. Make the changes on the branch, push' \
        'them with --pr, and ask the reviewer to look again' ;;
    DIRTY/*)
      stop \
        "GitHub reports the merge state as $mergestate" \
        "$PR_URL" \
        'bring the branch up to date with --pr, and look at the pull request before merging' ;;
    BLOCKED/*)
      stop \
        "GitHub reports the merge state as $mergestate" \
        "$PR_URL" \
        'no check that has reported is failing or running, and no review is what it names.' \
        'The pull request page says which rule is not satisfied. Look at it before merging' ;;
  esac

  # The title is GitHub's to hold and anyone's to edit, so it is checked here as --title is
  # at section 4, before it becomes the squash subject.
  safe_title "$PR_TITLE" || stop \
    "the title of pull request #$PR_NUMBER cannot be used as the squash subject" \
    'it is empty, or contains a double quote or a newline. Change it, then re-run:' \
    "  gh pr edit $PR_NUMBER --title \"<type>: <outcome>\""

  fine "pull request  #$PR_NUMBER  $PR_TITLE"
  fine "head          $headoid"
  resolve_check_state

  # Left alone, gh concatenates every commit message on the branch into the squash body,
  # claim commit included, which reads badly and buries the point. The (#N) suffix is
  # GitHub's own default and every existing squash on main carries it - passing --subject
  # removes it unless it is put back here.
  local subject
  subject="$PR_TITLE (#$PR_NUMBER)"
  SQUASH_FILE=$(mktemp)
  field 'Scope:' "$SCOPE" > "$SQUASH_FILE"

  echo ''
  plain "squash subject  $subject"
  sed 's/^/    /' "$SQUASH_FILE"
  echo ''

  # --match-head-commit closes the window between reading the diff and merging it. Without
  # it, a push landing in that window would be merged unseen.
  run gh pr merge "$PR_NUMBER" --squash --subject "$subject" --body-file "$SQUASH_FILE" \
      --match-head-commit "$headoid" </dev/null || stop \
    "gh pr merge failed for pull request #$PR_NUMBER" \
    'nothing was deleted. If it reports a head-commit mismatch, someone pushed to the' \
    'branch while this was running - re-run the bare script and read the diff again'

  if [ "$DRYRUN" -eq 1 ]; then
    fine 'dry run - stopping before the confirmation and cleanup that depend on a real merge'
    return 0
  fi

  # gh exits 0 as well where the base has a merge queue, or auto-merge took the request: the
  # pull request is then only waiting to merge. So its state is read back, and nothing here
  # says it merged on less. This read is never allowed to end the run by itself: an abort
  # would take the "Already done in this run" list with it. A gh that failed and a gh that
  # answered nothing are two different causes, and each is read rather than assumed.
  local after merged='' gh_said rc=0
  after=$(gh pr view "$PR_NUMBER" --json state,mergeCommit \
    --jq '[.state, (.mergeCommit.oid // "")] | @tsv' 2>"$ERR_FILE") || rc=$?
  gh_said=$(gh_error)
  IFS=$'\t' read -r after merged <<EOF
$after
EOF
  # What finishes the job is the same cleanup run whichever way this ends, and it proves for
  # itself what landed.
  local cleanup
  cleanup="  ./scripts/finish.sh --cleanup --branch $(shell_quote "$BRANCH") --base $(shell_quote "$BASE")"

  if [ "$rc" -ne 0 ]; then
    stop \
      "gh could not read pull request #$PR_NUMBER back after the merge command" \
      ${gh_said:+"gh said: $gh_said"} \
      'the merge command was accepted, and whether the pull request has merged is not known.' \
      'Nothing has been deleted. Look at it, and once it has merged, finish:' \
      "  $PR_URL" \
      "$cleanup"
  fi

  [ "$after" != 'OPEN' ] || retry_later \
    "pull request #$PR_NUMBER was accepted for merging, and has not merged" \
    "$PR_URL" \
    'GitHub merges it when its merge queue or auto-merge gets to it. Nothing was deleted.' \
    'Once it lands, finish:' \
    "$cleanup"

  [ "$after" = 'MERGED' ] || stop \
    "pull request #$PR_NUMBER is ${after:-in no state gh named} after the merge command, not MERGED" \
    "$PR_URL" \
    'nothing was deleted. Look at it before doing anything else'

  SQUASH_SHA="$merged"
  [ -n "$SQUASH_SHA" ] || stop \
    'the pull request merged but GitHub did not report a merge commit' \
    'gh answered, and the answer held no merge commit. Nothing has been deleted. Confirm the' \
    'squashed commit is on the log, then finish:' \
    '' \
    '  git fetch --prune origin' \
    "  git log --oneline -5 $(shell_quote "origin/$BASE")" \
    "$cleanup"

  fetch_all ' after the merge'
  confirm_on_base "$SQUASH_SHA"
  MERGED_HEAD="$headoid"
}

# ------------------------------------------------------------ section 6: clean up

# Stops unless the squashed commit $1 is on origin/$BASE. It says that commit is there and
# nothing about any branch: every commit already on the base passes. confirm_landed is the
# proof cleanup rests on.
confirm_on_base() {
  local sha="$1"
  # `git merge-base --is-ancestor` exits non-zero both for "not an ancestor" and for a name
  # that resolves to nothing, so whether the commit exists is settled first. A --sha with a
  # character missing otherwise reads as a merge that did not land.
  git rev-parse --verify -q "$sha^{commit}" >/dev/null 2>&1 || stop \
    "no commit in this repository is named $sha" \
    'nothing has been deleted, and nothing will be. A name that resolves to no commit says' \
    'nothing about whether the work landed: a truncated or mistyped --sha reads exactly' \
    'like this, and so does a commit this repository has never held. Read the SHA off the' \
    'log and re-run:' \
    '' \
    "  git log --oneline -5 $(shell_quote "origin/$BASE")"

  git merge-base --is-ancestor "$sha" "origin/$BASE" 2>/dev/null || stop \
    "the squashed commit is not on origin/$BASE" \
    "  commit  $sha" \
    'nothing has been deleted, and nothing will be. Section 9 is explicit that no branch' \
    'is deleted until the log has confirmed the work landed. Look at the repository before' \
    'doing anything else'

  good "confirmed $(git rev-parse --short "$sha") is on origin/$BASE"
  git log --oneline -3 "origin/$BASE" | sed 's/^/    /'
}

LOCAL_TIP=''      # what refs/heads/<branch> names here, empty when there is no local branch
REMOTE_TIP=''     # what the branch is on origin, empty when origin does not have it
UNLANDED_FROM=''  # the newest commit whose successors undo work the base holds

# Prints what refs/heads/$1 names on origin, or nothing when origin does not have it. Fails
# when origin cannot be read, leaving git's words in $ERR_FILE. ls-remote matches a name by
# its last components, so other/feat/x answers for feat/x: the full ref is asked for, and
# compared.
remote_tip() {
  local out
  out=$(git ls-remote origin "refs/heads/$1" 2>"$ERR_FILE") || return 1
  printf '%s\n' "$out" | awk -v ref="refs/heads/$1" '$2 == ref { print $1 }'
}

# Reads both tips of a branch, origin's from origin itself. An origin that cannot be read
# is a stop: unknown is not gone.
read_tips() {
  local branch="$1" said
  LOCAL_TIP=$(git rev-parse --verify -q "refs/heads/$branch^{commit}" 2>/dev/null || true)
  if ! REMOTE_TIP=$(remote_tip "$branch"); then
    said=$(git_said)
    stop \
      "origin could not be read to say whether it still has $branch" \
      ${said:+"git said:"} ${said:+"$said"} \
      'the remote branch may hold commits nobody here has seen, so nothing is deleted on a' \
      'guess. Fix the connection and re-run'
  fi
  if [ -n "$REMOTE_TIP" ] && ! git cat-file -e "$REMOTE_TIP^{commit}" 2>/dev/null; then
    stop \
      "origin/$branch holds a commit this checkout does not have" \
      "  commit  $REMOTE_TIP" \
      'someone pushed it after the fetch above, or this clone does not fetch that branch.' \
      'Fetch it, then re-run:' \
      '' \
      "  git fetch origin $(shell_quote "$branch")"
  fi
}

# Prints the tree that merging $2 into $1 gives, and fails where they conflict. Every
# merge driver this repository configures, and the built-in union one, is replaced by one
# that conflicts: a driver that keeps one side answers "nothing would change" for work
# that never landed.
merged_tree() {
  local ours="$1" theirs="$2" driver out
  set --
  while IFS= read -r driver; do
    [ -n "$driver" ] || continue
    set -- "$@" -c "$driver=false"
  done <<EOF
merge.union.driver
$(git config --name-only --get-regexp '^merge\..*\.driver$' || true)
EOF
  out=$(git "$@" merge-tree --write-tree "$ours" "$theirs" 2>/dev/null) || return 1
  printf '%s' "${out%%$'\n'*}"
}

# True when merging $1 into origin/$BASE would change nothing. A squash gives the work a
# new SHA, so the content is what is compared.
content_on_base() {
  local tree
  tree=$(merged_tree "origin/$BASE" "$1") || return 1
  [ "$tree" = "$(git rev-parse "origin/$BASE^{tree}")" ]
}

# True when no commit on $1 takes back work origin/$BASE holds. content_on_base alone
# misses that: against the fork point, a line changed and then changed back reads as never
# touched. So the branch's own steps are replayed onto the base from each of its commits.
nothing_undone() {
  local tip="$1" want fork steps c ours tree
  want=$(git rev-parse "origin/$BASE^{tree}")
  fork=$(git merge-base "origin/$BASE" "$tip") || return 1
  steps=$(git rev-list --topo-order --ancestry-path "$fork..$tip") || return 1
  while IFS= read -r c; do
    [ -n "$c" ] && [ "$c" != "$tip" ] || continue
    # A commit holding the base's files with $c as its only parent makes $c the fork point.
    ours=$(git commit-tree "$want" -p "$c" -m 'finish: probe' 2>/dev/null) || return 1
    tree=$(merged_tree "$ours" "$tip") || tree=''
    if [ "$tree" != "$want" ]; then UNLANDED_FROM="$c"; return 1; fi
  done <<EOF
$steps
EOF
}

# True when the pull request gh named merged commit $1, as its head or on the way to it.
in_merged_head() {
  [ -n "$MERGED_HEAD" ] && git merge-base --is-ancestor "$1" "$MERGED_HEAD" 2>/dev/null
}

# Prints the commits on $1 that are not proven to have landed, newest first: those after
# the commit the pull request merged, or else after the newest one whose content landed.
unlanded_commits() {
  local tip="$1" from="$UNLANDED_FROM" c total
  if [ -z "$from" ] && [ -n "$MERGED_HEAD" ] && [ "$MERGED_HEAD" != "$tip" ] &&
     git merge-base --is-ancestor "$MERGED_HEAD" "$tip" 2>/dev/null; then
    from="$MERGED_HEAD"
  fi
  if [ -z "$from" ]; then
    while IFS= read -r c; do
      [ -n "$c" ] && [ "$c" != "$tip" ] || continue
      if content_on_base "$c"; then from="$c"; break; fi
    done <<EOF
$(git rev-list --first-parent "origin/$BASE..$tip")
EOF
  fi
  git log -20 --format='  %h %s' "$tip" --not "origin/$BASE" ${from:+"$from"}
  total=$(git rev-list --count "$tip" --not "origin/$BASE" ${from:+"$from"})
  [ "$total" -le 20 ] || printf '  and %s more\n' "$((total - 20))"
}

# Stops unless the content of commit $1 is on origin/$BASE. $2 names the branch for people.
confirm_tip_landed() {
  local tip="$1" name="$2"
  UNLANDED_FROM=''
  if content_on_base "$tip"; then
    # A commit the pull request merged landed as it stands, so only one it did not merge
    # can have undone anything since.
    if in_merged_head "$tip" || nothing_undone "$tip"; then return 0; fi
  fi
  stop \
    "$name holds work that is not proven to be on origin/$BASE" \
    'these commits are not proven to have landed:' \
    "$(unlanded_commits "$tip")" \
    '' \
    "Applying them to origin/$BASE would change it or conflict, so deleting the branch could" \
    'destroy them. New work lands through its own pull request.' \
    '' \
    "This also fires when origin/$BASE has edited the same lines since the work landed: the" \
    'two read alike from here. Have someone look at what the branch still changes:' \
    '' \
    "  git diff $(shell_quote "origin/$BASE...$(git rev-parse --short "$tip")")" \
    '' \
    'Once they have, and the work is there, delete the branch by hand'
}

# Everything that must hold before cleanup deletes a branch: both tips can be read, every
# tip is yours, and the content of every tip is on the base. It changes nothing, and
# nothing is changed before it.
confirm_landed() {
  local branch="$1"
  read_tips "$branch"
  [ -n "$LOCAL_TIP$REMOTE_TIP" ] || stop \
    "there is no branch called $branch, here or on origin" \
    'there is nothing to clean up. Check the name:  git branch --all'

  [ -z "$LOCAL_TIP" ] || check_owner "$LOCAL_TIP"
  [ -z "$REMOTE_TIP" ] || [ "$REMOTE_TIP" = "$LOCAL_TIP" ] || check_owner "$REMOTE_TIP"

  # Every commit on it is empty, so the content checks below would pass with nothing to
  # check: this is a claim whose work has not started.
  if [ -z "$(git log --format= --name-only ${LOCAL_TIP:+"$LOCAL_TIP"} ${REMOTE_TIP:+"$REMOTE_TIP"} --not "origin/$BASE")" ] &&
     ! in_merged_head "${LOCAL_TIP:-$REMOTE_TIP}"; then
    stop \
      "$branch holds a claim and no work" \
      'none of its commits changes a file, so nothing on it can be shown to have landed.' \
      'If the claim is abandoned, delete the branch by hand'
  fi

  [ -z "$LOCAL_TIP" ] || confirm_tip_landed "$LOCAL_TIP" "the local branch $branch"
  [ -z "$REMOTE_TIP" ] || [ "$REMOTE_TIP" = "$LOCAL_TIP" ] ||
    confirm_tip_landed "$REMOTE_TIP" "origin/$branch"
  good "confirmed the content of $branch is on origin/$BASE"
}

# Stops when the local or remote tip, whichever $2 names, is not the commit confirm_landed
# proved. A tip that has gone holds nothing to lose.
confirm_unmoved() {
  local branch="$1" which="$2" was="$LOCAL_TIP" now
  local proven="$LOCAL_TIP"
  if [ "$which" = 'local' ]; then
    now=$(git -C "$PRIMARY" rev-parse --verify -q "refs/heads/$branch^{commit}" 2>/dev/null || true)
  else
    was="$REMOTE_TIP"
    read_tips "$branch"
    now="$REMOTE_TIP"
    # read_tips reads the local tip again too, and what it finds there is not proven.
    LOCAL_TIP="$proven"
  fi
  [ -z "$now" ] || [ "$now" = "$was" ] || stop \
    "the $which branch $branch moved while this was running" \
    "  proven to have landed  ${was:-(no branch)}" \
    "  there                  $now" \
    'it was not deleted. Re-run --cleanup, which reads the new commits'
}

SIMULATED_SWITCH=0

# Every step below names what the repository holds after it, which is what the Cleanup
# line of section 7 is assembled from. run() returns success under --dry-run without
# running the command, so each note that sits on that success says what a real run does
# instead of reporting a deletion that did not happen.

remove_worktree_for() {
  local branch="$1" wt lock
  wt=$(worktree_for_branch "$branch")
  [ -n "$wt" ] || return 0
  # After a real switch the primary checkout no longer has the branch, so this is only
  # reached under --dry-run, and the primary checkout is never a worktree to remove.
  [ "$SIMULATED_SWITCH" -eq 1 ] && [ "$wt" = "$PRIMARY" ] && return 0

  lock=$(lock_reason_for "$wt")
  if [ -n "$lock" ]; then
    printf '  %sworktree not removed - it is locked:%s %s\n' "$YELLOW" "$RESET" "$lock"
    plain "  $wt"
    plain '  a lock means something else owns this worktree'"'"'s lifecycle. If that is a Claude Code'
    plain '  session, leave it through the session rather than from here. Otherwise:'
    plain "    git -C $(shell_quote "$PRIMARY") worktree unlock $(shell_quote "$wt")"
    plain "    git -C $(shell_quote "$PRIMARY") worktree remove $(shell_quote "$wt")"
    add_cleanup 'worktree left in place (locked)'
    return 1
  fi

  # A worktree cannot remove itself while it is any process's current directory - Windows
  # refuses to delete it, and what you get is the half-removed tree section 6 warns about.
  # Moving out first is the whole fix.
  if [ "$wt" = "$ROOT" ]; then
    cd "$PRIMARY"
    fine "moved out of the worktree first (now in $PRIMARY)"
  fi

  if run git -C "$PRIMARY" worktree remove "$wt"; then
    if [ "$DRYRUN" -eq 1 ]; then
      add_cleanup 'worktree would be removed'
    else
      add_cleanup 'worktree removed'
    fi
    return 0
  fi

  # Which failure this was is read from what is on disk, never from git's message, which
  # is translated. Do not test it with `git status` in the worktree either: once the .git
  # file is gone, a worktree inside the repository reports the primary checkout's status.
  [ -e "$wt" ] || { add_cleanup 'worktree removed'; return 0; }

  # Its .git file is still there, so the checkout is intact and still registered.
  if [ -e "$wt/.git" ]; then
    # Never --force. On a partially removed tree that is exactly how the mess gets worse.
    printf '  %sworktree could not be removed%s\n' "$YELLOW" "$RESET"
    plain "  $wt"
    plain '  git refuses when a worktree has modified or untracked files in it. Look, then:'
    plain "    git -C $(shell_quote "$PRIMARY") worktree remove $(shell_quote "$wt")"
    plain '  do not add --force without looking - it deletes whatever is in there'
    add_cleanup 'worktree not removed'
    return 1
  fi

  # No .git file: git emptied the checkout and deregistered it, then could not delete the
  # directory itself. A process holding a directory open is what does that on Windows.
  printf '  %sworktree emptied, but its directory is still there%s\n' "$YELLOW" "$RESET"
  plain "  $wt"
  plain '  the checkout is gone and git no longer lists it. What is left is a directory that'
  plain '  something held open - on Windows, any process sitting in it, including the shell'
  plain '  this ran from. Leave that directory, look at what is in it, then delete it:'
  plain "    rmdir $(shell_quote "$wt")"
  plain '  git worktree remove does not apply to it any more: it is not a worktree'
  add_cleanup 'worktree emptied, directory left behind'
  return 1
}

update_local_base() {
  local x dirty
  x=$(git -C "$PRIMARY" symbolic-ref -q --short HEAD 2>/dev/null || echo '(detached)')
  [ "$SIMULATED_SWITCH" -eq 1 ] && x="$BASE"
  dirty=$(git -C "$PRIMARY" status --porcelain 2>/dev/null || true)

  if [ "$x" = "$BASE" ]; then
    if [ -n "$dirty" ]; then
      fine "$BASE not updated - the primary checkout has uncommitted changes"
      add_cleanup "$BASE not updated (uncommitted changes there)"
      return 0
    fi
    # --ff-only can only fast-forward, so it cannot invent a merge commit or lose anything.
    # This is the document's `git pull --ff-only` minus the second fetch, which already
    # happened seconds ago.
    if run git -C "$PRIMARY" merge --ff-only "origin/$BASE"; then
      if [ "$DRYRUN" -eq 1 ]; then
        fine "not attempted (dry run) - whether $BASE fast-forwards is still unknown"
        add_cleanup "$BASE would be brought up to date"
      else
        add_cleanup "$BASE up to date"
      fi
    elif git -C "$PRIMARY" merge-base --is-ancestor HEAD "origin/$BASE" 2>/dev/null; then
      # Drift is a claim the history answers: local $BASE is on origin/$BASE's history or
      # it is not. A fast-forward that fails with it still there failed on the working
      # tree, and git has said so in the line above this one.
      fine "$BASE could not be fast-forwarded, and it has not drifted: local $BASE is still"
      fine "on origin/$BASE's history, so the reason is in git's message above - a file the"
      fine 'merge could not write is the usual one. Left alone deliberately'
      add_cleanup "$BASE not updated (the fast-forward failed, $BASE has not drifted)"
    else
      fine "$BASE could not be fast-forwarded - it has drifted. Left alone deliberately"
      add_cleanup "$BASE not updated (local $BASE has drifted)"
    fi
    return 0
  fi

  # Never switch the primary checkout away from whatever someone else left it on.
  fine "$BASE not updated - the primary checkout is on $x"
  fine "per finishing-work.md section 6 that costs nothing: nothing depends on local $BASE"
  add_cleanup "$BASE not updated (primary checkout is on $x)"
}

# What origin says about a branch: present, gone, or unknown. A failed read is not a
# retired claim, so it is never reported as gone. Read-only, so --dry-run does not gate it.
remote_branch_state() {
  local tip
  if ! tip=$(remote_tip "$1"); then printf 'unknown'
  elif [ -n "$tip" ]; then printf 'present'
  else printf 'gone'
  fi
}

# Whether the local branch exists: present or gone. Read from the ref, never from git's
# message, which is translated.
local_branch_state() {
  if git -C "$PRIMARY" show-ref --verify --quiet "refs/heads/$1"; then
    printf 'present'
  else
    printf 'gone'
  fi
}

delete_local_branch() {
  local branch="$1"
  # Read the ref first, as delete_remote_branch reads origin first. On the --cleanup
  # recovery path the branch may already be gone, and -D at a ref that is not there fails
  # with "branch not found" - a failure for a step that needs nothing done to it.
  if [ "$(local_branch_state "$branch")" = 'gone' ]; then
    fine "local branch $branch already gone"
    add_cleanup 'local branch already gone'
  # After a squash merge `git branch -d` refuses with "not fully merged", because the work
  # landed as a new commit with a new SHA and git cannot match them up. -D is correct here
  # and only because confirm_landed already proved the work is on the base branch.
  elif run git -C "$PRIMARY" branch -D "$branch"; then
    if [ "$DRYRUN" -eq 1 ]; then
      add_cleanup 'local branch would be deleted'
    else
      add_cleanup 'local branch deleted'
    fi
  # -D failed. What that means is read from the ref: it is gone when something else
  # removed it alongside this run, and present when git refused - it is checked out in a
  # worktree this run did not remove.
  elif [ "$(local_branch_state "$branch")" = 'gone' ]; then
    fine "local branch $branch already gone"
    add_cleanup 'local branch already gone'
  else
    fine "local branch $branch was not deleted"
    add_cleanup 'local branch not deleted'
  fi
  run git -C "$PRIMARY" worktree prune || true
}

# The remote branch is the claim that starting-new-work.md section 2 reads, so deleting
# it is what retires the claim. Only ever called after confirm_landed.
#
# Origin is read before anything is said about it, and read again after a delete that
# failed, so that every note below is what origin answers rather than what this run
# expected: whether this session may delete a branch is learned by asking, not assumed.
delete_remote_branch() {
  local branch="$1" state
  state=$(remote_branch_state "$branch")

  if [ "$state" = 'gone' ]; then
    fine 'remote branch already gone'
    add_cleanup 'remote branch already gone'
    return 0
  fi

  if run git push origin --delete "$branch"; then
    if [ "$DRYRUN" -eq 1 ]; then
      add_cleanup 'remote branch would be deleted'
    else
      add_cleanup 'remote branch deleted'
    fi
    return 0
  fi

  # With "Automatically delete head branches" enabled on the repository GitHub retires the
  # branch itself, and it can do so between the read above and this push - which then
  # fails at a ref that is already gone.
  case "$(remote_branch_state "$branch")" in
    gone)
      fine 'remote branch already gone - the delete found nothing left to delete'
      add_cleanup 'remote branch already gone'
      ;;
    present)
      fine "remote branch $branch could not be deleted - it still reads as a claim"
      add_cleanup 'remote branch NOT deleted'
      ;;
    *)
      fine "remote branch $branch could not be deleted, and origin could not be read to say"
      fine 'whether it is still there. Read it before reporting the claim retired:'
      fine "  git ls-remote origin $(shell_quote "refs/heads/$branch")"
      add_cleanup 'remote branch not deleted (origin unreadable)'
      ;;
  esac
}

do_cleanup() {
  CUR_SECTION=6
  local branch="$BRANCH" on_branch=0

  section 'Confirming the work landed'
  confirm_landed "$branch"

  [ "$(git -C "$PRIMARY" symbolic-ref -q --short HEAD 2>/dev/null || true)" = "$branch" ] && on_branch=1

  if [ "$on_branch" -eq 1 ]; then
    if [ -n "$(git -C "$PRIMARY" status --porcelain 2>/dev/null || true)" ]; then
      stop \
        "the primary checkout is on $branch and has uncommitted changes" \
        'the branch cannot be deleted while it is checked out, and this script will not' \
        'stash or discard anything to make that possible. Decide what those changes are for'
    fi
  fi

  section 'Cleaning up'
  if [ "$on_branch" -eq 1 ]; then
    run git -C "$PRIMARY" switch "$BASE" || stop "could not switch the primary checkout to $BASE"
    # A dry run printed the switch without making it. Plan the rest as the real run will
    # find things after it, rather than planning to remove the primary checkout.
    [ "$DRYRUN" -eq 1 ] && SIMULATED_SWITCH=1
  fi

  confirm_unmoved "$branch" remote
  delete_remote_branch "$branch"
  remove_worktree_for "$branch" || true
  update_local_base
  confirm_unmoved "$branch" local
  delete_local_branch "$branch"
}

# -------------------------------------------------------------- section 7: report

report_block() {
  local touches shortstat plus minus count
  touches=$(diff_paths "$SQUASH_SHA~1...$SQUASH_SHA" 2>/dev/null | head -8 | paste -sd, - | sed 's/,/, /g' || true)
  count=$(diff_paths "$SQUASH_SHA~1...$SQUASH_SHA" 2>/dev/null | wc -l | tr -d ' ' || echo 0)
  [ "${count:-0}" -gt 8 ] && touches="$touches (+$((count - 8)) more)"
  shortstat=$(git diff --shortstat "$SQUASH_SHA~1...$SQUASH_SHA" 2>/dev/null || true)
  plus=$(printf '%s' "$shortstat" | grep -oE '[0-9]+ insertion' | grep -oE '[0-9]+' || echo 0)
  minus=$(printf '%s' "$shortstat" | grep -oE '[0-9]+ deletion' | grep -oE '[0-9]+' || echo 0)

  section 'Done'
  printf 'Merged:  %s -> %s\n' "$BRANCH" "$BASE"
  printf 'PR:      #%s (squashed, %s commits -> 1)\n' "$PR_NUMBER" "$COMMITS"
  printf 'Files:   %s (+%s -%s)\n' "$touches" "${plus:-0}" "${minus:-0}"
  printf 'Checks:  %s\n' "$CHECK_LINE"
  printf 'Cleanup: %s\n' "$CLEANUP_NOTES"
  echo ''
  [ -n "$PR_URL" ] && printf '%s\n\n' "$PR_URL"
  return 0
}

# --------------------------------------------------------------------------- main

# Everything lives in functions and main runs on the last line, so bash has read and
# parsed the whole file before any of it executes. That matters: this script can delete
# the worktree it is running from, and bash otherwise reads a script incrementally as it
# goes. Do not "tidy" this by moving work to the top level.
main() {
  load_config
  load_project_scans
  DECLARED=$(each_item "$DECLARE")

  printf '\n%s%s - finishing work%s\n' "$BOLD" "$PROJECT_NAME" "$RESET"
  printf '%sSee docs/development/finishing-work.md for what this does and why.%s\n' "$DIM" "$RESET"
  if [ "$DRYRUN" -eq 1 ]; then
    printf '%sDry run: the fetch still happens, because every answer depends on it.%s\n' "$YELLOW" "$RESET"
    printf '%sNothing else that changes anything will be executed.%s\n' "$YELLOW" "$RESET"
  fi

  check_git_version
  repo_context

  if [ "$STAGE" = 'cleanup' ]; then
    BRANCH=$(git symbolic-ref -q --short HEAD || true)
    [ -n "$BRANCH_ARG" ] && BRANCH="$BRANCH_ARG"
    [ -n "$BRANCH" ] || stop '--cleanup needs a branch: pass --branch <name>'
    safe_ref "$BRANCH" || { echo "not a valid branch name: $BRANCH" >&2; exit 2; }
    CUR_SECTION=6
    fetch_all ''

    # The base is resolved from the branch being deleted, not from whatever this checkout
    # is on, so the claim and the content are read against the base that branch was cut from.
    read_tips "$BRANCH"
    BASE_FROM="${LOCAL_TIP:-${REMOTE_TIP:-HEAD}}"
    resolve_base
    git rev-parse --verify -q "refs/remotes/origin/$BASE" >/dev/null 2>&1 || stop \
      "origin/$BASE does not exist" \
      'name the base branch with DEFAULT_BASE in scripts/workflow.conf'
    ! is_base_branch "$BRANCH" || stop \
      "$BRANCH is a base branch" \
      'cleanup deletes a finished feature branch, and never a branch work lands on'
    check_cut_from
    load_capabilities

    # Neither --sha nor what gh answers proves anything about this branch. --sha is checked
    # and reported; gh supplies the commit its pull request merged, which narrows what
    # confirm_landed has to replay and which commits a stop names.
    if [ -n "$SHA_ARG" ]; then
      safe_ref "$SHA_ARG" || { echo "not a valid commit: $SHA_ARG" >&2; exit 2; }
      SQUASH_SHA="$SHA_ARG"
    elif [ "$CAP_GH" -eq 1 ]; then
      local pr pr_merge pr_head
      pr=$(gh pr view "$BRANCH" --json mergeCommit,headRefOid \
        --jq 'select(.mergeCommit != null) | [.mergeCommit.oid, .headRefOid] | @tsv' 2>/dev/null || true)
      IFS=$'\t' read -r pr_merge pr_head <<EOF
$pr
EOF
      if safe_ref "$pr_merge" && safe_ref "$pr_head"; then
        SQUASH_SHA="$pr_merge"
        MERGED_HEAD="$pr_head"
      fi
    fi
    if [ -n "$SQUASH_SHA" ]; then
      section 'Confirming the squashed commit'
      confirm_on_base "$SQUASH_SHA"
    fi
    do_cleanup

    section 'Done'
    printf 'Cleanup: %s\n' "$CLEANUP_NOTES"
    if [ "$DRYRUN" -eq 1 ]; then
      fine 'dry run complete - nothing was deleted, removed or changed'
    fi
    echo ''
    exit 0
  fi

  preflight

  if [ "$STAGE" = 'merge' ]; then
    # The evidence was the -Pr stage's job and the pull request records it. What matters
    # here is that the branch and the pull request still agree, which merge_pull_request
    # checks by SHA.
    probe_build_system
    merge_pull_request
    if [ "$DRYRUN" -eq 1 ]; then
      echo ''
      fine 'dry run complete - nothing was merged, deleted or changed'
      echo ''
      exit 0
    fi
    do_cleanup
    report_block
    exit 0
  fi

  finished_checks

  if [ "$STAGE" = 'report' ]; then
    echo ''
    plain 'Next, when you have read the above and you are satisfied:'
    if [ -n "$FLAGGED" ]; then
      printf '  %s./scripts/finish.sh --pr --testing "<what you actually ran>" --acknowledge "<path,...>"%s\n' \
        "$BOLD" "$RESET"
      fine '--acknowledge names the flagged paths above - only the ones you have looked at:'
      printf '%s\n' "$FLAGGED" | awk '!seen[$0]++' | while IFS= read -r f; do fine "  $f"; done
    else
      printf '  %s./scripts/finish.sh --pr --testing "<what you actually ran>"%s\n' "$BOLD" "$RESET"
    fi
    fine 'add --notes "..." if a reader would otherwise have to reconstruct something'
    fine 'add --draft to open it visible but not landable'
    echo ''
    printf '%sExit 0 here means the checks ran. It does not mean the branch is ready -%s\n' "$DIM" "$RESET"
    printf '%sthat judgement is yours.%s\n\n' "$DIM" "$RESET"
    exit 0
  fi

  # --pr
  if [ -z "$TESTING" ]; then
    echo '' >&2
    echo '--pr needs --testing "<what you ran>"' >&2
    echo '' >&2
    echo 'The Testing line of the pull request body says what was actually run, not what' >&2
    echo 'anyone believes. This script cannot know it and will not invent it.' >&2
    echo '' >&2
    if [ -z "$HAS_BUILD" ] && [ "$HAS_CI" -eq 0 ]; then
      echo 'There is no build system in this repository yet, so something like:' >&2
      echo '  --testing "no build system in the repository; nothing to run"' >&2
      echo '' >&2
    else
      echo "The local check command is: $CHECK_COMMAND" >&2
      echo '' >&2
    fi
    exit 2
  fi

  check_acknowledgements
  read_existing_pr
  update_from_base
  run git push -u origin "$BRANCH" || stop \
    'git push was rejected' \
    'if it says non-fast-forward, the remote branch has commits yours does not. This script' \
    'will not force anything - force-pushing is the one everyday git operation that can' \
    'permanently destroy work that exists nowhere else.' \
    '' \
    'Fetch and merge first, then push again'
  open_pull_request

  echo ''
  if [ "$DRYRUN" -eq 1 ]; then
    fine 'dry run complete - nothing was pushed, opened or changed'
  else
    plain 'Next, once you are happy with it:'
    printf '  %s./scripts/finish.sh --merge%s\n' "$BOLD" "$RESET"
  fi
  echo ''
}

main "$@"
