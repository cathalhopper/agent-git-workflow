#!/usr/bin/env bash
#
# Reports what is already claimed on origin, and claims new work.
# This is docs/development/starting-new-work.md sections 1 to 4, mechanised.
#
# Usage:
#   ./scripts/claim.sh                         sections 1-2. Reports. Changes nothing
#   ./scripts/claim.sh --claim feat/api-rate-limiting \
#       --scope "..." --touches "src/api/*" --split yes
#                                              sections 3-4. Compares, claims, pushes, and
#                                              compares again
#
#   --subject "..."          the claim commit's subject; built from the name otherwise
#   --base <branch>          an alternate base from workflow.conf, instead of the default
#   --acknowledge <branch,...>  claims this run flagged that the user has decided on. A name
#                            this run did not flag is a usage error
#   --draft-pr               open a draft pull request holding the claim
#   --dry-run                print the commands without running them
#
# WHAT THE BARE RUN GUARANTEES
#   It creates no branch, no commit and no file in the repository, and changes nothing on
#   the remote. It does update your remote-tracking refs, because every answer it gives
#   depends on them.
#
# WHAT IT DELIBERATELY WILL NOT DO
#   It will not judge whether two pieces of work are the same. It compares paths, prints
#   what every claim says, and leaves section 2's judgement to whoever reads it.
#
# WHAT IT CANNOT PREVENT
#   Two claims pushed at the same moment both land: git has no lock across branches. The
#   comparison after the push is what catches them, so at least one of the two runs stops.
#
# WHO A CLAIM BELONGS TO
#   The Claimant: trailer names the checkout that made the claim, so that several agents
#   sharing one git identity can be told apart. It is AGW_CLAIMANT where that is set, and
#   otherwise <user.email>#<8 hex digits>, kept in agw-claimant in this worktree's own git
#   directory. finish.* compares it before it lands or deletes the branch.
#
# THE COMPLETE SET OF COMMANDS THAT CHANGE ANYTHING
#   Five commands and one file. `git fetch` is not behind run(): it runs even under
#   --dry-run, because every answer depends on it. The file is written by save_claimant,
#   which honours --dry-run and is listed by a stop as run() is.
#
#     git fetch --prune origin
#     git switch -c <branch> origin/<base>
#     git commit --allow-empty -F <file>
#     git push --porcelain -u origin <branch>
#     gh pr create --draft --base <base> --title <t> --body-file <f>
#     the file agw-claimant, in this worktree's git directory
#
#   Telling whether a branch has landed also runs git merge-tree, which writes objects no
#   ref reaches. No command here forces, rebases, resets, stashes, merges or deletes.
#
# WHY THERE IS NO --force, --skip-checks OR --yes, AND WHY YOU MUST NOT ADD ONE
#   The header of finish.sh says why. --acknowledge is not one: it names only branches this
#   run flagged, and the claim commit records it.
#
# EXIT CODES
#   0  the report ran, or the work is claimed
#   1  stop. The message says what this run already did
#   2  usage error
#   3  claimed, and the draft pull request is left for you to open

set -euo pipefail

# --------------------------------------------------------------------------- arguments

DRYRUN=0
DRAFT_PR=0
NAME=''
SCOPE_ARG=''
TOUCHES_ARG=''
SPLIT_ARG=''
SUBJECT_ARG=''
BASE_ARG=''
ACK=''
CLAIM_FLAGS=0    # whether a flag was given that only means something with --claim

usage() {
  echo "usage: $0 [--claim <type/name> --scope <text> --touches <globs> --split <yes|no>] [options]" >&2
  echo "       run '$0 -h' for the full list" >&2
}

usage_error() {
  printf '%s\n' "$1" >&2
  shift
  while [ $# -gt 0 ]; do printf '%s\n' "$1" >&2; shift; done
  exit 2
}

# $1 is the flag name, $2 the count of remaining arguments including the flag, $3 the value.
# Another flag there is a value left out: taken as text, it would turn --scope --dry-run into
# a claim that is pushed.
need_value() {
  if [ "$2" -lt 2 ] || [ -z "$3" ]; then usage_error "$1 needs a value"; fi
  case "$3" in
    --claim|--scope|--touches|--split|--subject|--base|--acknowledge|--draft-pr|--dry-run|-h|--help)
      usage_error "$1 needs a value" ;;
  esac
}

while [ $# -gt 0 ]; do
  case "$1" in
    --claim|--scope|--touches|--split|--subject|--base|--acknowledge) need_value "$1" $# "${2:-}" ;;
  esac
  case "$1" in
    --claim)       NAME="$2"; shift ;;
    --scope)       SCOPE_ARG="$2"; CLAIM_FLAGS=1; shift ;;
    --touches)     TOUCHES_ARG="$2"; CLAIM_FLAGS=1; shift ;;
    --split)       SPLIT_ARG="$2"; CLAIM_FLAGS=1; shift ;;
    --subject)     SUBJECT_ARG="$2"; CLAIM_FLAGS=1; shift ;;
    --base)        BASE_ARG="$2"; CLAIM_FLAGS=1; shift ;;
    --acknowledge) ACK="$2"; CLAIM_FLAGS=1; shift ;;
    --draft-pr)    DRAFT_PR=1; CLAIM_FLAGS=1 ;;
    --dry-run)     DRYRUN=1 ;;
    -h|--help)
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

section() {
  printf '\n%s%s%s\n' "$CYAN" "$1" "$RESET"
  printf '%s%s%s\n' "$DIM" "$(printf '%*s' "${#1}" '' | tr ' ' '-')" "$RESET"
}
fine()   { printf '  %s%s%s\n' "$DIM" "$1" "$RESET"; }
action() { printf '  %s%s%s\n' "$YELLOW" "$1" "$RESET"; }
good()   { printf '  %s%s%s\n' "$GREEN" "$1" "$RESET"; }
plain()  { printf '  %s\n' "$1"; }
row()    { [ -z "$2" ] || printf '    %-10s%s\n' "$1:" "$2"; }

have() { command -v "$1" >/dev/null 2>&1; }

RAN=''          # newline separated, every state-changing command this run completed
CUR_SECTION=1   # cites starting-new-work.md section 1 to 4 by number

# Every stop in this script ends here. Nothing is attempted after it, and it names what this
# run already changed.
stop() {
  printf '\n%sStop: %s%s\n' "$RED" "$1" "$RESET" >&2
  shift
  while [ $# -gt 0 ]; do printf '%s\n' "$1" | sed 's/^/       /' >&2; shift; done
  echo '' >&2
  if [ -z "$RAN" ]; then
    printf '%sNothing was changed.%s\n' "$DIM" "$RESET" >&2
  else
    printf '%sAlready done in this run, and not undone:%s\n' "$YELLOW" "$RESET" >&2
    printf '%s\n' "$RAN" | sed 's/^/  /' >&2
  fi
  printf '%sSee docs/development/starting-new-work.md section %s%s\n\n' "$DIM" "$CUR_SECTION" "$RESET" >&2
  exit 1
}

# ----------------------------------------------------------------- project settings

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

PROJECT_NAME='this repository'
DEFAULT_BASE=''
ALT_BASES=''
BASE_BY_PREFIX=''
BRANCH_TYPES='feat,fix,spike,docs,chore'

# The keys of scripts/workflow.conf that a claim depends on. finish.* reads the same file and
# is what refuses a key nobody knows.
load_config() {
  local conf="$SCRIPT_DIR/workflow.conf" line value pair
  if [ -r "$conf" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      line="${line%$'\r'}"
      value="${line#*=}"
      case "$line" in
        PROJECT_NAME=?*)  PROJECT_NAME="$value" ;;
        DEFAULT_BASE=*)   DEFAULT_BASE="$value" ;;
        ALT_BASES=*)      ALT_BASES="$value" ;;
        BASE_BY_PREFIX=*) BASE_BY_PREFIX="$value" ;;
        BRANCH_TYPES=?*)  BRANCH_TYPES="$value" ;;
      esac
    done < "$conf"
  fi

  while IFS= read -r pair; do
    [ -n "$pair" ] || continue
    case "$pair" in
      ?*:?*) : ;;
      *) usage_error "workflow.conf: BASE_BY_PREFIX entries are prefix:base, not '$pair'" ;;
    esac
    if ! safe_ref "${pair%%:*}" || ! safe_ref "${pair#*:}"; then
      usage_error "workflow.conf: BASE_BY_PREFIX holds an invalid branch name: $pair"
    fi
  done <<EOF
