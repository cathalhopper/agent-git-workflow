#!/usr/bin/env bash
#
# The words the scenario table's checks column is made of: one check_<word> each, a hyphen
# in the table an underscore here. Each prints what is wrong and prints nothing when all is
# well. Sourced by scenario.sh, after fixture.sh.

origin_has() { origin_git show-ref --verify --quiet "refs/heads/$1"; }
clone_has()  { git -C "$(get_var CLONE)" show-ref --verify --quiet "$1"; }
pr_is()      { [ "$(jq -r ".prs[-1] | $1" "$BOX/gh.json" | tr -d '\r')" = "$2" ] || echo "pull request: $1 is not $2"; }
on_main()    { origin_git cat-file -e "main:$1" 2>/dev/null || echo "origin/main has no $1"; }

# origin holds the branch exactly as the clone does, and the branch tracks it.
check_pushed() {
  local b; b=$(get_var BRANCH)
  [ "$(origin_git rev-parse -q --verify "refs/heads/$b")" = "$(git -C "$(get_var CLONE)" rev-parse "refs/heads/$b")" ] \
    || echo "origin/$b is not the local $b"
  [ "$(git -C "$(get_var CLONE)" rev-parse --abbrev-ref "$b@{upstream}" 2>/dev/null)" = "origin/$b" ] \
    || echo "$b does not track origin/$b"
}

# The open pull request carries the title, base and body section 4 describes.
check_pr_open() {
  local body
  pr_is .state OPEN; pr_is .isDraft false; pr_is .baseRefName main; pr_is .author.login alice
  pr_is .title 'feat: rate limiting on the public API'
  body=$(jq -r '.prs[-1].body' "$BOX/gh.json" | tr -d '\r')
  case "$body" in *'Scope:    Token-bucket rate limiting per API key.'*) ;; *) echo "body has no Scope: $body" ;; esac
  case "$body" in *'src/bucket.txt'*) ;; *) echo "body does not list the changed file: $body" ;; esac
  case "$body" in *'Testing:  ran the suite'*) ;; *) echo "body has no Testing: $body" ;; esac
}
check_pr_draft() { pr_is .state OPEN; pr_is .isDraft true; }
check_pr_absent() { [ "$(jq '.prs | length' "$BOX/gh.json" | tr -d '\r')" = 0 ] || echo 'a pull request was opened'; }
check_pr_merged() { pr_is .state MERGED; }
# A run that only queued the merge says neither that it merged nor that it cleaned up, and
# lists the command it ran.
check_only_queued() {
  pr_is .state OPEN
  ! grep -iE '^Merged:|^Cleanup:|request merged|merge itself went through' "$BOX/said" > /dev/null || echo 'the output says it merged'
  sed -n '/^Already done in this run/,$p' "$BOX/said" | grep '^  gh pr merge 1 --squash' > /dev/null || echo 'the merge command is not listed as done'
}
check_acknowledged() {
  jq -r '.prs[-1].body' "$BOX/gh.json" | tr -d '\r' \
    | grep 'Reviewed and intended: .vscode/settings.json, package-lock.json' > /dev/null \
    || echo 'the body does not record what was acknowledged'
}

# main gained exactly one commit, with one parent, carrying the branch's work.
check_squashed() {
  local before; before=$(get_var MAIN_BEFORE)
  [ "$(origin_git rev-parse 'main^@')" = "$before" ] || echo 'main is not one single-parent commit further on'
  [ "$(origin_git log -1 --format=%s main)" = 'feat: rate limiting on the public API (#1)' ] \
    || echo "squash subject: $(origin_git log -1 --format=%s main)"
  on_main src/bucket.txt
}
# ...on top of the work that landed beside it.
check_base_work_kept() { on_main src/other.txt; }

check_branch_gone() {
  local b; b=$(get_var BRANCH)
  ! origin_has "$b" || echo "$b is still on origin"
  ! clone_has "refs/heads/$b" || echo "$b is still in the clone"
}
check_branch_kept() {
  local b; b=$(get_var BRANCH)
  origin_has "$b" || echo "$b is gone from origin"
  clone_has "refs/heads/$b" || echo "$b is gone from the clone"
}
check_local_branch_kept()  { clone_has "refs/heads/$(get_var BRANCH)" || echo 'the local branch is gone'; }
# The commit setup_commit_during_cleanup made is still what the branch names.
check_late_commit_kept() {
  [ -n "$(get_var LATE)" ] || echo 'the hook never ran'
  [ "$(git -C "$(get_var CLONE)" rev-parse -q --verify "refs/heads/$(get_var BRANCH)")" = "$(get_var LATE)" ] \
    || echo 'the late commit is not on the branch'
}
check_other_prefix_kept() { origin_has "other/$(get_var BRANCH)" || echo 'other/<branch> is gone from origin'; }
check_acknowledged_non_ascii() {
  jq -r '.prs[-1].body' "$BOX/gh.json" | tr -d '\r' | grep 'Reviewed and intended: é.key' > /dev/null \
    || echo 'the body does not name é.key'
}
check_remote_branch_gone() { ! origin_has "$(get_var BRANCH)" || echo 'the remote branch is still there'; }

check_worktree_gone() {
  [ ! -e "$BOX/trees/rate limiting" ] || echo 'the worktree directory is still there'
  [ "$(git -C "$(get_var CLONE)" worktree list --porcelain | grep -c '^worktree ')" -eq 1 ] \
    || echo 'git still lists the worktree'
}
check_worktree_kept() { [ -e "$BOX/trees/rate limiting/.git" ] || echo 'the worktree is gone'; }

