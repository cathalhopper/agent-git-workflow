#!/usr/bin/env bash
#
# The words the scenario table's setup column is made of. "claimed worktree dirty" runs
# setup_claimed, setup_worktree and setup_dirty, in that order, in one box. A hyphen in the
# table is an underscore here. Sourced by scenario.sh, after fixture.sh.
#
# Alice runs the scripts. $BRANCH is the branch she is finishing, and CWD is where she is.

here() { get_var CWD; }

# --------------------------------------------------------------------------- where Alice is

# A fresh clone, on main.
setup_cloned() {
  make_origin
  make_clone alice "$ALICE"
  set_var CLONE "$BOX/alice"
  set_var CWD "$BOX/alice"
  set_var BRANCH feat/api-rate-limiting
}

# On a claimed branch with one commit of work, pushed.
setup_claimed() {
  setup_cloned
  claim_branch "$BOX/alice" feat/api-rate-limiting
  commit_file "$BOX/alice" src/bucket.txt 'a token bucket' 'feat: add the token bucket'
  push_branch "$BOX/alice"
}

# The same, without a claim commit.
setup_unclaimed() {
  setup_cloned
  git -C "$BOX/alice" switch -q --no-track -c feat/api-rate-limiting origin/main
  commit_file "$BOX/alice" src/bucket.txt 'a token bucket' 'feat: add the token bucket'
  push_branch "$BOX/alice"
}

# On a branch Bob claimed and pushed.
setup_theirs() {
  setup_cloned
  make_clone bob "$BOB"
  claim_branch "$BOX/bob" feat/api-rate-limiting
  commit_file "$BOX/bob" src/bucket.txt 'a token bucket' 'feat: add the token bucket'
  push_branch "$BOX/bob"
  git -C "$BOX/alice" fetch -q
  git -C "$BOX/alice" switch -q feat/api-rate-limiting
}

# The branch moves into a linked worktree and Alice with it; the primary checkout is on main.
setup_worktree() { set_var CWD "$(make_worktree "$BOX/alice" "$(get_var BRANCH)" 'rate limiting')"; }

setup_locked() { git -C "$BOX/alice" worktree lock --reason 'in use' "$(here)"; }

# Alice is on main in the primary checkout, with the branch behind her.
setup_on_main() { git -C "$BOX/alice" switch -q main; set_var CWD "$BOX/alice"; }

# --------------------------------------------------------------------------- the branch

setup_dirty()    { make_dirty "$(here)"; }
setup_detached() { make_detached "$(here)"; }
setup_conflict() { make_conflicted "$(here)"; }

# A commit that exists only in the clone.
setup_unpushed() { commit_file "$(here)" src/burst.txt 'allow a burst' 'feat: allow a burst'; }

# A commit somebody else's checkout pushed to the branch, which this clone does not have.
setup_remote_ahead() {
  [ -d "$BOX/bob" ] || make_clone bob "$BOB"
  git -C "$BOX/bob" fetch -q
  git -C "$BOX/bob" switch -q "$(get_var BRANCH)"
  commit_file "$BOX/bob" src/refill.txt 'refill rate' 'feat: refill the bucket'
  push_branch "$BOX/bob"
}

# main gains a commit in a file the branch does not touch.
setup_base_moved() { land_on_main src/other.txt 'unrelated work' 'feat: unrelated work'; }

# Two files the path scan flags: a lockfile and editor configuration.
setup_flagged() {
  commit_file "$(here)" package-lock.json '{}' 'chore: lock a dependency'
  commit_file "$(here)" .vscode/settings.json '{}' 'chore: editor settings'
  push_branch "$(here)"
}

# Assembled, so that this file does not read as a credential itself.
setup_secret() {
  commit_file "$(here)" src/key.txt "AKIA""ABCDEFGHIJKLMNOP" 'feat: add a key'
  push_branch "$(here)"
}

setup_workflows() {
  land_on_main .github/workflows/ci.yml 'name: ci' 'chore: add CI'
  git -C "$(here)" fetch -q
  git -C "$(here)" merge -q --no-edit origin/main
  push_branch "$(here)"
}

# --------------------------------------------------------------------------- remotes and gh

setup_origin_gone() { mv "$BOX/remotes/widget.git" "$BOX/remotes/widget.gone"; }

setup_broken_upstream() { git -C "$BOX/alice" remote add upstream "$BOX/remotes/no-such.git"; }

setup_no_gh() { gh_state '.auth = false'; }

# A Claude Code cloud session, where gh cannot authenticate.
setup_cloud() { setup_no_gh; echo 'CLAUDE_CODE_REMOTE=true' >> "$BOX/env"; }

setup_gh_user_fails() { gh_state '.fail["api user"] = "HTTP 403: Resource not accessible"'; }

# The merge goes through, and the read of its merge commit does not.
setup_merge_commit_unreadable() {
  gh_state '.fail["pr view"] = {message: "HTTP 502: Bad Gateway", after: "pr merge"}'
}

# --------------------------------------------------------------------------- the pull request

# Alice's open, mergeable pull request for the branch, with one passing check.
setup_pr() {
  printf 'Scope: opened by the fixture\n' > "$BOX/body"
  ( cd "$(here)" && gh pr create --base main --title 'feat: rate limiting on the public API' \
      --body-file "$BOX/body" ) > /dev/null
  pr_set '.statusCheckRollup = [{name: "check", status: "COMPLETED", conclusion: "SUCCESS"}]'
}

pr_set() { gh_state ".prs[-1] |= ($1)"; }

setup_pr_draft()       { pr_set '.isDraft = true'; }
setup_pr_theirs()      { pr_set '.author.login = "bob"'; }
setup_pr_wrong_base()  { pr_set '.baseRefName = "release"'; }
setup_pr_blocked()     { pr_set '.mergeStateStatus = "BLOCKED"'; }
setup_pr_behind()      { pr_set '.mergeStateStatus = "BEHIND"'; }
setup_pr_conflicting() { pr_set '.mergeable = "CONFLICTING"'; }
setup_pr_closed()      { pr_set '.state = "CLOSED"'; }
setup_pr_no_checks()   { pr_set '.statusCheckRollup = []'; }
setup_pr_pending()     { pr_set '.statusCheckRollup += [{name: "slow", status: "IN_PROGRESS", conclusion: ""}]'; }
setup_pr_failing()     { pr_set '.statusCheckRollup += [{name: "lint", status: "COMPLETED", conclusion: "FAILURE"}]'; }

# Alice squash-merged the pull request on GitHub. LANDED is the squashed commit.
setup_landed() {
  ( cd "$(here)" && gh pr merge "$(get_var BRANCH)" --squash )
  set_var LANDED "$(origin_git rev-parse main)"
}

# Any commit that was on main before the branch was cut.
setup_old_commit() { set_var OLD "$(origin_git rev-list --max-parents=0 main)"; }

setup_auto_delete() { gh_state '.autoDelete = true'; }