$(each_item "$BASE_BY_PREFIX")
EOF
  [ -z "$DEFAULT_BASE" ] || safe_ref "$DEFAULT_BASE" ||
    usage_error "workflow.conf: DEFAULT_BASE is not a valid branch name: $DEFAULT_BASE"
  while IFS= read -r pair; do
    [ -z "$pair" ] || safe_ref "$pair" ||
      usage_error "workflow.conf: ALT_BASES holds an invalid branch name: $pair"
  done <<EOF
$(each_item "$ALT_BASES")
EOF
}

# Prints a comma-separated value one item per line, trimmed, blanks dropped.
each_item() {
  printf '%s' "$1" | tr ',' '\n' | sed 's/^ *//; s/ *$//' | grep -v '^$' || true
}

# Prints the base BASE_BY_PREFIX maps the branch name $1 to, or nothing.
mapped_base() {
  local pair
  while IFS= read -r pair; do
    [ -n "$pair" ] || continue
    case "$1" in "${pair%%:*}"/*) printf '%s' "${pair#*:}"; return 0 ;; esac
  done <<EOF
$(each_item "$BASE_BY_PREFIX")
EOF
  return 0
}

# True when $1 is a branch work lands on, and so never a claim.
is_long_lived() {
  local b
  while IFS= read -r b; do
    [ -n "$b" ] && [ "$1" = "$b" ] && return 0
  done <<EOF
$DEFAULT
main
master
$(each_item "$ALT_BASES")
$(each_item "$BASE_BY_PREFIX" | sed 's/^[^:]*://')
EOF
  return 1
}

# --------------------------------------------------------------------------- commands

# $1 as one word a shell reads back unchanged.
shell_quote() {
  local quoted
  case "$1" in
    ''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/=:-]*)
      quoted=$(printf '%s\n' "$1" | sed "s/'/'\\\\''/g")
      printf "'%s'" "$quoted" ;;
    *) printf '%s' "$1" ;;
  esac
}

# THE ONLY PLACE IN THIS FILE THAT RUNS A COMMAND WHICH CHANGES STATE.
run() {
  local shown='' a rc=0
  for a in "$@"; do shown="$shown $(shell_quote "$a")"; done
  shown="${shown# }"

  if [ "$DRYRUN" -eq 1 ]; then
    printf '  %s[dry-run]%s %s\n' "$DIM" "$RESET" "$shown"
    return 0
  fi
  printf '  %s+ %s%s\n' "$DIM" "$shown" "$RESET"
  "$@" || rc=$?
  [ "$rc" -eq 0 ] && RAN="${RAN}${RAN:+$'\n'}$shown"
  return "$rc"
}

# Refs are validated before they reach git. The characters are spelled out because a range
# in a case pattern follows the locale's collation.
safe_ref() {
  case "$1" in
    ''|-*|*..*) return 1 ;;
    *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/-]*) return 1 ;;
  esac
  return 0
}

# True when $1 is one line of text.
one_line() {
  case "$1" in *$'\n'*|*$'\r'*) return 1 ;; esac
  case "$1" in *[![:space:]]*) return 0 ;; esac
  return 1
}

# Text somebody else wrote, without the control characters a terminal acts on.
clean() { printf '%s' "$1" | LC_ALL=C tr -d '\000-\010\013-\037\177'; }

ERR_FILE=$(mktemp)
OUT_FILE=$(mktemp)
SNAPSHOT=$(mktemp)   # every branch on origin and its commit, as "refs/remotes/origin/x sha"
MESSAGE=$(mktemp)
BODY_FILE=$(mktemp)
trap 'rm -f "$ERR_FILE" "$OUT_FILE" "$SNAPSHOT" "$MESSAGE" "$BODY_FILE"' EXIT

# What git wrote to stderr on its last call: quoted in a stop, never matched against, because
# it is translated.
git_said() {
  sed 's/^[[:space:]]*//; s/[[:space:]]*$//' "$ERR_FILE" 2>/dev/null \
    | grep -v '^$' | head -10 || true
}

# Two worktrees of one repository share its remote-tracking refs, and git refuses the second
# of two fetches that move the same one at once. So a fetch that fails is tried once more.
# $1 ends the headline, and $2, where given, is what to do about a claim already pushed.
fetch_origin() {
  local phrase="$1" after="${2:-}" fetch_said said
  printf '  %s+ git fetch --prune origin%s\n' "$DIM" "$RESET"
  git fetch --prune origin >/dev/null 2>"$ERR_FILE" </dev/null && return 0
  sleep 1
  git fetch --prune origin >/dev/null 2>"$ERR_FILE" </dev/null && return 0
  fetch_said=$(git_said)

  if ! git ls-remote --heads origin >/dev/null 2>"$ERR_FILE" </dev/null; then
    said=$(git_said)
    stop \
      "git fetch could not reach origin$phrase" \
      ${said:+"git said:"} ${said:+"$said"} \
      'your view of the remote is stale, and "no overlap" read from it means nothing. Fix the' \
      'connection and re-run - do not proceed on this' \
      ${after:+"$after"}
  fi
  stop \
    "git fetch --prune origin failed$phrase" \
    ${fetch_said:+"git said:"} ${fetch_said:+"$fetch_said"} \
    'origin answers, so the connection is not what failed. Act on what git said, then re-run' \
    ${after:+"$after"}
}

# ------------------------------------------------------------ environment capabilities

CAP_GH=0
ENV_TIER='workstation-incomplete'
ENV_LABEL='workstation without a usable gh'

load_capabilities() {
  if [ -r "$SCRIPT_DIR/env-capabilities.sh" ]; then
    # shellcheck source=scripts/env-capabilities.sh
    . "$SCRIPT_DIR/env-capabilities.sh"
  elif have gh && gh auth status >/dev/null 2>&1; then
    CAP_GH=1
  fi
}

# --------------------------------------------------------------------------- claimant

MY_CLAIMANT=''      # empty until this checkout has one
CLAIMANT_FILE=''
CLAIMANT_FROM=''