# The primary checkout is on main, clean, and level with origin.
check_main_current() {
  local c; c=$(get_var CLONE)
  [ "$(git -C "$c" symbolic-ref -q --short HEAD)" = main ] || echo 'the primary checkout is not on main'
  [ "$(git -C "$c" rev-parse HEAD)" = "$(origin_git rev-parse main)" ] || echo 'local main is not origin/main'
  [ -z "$(git -C "$c" status --porcelain)" ] || echo 'the primary checkout is dirty'
}

# The run named both of the lines setup_scaffolding left, and not the one between.
check_lists_both_leftovers() {
  [ "$(grep -oE 'src/leftover.txt:[0-9]+' "$BOX/said" | tr '\n' ' ')" = 'src/leftover.txt:1 src/leftover.txt:3 ' ] \
    || echo 'the leftovers listed are not lines 1 and 3'
}

# The stop is on stderr, where a caller that captures stdout still sees it.
check_stop_on_stderr() { tr -d '\r' < "$BOX/err" | grep '^Stop: ' > /dev/null || echo 'the Stop: line is not on stderr'; }

# What the secret scan lists, once each and in order: --acknowledge entries first, then the
# lines of the stop.
listed_secrets() {
  sed -n -e '/finding(s)/q' -e 's/^    \(secret:.*\)$/\1/p' "$BOX/said"
  sed -n '/^ *Look at these lines yourself/,/^ *Remove the credential/s/^ *\(.*:[0-9][0-9]*\)$/\1/p' "$BOX/said"
}
lists_secrets() {
  [ "$(listed_secrets | tr '\n' '|')" = "$1" ] || echo "listed $(listed_secrets | tr '\n' '|') and not $1"
}
check_lists_literals() {
  lists_secrets 'secret:conf/é app.ini:1|secret:src/app.txt:1|secret:src/app.txt:3|secret:src/app.txt:4|secret:src/app.txt:5|'
}
check_lists_tokens() {
  local n all='secret:src/keys.txt:11|.env:1|'
  for n in 1 2 3 4 5 6 7 8 9 10; do all="${all}src/keys.txt:$n|"; done
  lists_secrets "$all"
}
# The run never repeats what it matched.
check_text_hidden() {
  local text
  for text in "$LITERAL" "$A36" 'a8f5f167f44f4964' 'ABCDEFGHIJKLMNOP'; do
    ! grep -F -e "$text" "$BOX/said" > /dev/null || echo 'the output holds the matched text'
  done
}
check_acknowledged_literals() {
  jq -r '.prs[-1].body' "$BOX/gh.json" | tr -d '\r' > "$BOX/body"
  grep -F 'secret:conf/é app.ini:1, secret:src/app.txt:1' "$BOX/body" > /dev/null || echo 'the body does not record the acknowledged lines'
  ! grep -F -e "$LITERAL" "$BOX/body" > /dev/null || echo 'the body holds the matched text'
}

# --------------------------------------------------------------------------- claims

claim_trailer() {
  git -C "$(get_var CLONE)" log -1 --format="%(trailers:key=$1,valueonly)" "$(get_var BRANCH)" | sed '/^$/d'
}

# One empty commit off main, whose fields git reads as trailers, naming this checkout.
check_claim_recorded() {
  local c b; c=$(get_var CLONE); b=$(get_var BRANCH)
  [ "$(git -C "$c" rev-parse "$b^")" = "$(origin_git rev-parse main)" ] || echo 'the claim is not one commit off main'
  [ "$(git -C "$c" rev-parse "$b^{tree}")" = "$(origin_git rev-parse 'main^{tree}')" ] || echo 'the claim commit changes a file'
  case "$(git -C "$c" log -1 --format=%s "$b")" in 'claim: '?*) ;; *) echo 'the subject does not start claim:' ;; esac
  [ -n "$(claim_trailer Scope)" ] || echo 'Scope is not a trailer'
  [ "$(claim_trailer Touches)" = 'src/*' ] || echo "Touches is $(claim_trailer Touches)"
  [ "$(claim_trailer Split)" = No ] || echo "Split is $(claim_trailer Split)"
  [ "$(claim_trailer Claimant)" = "$(cat "$(git -C "$(get_var CWD)" rev-parse --path-format=absolute --git-dir)/agw-claimant")" ] \
    || echo "Claimant is $(claim_trailer Claimant), and not what this checkout holds"
}
check_overlap_recorded() {
  [ "$(claim_trailer Acknowledged)" = "$(get_var RIVAL)" ] || echo 'the claim does not record the overlap'
}
# Bob's claim is on origin exactly as he made it.
check_rival_kept() {
  [ "$(origin_git rev-parse -q --verify "refs/heads/$(get_var RIVAL)")" = "$(get_var RIVAL_SHA)" ] \
    || echo "origin/$(get_var RIVAL) is not Bob's claim"
}
check_claim_not_merged() {
  [ "$(git -C "$(get_var CLONE)" rev-list --count "origin/main..$(get_var BRANCH)")" = 1 ] \
    || echo 'the local branch holds more than its own claim'
}
check_not_on_origin() { ! origin_has "$(get_var BRANCH)" || echo 'the branch reached origin'; }