safe_claimant() {
  [ "${#1}" -le 200 ] || return 1
  case "$1" in
    ''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._@+#:/=-]*) return 1 ;;
  esac
  return 0
}

read_claimant() {
  CLAIMANT_FILE="$(git rev-parse --path-format=absolute --git-dir)/agw-claimant"
  if [ -n "${AGW_CLAIMANT:-}" ]; then
    safe_claimant "$AGW_CLAIMANT" || usage_error \
      'AGW_CLAIMANT is not a usable claimant' \
      'it is one word of at most 200 letters, digits and . _ @ + # : / = -'
    MY_CLAIMANT="$AGW_CLAIMANT"
    CLAIMANT_FROM='AGW_CLAIMANT'
  elif [ -e "$CLAIMANT_FILE" ]; then
    MY_CLAIMANT=$(tr -d '\r' < "$CLAIMANT_FILE")
    CLAIMANT_FROM="$CLAIMANT_FILE"
    safe_claimant "$MY_CLAIMANT" || stop \
      'the claimant file does not hold a usable claimant' \
      "  $CLAIMANT_FILE" \
      'it is one line: one word of at most 200 letters, digits and . _ @ + # : / = -.' \
      'Branches claimed from here carry the value it had: read it off one of them, or delete' \
      'the file where there are none'
  fi
}

# Gives this checkout a claimant, once. The file is in the git directory of this worktree
# alone, so it is never committed and no other worktree reads it.
save_claimant() {
  local email hex
  [ -z "$MY_CLAIMANT" ] || return 0
  if [ "$DRYRUN" -eq 1 ]; then
    printf '  %s[dry-run]%s write %s\n' "$DIM" "$RESET" "$CLAIMANT_FILE"
    MY_CLAIMANT='(generated by a real run)'
    return 0
  fi
  email=$(git config user.email | LC_ALL=C tr -c 'A-Za-z0-9._@+\n-' '-' | cut -c1-150)
  hex=$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')
  MY_CLAIMANT="$email#$hex"
  printf '  %s+ write %s%s\n' "$DIM" "$CLAIMANT_FILE" "$RESET"
  printf '%s\n' "$MY_CLAIMANT" > "$CLAIMANT_FILE" || stop \
    'the claimant file could not be written' "  $CLAIMANT_FILE"
  RAN="${RAN}${RAN:+$'\n'}write $CLAIMANT_FILE"
}

# --------------------------------------------------------------------------- overlap

# Paths and globs are compared as text, and every doubt is read as an overlap. The paired
# script applies the same rules in the same order:
#   - case is ignored, for ASCII letters, and \ is /
#   - ? [...] {...} and ... are read as *, and * also matches /
#   - a path covers everything under it, so src/api and src/api/ are src/api/*
#   - an item with a blank in it is compared whole and word by word, and one in which no
#     word looks like a path matches everything
#   - a (note) after a blank is dropped, and "nothing" and "none" match nothing

# Normalises patterns or paths on stdin, one per line.
norm_paths() {
  LC_ALL=C tr -d "\`\"'" | LC_ALL=C tr 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' 'abcdefghijklmnopqrstuvwxyz' \
    | LC_ALL=C sed \
      -e 's/\\/\//g' \
      -e 's/\[[^]]*\]/*/g' -e 's/\[.*$/*/' \
      -e 's/?/*/g' -e 's/\.\.\./*/g' \
      -e 's/^!*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' \
      -e 's/^\(\.\/\)*//' -e 's/^\/*//' -e 's/\/*$//' \
      -e 's/\*\**/*/g' -e 's/^\.*$/*/'
}

# Prints the patterns a Touches value holds, normalised, one per line.
touch_patterns() {
  [ -n "$1" ] || return 0
  printf '%s\n' "$1" \
    | LC_ALL=C sed -e 's/[[:space:]]([^)]*)//g' -e 's/{[^}]*}/*/g' | tr ',' '\n' \
    | LC_ALL=C awk '
      {
        gsub(/^[ \t]+|[ \t]+$/, "")
        if ($0 == "") next
        low = tolower($0)
        if (low == "nothing" || low == "none") next
        if (low == "everything" || low == "all" || low == "unknown" || low == "tbd") { print "*"; next }
        print
        if (NF < 2) next
        judged = 0
        for (i = 1; i <= NF; i++) {
          w = $i
          gsub(/^[(]+|[),;:.!]+$/, "", w)
          if (w == "") continue
          print w
          if (w ~ /[\/.*\\]/) judged = 1
        }
        if (!judged) print "*"
      }' | norm_paths
}

# True when some path could match both patterns. With * the only wildcard, two patterns that
# both hold one meet exactly when their literal heads and their literal tails agree.
patterns_meet() {
  local a="$1" b="$2" head_a head_b tail_a tail_b
  # shellcheck disable=SC2254
  case "$a" in
    *'*'*) : ;;
    *) case "$a" in $b) return 0 ;; esac; return 1 ;;
  esac
  # shellcheck disable=SC2254
  case "$b" in
    *'*'*) : ;;
    *) case "$b" in $a) return 0 ;; esac; return 1 ;;
  esac
  # Cut outside quotes and case patterns, where bash versions disagree about the backslash.
  head_a=${a%%[*]*}; head_b=${b%%[*]*}
  tail_a=${a##*[*]}; tail_b=${b##*[*]}
  case "$head_a" in "$head_b"*) : ;; *) case "$head_b" in "$head_a"*) : ;; *) return 1 ;; esac ;; esac
  case "$tail_a" in *"$tail_b") return 0 ;; esac
  case "$tail_b" in *"$tail_a") return 0 ;; esac
  return 1
}

# The first entry in the list $1 that meets a pattern in $2, a directory covering what is in
# it. $3 is 'files' where $1 holds changed files, which are never directories. Sets MET_A and
# MET_B.
first_meeting() {
  local a b
  while IFS= read -r a; do
    [ -n "$a" ] || continue
    while IFS= read -r b; do
      [ -n "$b" ] || continue
      if patterns_meet "$a" "$b" || patterns_meet "$a" "$b/*" ||
         { [ "$3" != 'files' ] && patterns_meet "$a/*" "$b"; }; then
        MET_A="$a"; MET_B="$b"
        return 0
      fi
    done <<EOF
$2
EOF
  done <<EOF
$1
EOF
  return 1
}

OUR_PATTERNS=''
OVERLAP_WHY=''

# True when the branch read_branch last read overlaps the claim being made.
overlaps_ours() {
  OVERLAP_WHY=''
  if first_meeting "$(touch_patterns "$B_TOUCHES")" "$OUR_PATTERNS" patterns; then
    OVERLAP_WHY="its Touches ($MET_A) meets yours ($MET_B)"
  elif first_meeting "$(printf '%s\n' "$B_FILES" | grep -v '^$' | norm_paths)" "$OUR_PATTERNS" files; then
    OVERLAP_WHY="it changes $MET_A, which your Touches ($MET_B) covers"
  elif [ -z "$B_TOUCHES" ] && [ -z "$B_FILES" ]; then
    OVERLAP_WHY='it declares no Touches and changes no file, so it cannot be ruled out'
  else
    return 1
  fi
}

# --------------------------------------------------------------------------- reading claims

DORMANT_DAYS=14

# Prints every "Field: value" named $2 in the text $1, joined with commas. A value runs to a
# blank line, the next field, or a trailer such as Co-Authored-By:.
claim_field() {
  printf '%s\n' "$1" | awk -v want="$2:" '
    function flush() { if (buf != "") out = out (out == "" ? "" : ", ") buf; buf = ""; inblock = 0 }
    index($0, want) == 1 { flush(); inblock = 1; sub(/^[^:]*:[ \t]*/, ""); buf = $0; next }
    inblock && (!NF || /^(Scope|Touches|Split|Claimant|Acknowledged):/ || /^[A-Za-z]+(-[A-Za-z]+)+: /) { flush(); next }
    inblock { buf = buf " " $0 }
    END { flush(); if (out != "") print out }
  '
}

# The long-lived branch $1 was cut from: the one its prefix maps to, else the one it holds
# the fewest commits beyond, the default winning a tie. $2 is its commit.
base_of() {
  local mapped b n best='' best_n=''
  mapped=$(mapped_base "$1")
  if [ -n "$mapped" ] && git rev-parse --verify -q "refs/remotes/origin/$mapped" >/dev/null 2>&1; then
    printf '%s' "$mapped"
    return 0
  fi
  while IFS= read -r b; do
    [ -n "$b" ] || continue
    n=$(git rev-list --count "refs/remotes/origin/$b..$2" 2>/dev/null) || continue
    if [ -z "$best_n" ] || [ "$n" -lt "$best_n" ]; then best="$b"; best_n="$n"; fi
  done <<EOF
$DEFAULT
$(each_item "$ALT_BASES")
EOF
  printf '%s' "$best"
}

# Prints the tree that merging $2 into $1 gives, and fails where they conflict. Every merge
# driver is replaced by one that conflicts, as finish.* does, so that a driver keeping one
# side cannot read as work that landed.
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

# True when merging $2 into origin/$1 would change nothing: a squash gives work a new SHA, so
# the content is what is compared.
content_on_base() {
  local tree
  tree=$(merged_tree "refs/remotes/origin/$1" "$2") || return 1
  [ "$tree" = "$(git rev-parse "refs/remotes/origin/$1^{tree}")" ]
}

# Reads the branch $1 at commit $2 into B_*.
read_branch() {
  local tip subject body now
  B_NAME="$1"; tip="$2"
  B_STATE='live'; B_CLAIMED=0; B_DORMANT=0
  B_SCOPE=''; B_TOUCHES=''; B_SPLIT=''; B_CLAIMANT=''; B_FILES=''
  B_OWNER=$(clean "$(git log -1 --format='%an <%ae>' "$tip")")
  B_LAST=$(git log -1 --format='%cr' "$tip")
  B_AGE="$B_LAST"
  B_FIRST="$tip"

  B_BASE=$(base_of "$B_NAME" "$tip")
  if [ -z "$(git rev-list -1 "refs/remotes/origin/$B_BASE..$tip")" ]; then
    B_STATE='merged'
    return 0
  fi

  B_FIRST=$(git rev-list --reverse --topo-order "refs/remotes/origin/$B_BASE..$tip" | sed -n '1p')
  subject=$(git log -1 --format='%s' "$B_FIRST")
  case "$subject" in
    claim:*)
      B_CLAIMED=1
      body=$(clean "$(git log -1 --format='%B' "$B_FIRST")")
      B_OWNER=$(clean "$(git log -1 --format='%an <%ae>' "$B_FIRST")")
      B_AGE=$(git log -1 --format='%cr' "$B_FIRST")
      B_SCOPE=$(claim_field "$body" 'Scope')
      B_SPLIT=$(claim_field "$body" 'Split')
      B_CLAIMANT=$(claim_field "$body" 'Claimant')
      # A later commit may widen the claim, so Touches is read from every commit on it.
      B_TOUCHES=$(claim_field "$(clean "$(git log --reverse --format='%B%n' "refs/remotes/origin/$B_BASE..$tip")")" 'Touches')
      ;;
  esac

  # Histories with nothing in common have no fork point to diff from: every file is theirs.
  B_FILES=$(git diff --name-only -z "refs/remotes/origin/$B_BASE...$tip" 2>/dev/null | tr '\0' '\n') ||
    B_FILES=$(git ls-tree -r --name-only -z "$tip" | tr '\0' '\n')

  case "$(git log -1 --format='%s' "$tip")" in abandoned:*) B_STATE='abandoned'; return 0 ;; esac
  # A branch that changes no file is a claim whose work has not started, never one that landed.
  if [ -n "$B_FILES" ] && content_on_base "$B_BASE" "$tip"; then B_STATE='merged'; return 0; fi

  now=$(date +%s)
  B_DORMANT=$(( (now - $(git log -1 --format='%ct' "$tip")) / 86400 ))
  [ "$B_DORMANT" -ge "$DORMANT_DAYS" ] || B_DORMANT=0
}

# "a, b, c (+4 more)" for the paths in $1.
short_list() {
  local n
  n=$(printf '%s\n' "$1" | grep -c . || true)
  [ "$n" -gt 0 ] || { printf 'none yet'; return 0; }
  clean "$(printf '%s\n' "$1" | sed -n '1,8p' | paste -sd, - | sed 's/,/, /g')"
  [ "$n" -le 8 ] || printf ' (+%s more)' "$((n - 8))"
}

# Prints the branch read_branch last read.
describe_branch() {
  local mine=''
  printf '\n'
  plain "origin/$B_NAME"
  row 'Owner' "$B_OWNER"
  if [ -n "$B_CLAIMANT" ]; then
    [ "$B_CLAIMANT" != "$MY_CLAIMANT" ] || mine='  (this checkout)'
    row 'Claimant' "$B_CLAIMANT$mine"
  fi
  if [ "$B_CLAIMED" -eq 1 ]; then
    row 'Claimed' "$B_AGE  (last commit: $B_LAST)"
    row 'Scope'   "${B_SCOPE:-(the claim declares none)}"
    row 'Touches' "${B_TOUCHES:-(the claim declares none)}"
    row 'Split'   "$B_SPLIT"
  else
    row 'Claimed' "no claim commit  (last commit: $B_LAST)"
  fi
  row 'Files' "$(short_list "$B_FILES")"
  [ "$B_DORMANT" -eq 0 ] || action "  dormant: no commits for $B_DORMANT days. Dormant is not free - ask the owner"
}

# --------------------------------------------------------------------------- section 1

DEFAULT=''
ROOT=''

# git merge-tree --write-tree, which tells work that landed from work that did not.
GIT_NEEDS='2.38'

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
      'docs/development/setting-up.md section 3.1 has the install commands'
  fi
}

take_snapshot() {
  git for-each-ref --sort=-committerdate --format='%(refname) %(objectname)' refs/remotes/origin \
    | grep -v '^refs/remotes/origin/HEAD ' || true
}

preflight() {
  local said
  CUR_SECTION=1
  section 'Preflight'

  if ! git rev-parse --show-toplevel >/dev/null 2>"$ERR_FILE"; then
    said=$(git_said)
    stop \
      'git will not read a repository here' \
      ${said:+"git said:"} ${said:+"$said"} \
      'run the script from inside the repository you are claiming work in'
  fi
  # From the top: the directory this was called from may not exist on the base.
  ROOT=$(git rev-parse --show-toplevel)
  cd "$ROOT"

  git remote get-url origin >/dev/null 2>&1 || stop \
    'there is no remote called origin' \
    'this script talks to origin by name, as the whole document does'

  if [ -n "$(git status --porcelain)" ]; then
    stop \
      'the working tree is not clean' \
      'uncommitted work exists in exactly one place, so this script will not stash it,' \
      'commit it, or switch branches over it. Ask the user what those changes are for:' \
      '' \
      "$(git -c core.quotePath=false status --porcelain | head -10 | sed 's/^/  /')"
  fi

  # A single-branch clone fetches the base and nothing else, so it finds no overlap however
  # many claims there are.
  case $'\n'"$(git config --get-all remote.origin.fetch | sed 's/^+//' || true)"$'\n' in
    *$'\nrefs/heads/*:refs/remotes/origin/*\n'*) : ;;
    *)
      stop \
        'this clone does not fetch every branch of origin' \
        'the branches it leaves out are claims nobody here can see. Fetch them all, then re-run:' \
        '' \
        "  git remote set-branches origin '*'" ;;
  esac

  read_claimant
  fetch_origin ''

  DEFAULT="$DEFAULT_BASE"
  if [ -z "$DEFAULT" ]; then
    DEFAULT=$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)
    DEFAULT="${DEFAULT#origin/}"
    [ -n "$DEFAULT" ] || DEFAULT='main'
  fi
  git rev-parse --verify -q "refs/remotes/origin/$DEFAULT" >/dev/null 2>&1 || stop \
    "origin/$DEFAULT does not exist" \
    'name the base branch with DEFAULT_BASE in scripts/workflow.conf'

  # Everything below reads this one list rather than the refs. Another worktree shares the
  # refs, and a claim that arrives between two reads of them would be seen by neither.
  take_snapshot > "$SNAPSHOT"

  fine 'working tree  clean'
  fine "default base  origin/$DEFAULT"
  if [ -n "$MY_CLAIMANT" ]; then
    fine "claimant      $MY_CLAIMANT  ($CLAIMANT_FROM)"
  else
    fine 'claimant      none yet - the first claim from here writes one'
  fi
}

# --------------------------------------------------------------------------- section 2: report

report() {
  local ref sha name claims='' unclaimed='' retired='' n_claims=0 prs line
  CUR_SECTION=2

  section 'Every branch, newest first (check 1)'
  while read -r ref sha; do
    [ -n "$ref" ] || continue
    plain "${ref#refs/remotes/} | $(clean "$(git log -1 --format='%cr | %an' "$sha")")"
  done < "$SNAPSHOT"

  while read -r ref sha; do
    name="${ref#refs/remotes/origin/}"
    [ -n "$ref" ] && ! is_long_lived "$name" || continue
    read_branch "$name" "$sha"
    case "$B_STATE" in
      merged)    retired="$retired  origin/$name - already on origin/$B_BASE. $B_OWNER can delete it"$'\n' ;;
      abandoned) retired="$retired  origin/$name - abandoned by $B_OWNER: $(clean "$(git log -1 --format='%s' "$sha")")"$'\n' ;;
      *)
        if [ "$B_CLAIMED" -eq 1 ]; then
          claims="$claims$(describe_branch)"$'\n'
          n_claims=$((n_claims + 1))
        else
          unclaimed="$unclaimed$(describe_branch)"$'\n'
        fi ;;
    esac
  done < "$SNAPSHOT"

  section "Claims, and the files each has changed (checks 2 and 3)"
  if [ -n "$claims" ]; then printf '%s' "$claims"; else fine 'none'; fi
  if [ -n "$unclaimed" ]; then
    section 'Branches with no claim commit - judge them by name, author and files'
    printf '%s' "$unclaimed"
  fi
  if [ -n "$retired" ]; then
    section 'Not live claims - never delete one yourself'
    printf '%s' "$retired"
  fi

  section 'Open pull requests (check 4)'
  if [ "$CAP_GH" -ne 1 ]; then
    fine "skipped: no gh here - $ENV_LABEL"
    fine 'every open pull request from this repository has a branch listed above. What is missing'
    fine 'is its review state. docs/development/setting-up.md section 3.3 has the install'
  elif prs=$(gh pr list --state open --json number,title,headRefName,author,isDraft \
      --jq '.[]|[.number,.headRefName,.author.login,(.isDraft|tostring),.title]|@tsv' 2>"$ERR_FILE" </dev/null); then
    [ -n "$prs" ] || fine 'none'
    printf '%s\n' "$prs" | while IFS=$'\t' read -r n head author draft title; do
      [ -n "$n" ] || continue
      [ "$draft" = 'true' ] && draft=' (draft)' || draft=''
      plain "$(clean "#$n$draft  $head  $author  $title")"
    done
  else
    action 'gh could not list them, so this check did not run:'
    git_said | while IFS= read -r line; do fine "  $line"; done
  fi

  section "What origin/$DEFAULT already has (check 5)"
  git log "refs/remotes/origin/$DEFAULT" --oneline -30 | while IFS= read -r line; do plain "$(clean "$line")"; done
  fine 'search every branch for a word from your task as well:'
  fine "  git log --all --oneline -i --grep='<keyword>'"

  echo ''
  plain "$n_claims live claim(s). This is evidence, not a verdict: whether one of them is your"
  plain 'task under another name is for you to judge. When you are unsure, it is.'
  plain 'Check 6 is yours too: grep the code for what you are about to build.'
  echo ''
  plain 'Next, when nothing overlaps:'
  printf '  %s./scripts/claim.sh --claim <type/name> --scope "..." --touches "<globs>" --split <yes|no>%s\n\n' "$BOLD" "$RESET"
}

# --------------------------------------------------------------------------- section 3

BASE=''
SUBJECT=''
SPLIT=''
ACK_OK=''

# What can be refused from the command line alone, before anything is read or fetched.
validate_request() {
  local t type='' low bad
  if [ -z "$NAME" ]; then
    [ "$CLAIM_FLAGS" -eq 0 ] || usage_error 'only --dry-run means anything without --claim <type/name>'
    return 0
  fi

  if ! safe_ref "$NAME" || ! git check-ref-format "refs/heads/$NAME" 2>/dev/null; then
    usage_error "not a valid branch name: $NAME"
  fi
  while IFS= read -r t; do
    [ -n "$t" ] || continue
    case "$NAME" in "$t"/?*) type="$t"; break ;; esac
  done <<EOF
$(each_item "$BRANCH_TYPES")
$(each_item "$BASE_BY_PREFIX" | sed 's/:.*$//')
EOF
  [ -n "$type" ] || usage_error \
    "the branch name $NAME does not start with a type and a slash" \
    "scripts/workflow.conf allows: $(each_item "$BRANCH_TYPES,$(each_item "$BASE_BY_PREFIX" | sed 's/:.*$//' | paste -sd, -)" | paste -sd, - | sed 's/,/, /g')"

  one_line "$SCOPE_ARG"   || usage_error '--claim needs --scope "<one or two sentences, on one line>"'
  one_line "$TOUCHES_ARG" || usage_error '--claim needs --touches "<paths or globs, comma-separated>"'
  while IFS= read -r t; do
    bad=0
    case "$t" in *' '*) case "$t" in *[/.*]*) : ;; *) bad=1 ;; esac ;; esac
    [ "$bad" -eq 0 ] || usage_error "--touches holds something that is not a path or a glob: $t"
  done <<EOF
$(each_item "$TOUCHES_ARG")
EOF

  low=$(printf '%s' "$SPLIT_ARG" | tr '[:upper:]' '[:lower:]')
  case "$low" in
    yes|yes[\ ,-]*) SPLIT="Yes${SPLIT_ARG#???}" ;;
    no|no[\ ,-]*)   SPLIT="No${SPLIT_ARG#??}" ;;
    *) usage_error '--claim needs --split yes or --split no, with a reason after it if you like' ;;
  esac
  one_line "$SPLIT" || usage_error '--split must be one line'

  SUBJECT="$SUBJECT_ARG"
  [ -n "$SUBJECT" ] || SUBJECT=$(printf '%s' "${NAME#"$type"/}" | tr '_/-' '   ')
  SUBJECT="${SUBJECT#claim:}"
  SUBJECT="${SUBJECT#"${SUBJECT%%[! ]*}"}"
  case "$SUBJECT" in *'"'*) usage_error '--subject must not contain a double quote' ;; esac
  one_line "$SUBJECT" || usage_error '--subject must be one line'
  PR_TITLE="$type: $SUBJECT"
}

# The base the branch is cut from. finish.* works the base out again from the name and the
# history, so a base it would not arrive at is refused here.
resolve_claim_base() {
  local mapped b
  mapped=$(mapped_base "$NAME")
  if [ -n "$mapped" ]; then
    [ -z "$BASE_ARG" ] || [ "$BASE_ARG" = "$mapped" ] || usage_error \
      "--base $BASE_ARG contradicts BASE_BY_PREFIX in scripts/workflow.conf" \
      "it maps ${NAME%%/*}/ branches to $mapped"
    BASE="$mapped"
  elif [ -n "$BASE_ARG" ] && [ "$BASE_ARG" != "$DEFAULT" ]; then
    while IFS= read -r b; do
      [ "$b" = "$BASE_ARG" ] && BASE="$b"
    done <<EOF
$(each_item "$ALT_BASES")
EOF
    [ -n "$BASE" ] || usage_error \
      "--base $BASE_ARG is not a base for ${NAME%%/*}/ branches" \
      "they land on $DEFAULT. ALT_BASES in scripts/workflow.conf names every other base"
  else
    BASE="$DEFAULT"
  fi
  git rev-parse --verify -q "refs/remotes/origin/$BASE" >/dev/null 2>&1 || stop \
    "origin/$BASE does not exist" \
    'scripts/workflow.conf names it as a base, and origin has no such branch'
}

check_name_free() {
  CUR_SECTION=3
  if grep -qF "refs/remotes/origin/$NAME " "$SNAPSHOT"; then
    read_branch "$NAME" "$(git rev-parse "refs/remotes/origin/$NAME")"
    describe_branch
    stop \
      "origin/$NAME already exists" \
      "it belongs to $B_OWNER, and it is shown above." \
      'Report it to the user and wait'
  fi
  ! git show-ref --verify --quiet "refs/heads/$NAME" || stop \
    "there is already a local branch called $NAME" \
    'origin does not have it, so it is a claim that was never pushed, or one that is finished' \
    'with. Look at what it holds before choosing another name or deleting it:' \
    '' \
    "  git log --oneline $(shell_quote "refs/remotes/origin/$BASE..$NAME")"
}

# Compares the claim with every live one in the snapshot. A claim pushed after the bare
# report was read is on origin by now, and would otherwise be taken for one already weighed.
check_live_claims() {
  local ref sha name flagged='' compared=0 item unacked=''
  CUR_SECTION=3
  section 'Comparing with every claim on origin'
  while read -r ref sha; do
    name="${ref#refs/remotes/origin/}"
    [ -n "$ref" ] && ! is_long_lived "$name" || continue
    read_branch "$name" "$sha"
    [ "$B_STATE" = 'live' ] || continue
    compared=$((compared + 1))
    overlaps_ours || continue
    describe_branch
    row 'Why' "$OVERLAP_WHY"
    flagged="${flagged}${flagged:+$'\n'}$name"
  done < "$SNAPSHOT"

  while IFS= read -r item; do
    [ -n "$item" ] || continue
    item="${item#origin/}"
    case $'\n'"$flagged"$'\n' in
      *$'\n'"$item"$'\n'*) ACK_OK="${ACK_OK}${ACK_OK:+, }$item" ;;
      *)
        echo "--acknowledge names a branch this run did not flag: $item" >&2
        echo 'it can only answer an overlap that this run found, so that it cannot be used to' >&2
        echo 'pre-authorise anything.' >&2
        if [ -n "$flagged" ]; then
          echo 'Flagged this run:' >&2
          printf '%s\n' "$flagged" | sed 's/^/  /' >&2
        else
          echo 'Nothing was flagged this run.' >&2
        fi
        exit 2 ;;
    esac
  done <<EOF
$(each_item "$ACK")
EOF

  while IFS= read -r item; do
    [ -n "$item" ] || continue
    case ", $ACK_OK, " in *", $item, "*) : ;; *) unacked="${unacked}${unacked:+$'\n'}$item" ;; esac
  done <<EOF
$flagged
EOF
  [ -z "$unacked" ] || stop \
    'this work overlaps a claim that is already on origin' \
    'these are described above:' \
    '' \
    "$(printf '%s\n' "$unacked" | sed 's/^/  origin\//')" \
    '' \
    'Report them to the user and wait. Where the user has seen each one and decides to go' \
    'ahead anyway, name them on the same run, comma-separated:' \
    '' \
    '  --acknowledge "<branch,...>"' \
    '' \
    'What you acknowledge is written into the claim commit, where their owners see it'

  if [ -n "$ACK_OK" ]; then
    action "acknowledged: $ACK_OK"
  else
    good "$compared live claim(s) compared, and none overlaps"
  fi
}

# --------------------------------------------------------------------------- section 4

OUR_SHA=''
PR_TITLE=''

write_message() {
  printf 'claim: %s\n\nScope: %s\nTouches: %s\nSplit: %s\n' "$SUBJECT" "$SCOPE_ARG" "$TOUCHES_ARG" "$SPLIT"
  [ -z "$ACK_OK" ] || printf 'Acknowledged: %s\n' "$ACK_OK"
  # The fields are one paragraph and the last one, which is where git reads trailers.
  printf 'Claimant: %s\n' "$MY_CLAIMANT"
}

# How to put this checkout back after a claim that did not stand.
undo_local() {
  printf '%s\n' \
    'To drop the claim here, leave the branch and delete it. It holds one empty commit:' \
    "  git switch $PREVIOUS" \
    "  git branch -D $(shell_quote "$NAME")"
}

make_claim() {
  local body said
  CUR_SECTION=4
  section 'Claiming'
  PREVIOUS=$(git symbolic-ref -q --short HEAD) && PREVIOUS=$(shell_quote "$PREVIOUS") ||
    PREVIOUS="--detach $(git rev-parse HEAD)"

  save_claimant
  run git switch -c "$NAME" "origin/$BASE" || stop \
    "the branch $NAME could not be created" \
    'the reason is in what git printed above'
  write_message > "$MESSAGE"
  sed 's/^/    /' "$MESSAGE"
  run git commit --allow-empty -F "$MESSAGE" || stop \
    'the claim commit was refused' \
    'the reason is in what git printed above - a hook is the usual one. Nothing was pushed, so' \
    'nobody can see this claim.' \
    "$(undo_local)"
  [ "$DRYRUN" -eq 0 ] || return 0

  # A hook may rewrite a message, and finish.* reads both of these back.
  OUR_SHA=$(git rev-parse HEAD)
  body=$(git log -1 --format='%B')
  case "$(git log -1 --format='%s')" in
    claim:*) [ "$(claim_field "$body" 'Claimant')" != "$MY_CLAIMANT" ] || return 0 ;;
  esac
  stop \
    'the claim commit does not read back as it was written' \
    'a commit hook changed its subject or its Claimant: line. Nothing was pushed. It holds:' \
    '' \
    "$(printf '%s\n' "$body" | sed 's/^/  /')" \
    '' \
    'Exempt a subject that starts "claim:" from that hook.' \
    "$(undo_local)"
}

# Prints what refs/heads/$NAME is on origin, or nothing. Fails when origin cannot be read.
remote_tip() {
  local out
  out=$(git ls-remote origin "refs/heads/$NAME" 2>"$ERR_FILE" </dev/null) || return 1
  printf '%s\n' "$out" | awk -v ref="refs/heads/$NAME" '$2 == ref { print $1 }'
}

stop_name_taken() {
  stop \
    'someone claimed this exact name a moment ago' \
    "$1" \
    'The first push of a name keeps it, so that claim stands and this one does not. Do not' \
    'run git pull, and do not merge the two: that would commit to a branch you did not create.' \
    'Report it to the user and wait. To see whose it is:  ./scripts/claim.sh' \
    '' \
    "$(undo_local)"
}

push_claim() {
  local tip rc=0 flag said
  if [ "$DRYRUN" -eq 1 ]; then
    run git push --porcelain -u origin "$NAME"
    return 0
  fi

  # A push fast-forwards a branch that sits on one of our own ancestors, and calls that a
  # success, so the name is looked for first and the push is asked what it did.
  tip=$(remote_tip) || {
    said=$(git_said)
    stop \
      'origin could not be read just before the push' \
      ${said:+"git said:"} ${said:+"$said"} \
      'nothing was pushed, so nobody can see this claim.' \
      "$(undo_local)"
  }
  [ -z "$tip" ] || stop_name_taken "origin has $NAME at $tip, and nothing was pushed."

  run git push --porcelain -u origin "$NAME" >"$OUT_FILE" 2>"$ERR_FILE" || rc=$?
  cat "$OUT_FILE"
  sed 's/^/  /' "$ERR_FILE"
  flag=$(awk -F '\t' -v r="refs/heads/$NAME:refs/heads/$NAME" '$2 == r { print substr($1, 1, 1) "." }' "$OUT_FILE")

  if [ "$rc" -eq 0 ]; then
    [ "$flag" != '*.' ] || return 0
    stop_name_taken "origin already had $NAME when the push arrived, at a commit yours contains. Tell its owner: their branch holds your claim commit."
  fi

  said=$(git_said)
  if ! tip=$(remote_tip); then
    stop \
      'git push failed, and origin could not be read to say whether the claim arrived' \
      ${said:+"git said:"} ${said:+"$said"} \
      'Read it once origin answers, and do not start work until you have:' \
      "  git ls-remote origin $(shell_quote "refs/heads/$NAME")"
  fi
  if [ "$tip" = "$OUR_SHA" ]; then
    action 'git push reported a failure, and origin holds the claim: the run goes on'
    RAN="${RAN}${RAN:+$'\n'}git push --porcelain -u origin $NAME"
    return 0
  fi
  [ -z "$tip" ] || stop_name_taken "origin has $NAME at $tip, and refused this push."
  stop \
    'git push failed' \
    ${said:+"git said:"} ${said:+"$said"} \
    "origin has no branch called $NAME, so nobody else took the name and nobody can see this" \
    'claim. Act on what git said. Once that is fixed, drop the local branch and claim again.' \
    "$(undo_local)"
}

# The number of the open pull request for branch $1, where there is one and gh can say.
pr_number_of() {
  [ "$CAP_GH" -eq 1 ] || return 0
  local number='' state=''
  IFS=$'\t' read -r number state <<EOF
$(gh pr view "$1" --json number,state --jq '[.number,.state]|@tsv' 2>/dev/null </dev/null || true)
EOF
  [ "$state" != 'OPEN' ] || printf '%s' "$number"
}

# Sets KEEPS to 1 when this run's claim outranks the branch in B_*, and KEEPS_WHY.
break_tie() {
  local our_pr their_pr our_time their_time
  KEEPS=0
  our_pr=$(pr_number_of "$NAME")
  their_pr=$(pr_number_of "$B_NAME")
  if [ -n "$our_pr" ] && [ -n "$their_pr" ]; then
    KEEPS_WHY="both have pull requests, and the lower number keeps the claim: yours is #$our_pr, theirs is #$their_pr"
    [ "$our_pr" -gt "$their_pr" ] || KEEPS=1
    return 0
  fi
  our_time=$(git log -1 --format='%ct' "$OUR_SHA")
  their_time=$(git log -1 --format='%ct' "$B_FIRST")
  if [ "$our_time" -ne "$their_time" ]; then
    KEEPS_WHY='the earlier claim commit keeps the claim'
    [ "$our_time" -gt "$their_time" ] || KEEPS=1
  else
    KEEPS_WHY='both claim commits carry the same second, and the lower SHA keeps the claim'
    [ "$(printf '%s\n%s\n' "$OUR_SHA" "$B_FIRST" | LC_ALL=C sort | sed -n '1p')" != "$OUR_SHA" ] || KEEPS=1
  fi
}

# One field of both claims.
pair() {
  printf '    %-10syours   %s\n' "$1:" "${2:-(none)}"
  printf '    %-10stheirs  %s\n' '' "${3:-(none)}"
}

# Fetches again and compares with everything that arrived since the snapshot. Each side
# pushes before it looks, so of two claims made at once the later look sees both.
check_new_claims() {
  local ref sha name lost='' won='' clash=0 new=0
  if [ "$DRYRUN" -eq 1 ]; then
    fine 'dry run: a real run fetches again here, and stops if an overlapping claim arrived'
    return 0
  fi
  CUR_SECTION=4
  section 'Looking for a claim made at the same moment'
  fetch_origin ' after the push' \
    "$(printf '%s\n' '' 'Your claim is pushed, and it has not been compared with what arrived beside it. Before any' \
       'work, run ./scripts/claim.sh and read every claim newer than yours')"

  sha=$(git rev-parse --verify -q "refs/remotes/origin/$NAME" || true)
  if [ -z "$sha" ] || ! git merge-base --is-ancestor "$OUR_SHA" "$sha"; then
    stop \
      "origin/$NAME is not the claim this run pushed" \
      "  pushed  $OUR_SHA" \
      "  there   ${sha:-(no branch)}" \
      'someone deleted or replaced it since. Report it to the user and wait'
  fi

  take_snapshot > "$OUT_FILE"
  while read -r ref sha; do
    name="${ref#refs/remotes/origin/}"
    [ -n "$ref" ] && [ "$name" != "$NAME" ] && ! is_long_lived "$name" || continue
    ! grep -qxF "$ref $sha" "$SNAPSHOT" || continue
    case ", $ACK_OK, " in *", $name, "*) continue ;; esac
    read_branch "$name" "$sha"
    [ "$B_STATE" = 'live' ] || continue
    new=$((new + 1))
    if ! overlaps_ours; then
      fine "arrived meanwhile, no overlap: origin/$name - ${B_SCOPE:-no claim commit}"
      continue
    fi
    clash=1
    break_tie
    printf '\n'
    action "possible simultaneous claim: origin/$name"
    pair 'Branch'   "$NAME" "$name"
    pair 'Owner'    "$(clean "$(git log -1 --format='%an <%ae>' "$OUR_SHA")")" "$B_OWNER"
    pair 'Claimant' "$MY_CLAIMANT" "$B_CLAIMANT"
    pair 'Claimed'  "$(git log -1 --format='%ci' "$OUR_SHA")" "$(git log -1 --format='%ci' "$B_FIRST")"
    pair 'Scope'    "$SCOPE_ARG" "$B_SCOPE"
    pair 'Touches'  "$TOUCHES_ARG" "$B_TOUCHES"
    pair 'Files'    'none yet' "$(short_list "$B_FILES")"
    row  'Why'      "$OVERLAP_WHY"
    if [ "$KEEPS" -eq 1 ]; then
      row 'Keeps' "yours - $KEEPS_WHY"
      won="${won}${won:+, }$name"
    else
      row 'Keeps' "theirs - $KEEPS_WHY"
      [ -n "$lost" ] || lost="$name"
    fi
  done < "$OUT_FILE"

  if [ "$clash" -eq 0 ]; then
    good "$new other claim(s) arrived meanwhile, and none overlaps"
    return 0
  fi

  if [ -n "$lost" ]; then
    stop \
      'possible simultaneous claim' \
      "Both claims are printed above. origin/$lost keeps the work, and this claim gives way." \
      'Report it to the user and wait, and write no code on this branch. Unless the user reads' \
      'the two and finds they are different work, retire this claim, with either of:' \
      '' \
      "  git push origin --delete $(shell_quote "$NAME")" \
      '' \
      "  git commit --allow-empty -m $(shell_quote "abandoned: superseded by $lost")" \
      "  git push origin $(shell_quote "$NAME")"
  fi
  stop \
    'possible simultaneous claim' \
    "Both claims are printed above. This claim keeps the work, and the other gives way: $won" \
    'Its owner may not know - their run can have finished before yours was visible. Report it' \
    'to the user, tell the owner, and wait until their branch is deleted or its last commit' \
    'starts "abandoned:". Never retire it yourself'
}

# Writes a "Label: value" block, wrapped as finish.* wraps the pull request body.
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

open_draft() {
  [ "$DRAFT_PR" -eq 1 ] || return 0
  CUR_SECTION=4
  section 'Opening the draft pull request'
  {
    field 'Scope:'    "$SCOPE_ARG"
    field 'Touches:'  "$TOUCHES_ARG"
    field 'Split:'    "$SPLIT"
    field 'Notes:'    "${ACK_OK:+Acknowledged overlap: $ACK_OK}"
    printf 'Claimant: %s\n' "$MY_CLAIMANT"
  } > "$BODY_FILE"
  plain "title  $PR_TITLE"
  echo ''
  sed 's/^/    /' "$BODY_FILE"
  echo ''

  if [ "$CAP_GH" -ne 1 ]; then
    plain "gh is not usable here - $ENV_LABEL."
    if [ "$DRYRUN" -eq 1 ]; then
      plain 'A real run claims the work, and leaves the draft to you with these values:'
    elif [ "$ENV_TIER" = 'cloud-agent' ]; then
      plain 'The claim is pushed and it stands. Open the draft with the GitHub tools your agent has:'
    else
      plain 'The claim is pushed and it stands. Open the draft by hand:'
    fi
    echo ''
    plain "    base   $BASE"
    plain "    head   $NAME"
    plain "    title  $PR_TITLE"
    plain '    body   the block printed above, verbatim'
    plain '    draft  true'
    [ "$DRYRUN" -eq 1 ] || DRAFT_LEFT=1
    return 0
  fi

  run gh pr create --draft --base "$BASE" --title "$PR_TITLE" --body-file "$BODY_FILE" </dev/null || stop \
    'gh pr create failed' \
    'the reason is in what gh printed above. The claim is pushed and it stands without a pull' \
    'request: fix the cause and open the draft, or leave it for ./scripts/finish.sh --pr'
}

DRAFT_LEFT=0

report_claim() {
  if [ "$DRYRUN" -eq 1 ]; then
    echo ''
    fine 'dry run complete - nothing was created, committed, pushed or opened'
    echo ''
    return 0
  fi
  section 'Done'
  printf 'Claimed:  %s\n' "$NAME"
  printf 'Pushed:   origin/%s\n' "$NAME"
  printf 'Base:     origin/%s\n' "$BASE"
  printf 'Scope:    %s\n' "$SCOPE_ARG"
  printf 'Claimant: %s\n' "$MY_CLAIMANT"
  if [ -n "$ACK_OK" ]; then
    printf 'Overlap:  acknowledged: %s\n\n' "$ACK_OK"
  else
    printf 'Overlap:  no live claim on origin touches the same files\n\n'
  fi
}

# --------------------------------------------------------------------------- main

# Everything lives in functions and main runs on the last line, so bash has read the whole
# file before the branch under it changes.
main() {
  load_config
  validate_request

  printf '\n%s%s - claiming work%s\n' "$BOLD" "$PROJECT_NAME" "$RESET"
  printf '%sSee docs/development/starting-new-work.md for what this does and why.%s\n' "$DIM" "$RESET"
  if [ "$DRYRUN" -eq 1 ]; then
    printf '%sDry run: the fetch still happens, because every answer depends on it.%s\n' "$YELLOW" "$RESET"
    printf '%sNothing else that changes anything will be executed.%s\n' "$YELLOW" "$RESET"
  fi

  check_git_version
  preflight
  load_capabilities

  if [ -z "$NAME" ]; then
    report
    exit 0
  fi

  if [ -z "$(git config user.name || true)" ] || [ -z "$(git config user.email || true)" ]; then
    stop \
      'your git identity is not set' \
      'the claim commit names its owner, so it cannot be written without one:' \
      '  git config --global user.name "Your Name"' \
      '  git config --global user.email "you@example.com"'
  fi
  OUR_PATTERNS=$(touch_patterns "$TOUCHES_ARG")
  resolve_claim_base
  check_name_free
  check_live_claims
  make_claim
  push_claim
  check_new_claims
  open_draft
  report_claim
  [ "$DRAFT_LEFT" -eq 0 ] || exit 3
  exit 0
}

main "$@"
