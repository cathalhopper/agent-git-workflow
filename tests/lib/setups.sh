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

# Whoever runs the scripts from here on is Bob.
setup_as_bob() { set_identity "$BOX/alice" "$BOB"; }

# --------------------------------------------------------------------------- the branch

setup_dirty()    { make_dirty "$(here)"; }
setup_detached() { make_detached "$(here)"; }
setup_conflict() { make_conflicted "$(here)"; }

# A commit that exists only in the clone.
setup_unpushed() { commit_file "$(here)" src/burst.txt 'allow a burst' 'feat: allow a burst'; }

# A commit, in the clone alone, that takes the branch's work back out.
setup_revert() {
  git -C "$(here)" rm -q src/bucket.txt
  git -C "$(here)" commit -q -m 'revert: drop the token bucket'
}

# origin has other/<branch>, and not <branch>.
setup_only_other_prefix() {
  git -C "$(here)" push -q origin "HEAD:refs/heads/other/$(get_var BRANCH)"
  git -C "$(here)" push -q origin --delete "$(get_var BRANCH)"
}

# While cleanup runs, between its proof and its delete, the branch gains a commit: the
# switch to main in the primary checkout fires this hook. LATE is that commit.
setup_commit_during_cleanup() {
  cat > "$BOX/alice/.git/hooks/post-checkout" <<EOF
#!/bin/sh
b='refs/heads/$(get_var BRANCH)'
late=\$(git commit-tree "\$b^{tree}" -p "\$b" -m 'feat: a late commit')
git update-ref "\$b" "\$late"
echo "\$late" > '$BOX/vars/LATE'
EOF
  chmod +x "$BOX/alice/.git/hooks/post-checkout"
}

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

# A flagged file whose name git quotes unless it is told not to.
setup_flagged_non_ascii() {
  commit_file "$(here)" 'é.key' 'not a key' 'chore: a key file'
  push_branch "$(here)"
}

# Two lines the scaffolding scan matches, with one between them that it does not.
# Assembled, so that the scan does not match this file.
setup_scaffolding() {
  commit_file "$(here)" src/leftover.txt "$(printf 'FIX%s\nkept\nHA%s' ME CK)" 'feat: leftovers'
  push_branch "$(here)"
}

# Assembled, so that this file does not read as a credential itself.
setup_secret() {
  commit_file "$(here)" src/key.txt "AKIA""ABCDEFGHIJKLMNOP" 'feat: add a key'
  push_branch "$(here)"
}

# Every fixture below is assembled for the same reason. $LITERAL is what a password assigned
# in code looks like, and $A36 the length and alphabet of a token's tail.
LITERAL='hunter2''hunter2X9'
A36='abcdefghijklmnopqrstuvwxyz''0123456789'

# Lines that name a credential and hold none.
setup_ordinary_code() {
  commit_file "$(here)" src/app.txt "$(cat <<'EOF'
token = response.json()
api_key: settings.OPENAI_API_KEY
secret = config.client_secret
password = hashlib.sha256(pw).hexdigest()
refresh_token=request.args.get("t")
token = os.getenv("TOKEN")
token = "abcdefghijklmnopqrstuvwx"; retries = "12345"
npm_config_registry, and tokens start xoxb-, xoxe-, sk-ant-, sk-proj-, glpat- or sk_live_
EOF
)" 'feat: read the credentials'
  push_branch "$(here)"
}

# Lines 1, 3, 4 and 5 of src/app.txt assign a literal, and so does line 1 of the .ini.
# Line 2 there and the .txt beside it hold the same value where the syntax has no literal.
setup_literals() {
  local q='"' w
  w="$(here)"
  commit_file "$w" src/app.txt "$(printf '%s\n' \
    "password = $q$LITERAL$q" \
    "password = $LITERAL" \
    "API_KEY=${q}a8f5f167f44f4964""e6c998dee827110c$q" \
    "token = os.getenv(${q}T$q) or None; client_secret = '$LITERAL'" \
    "token = ${q}abcdefghijklmnopqrstuvwx$q, b_token = $q$LITERAL$q")" 'feat: literals'
  commit_file "$w" 'conf/é app.ini' "DB_PASSWORD=$LITERAL" 'feat: a setting'
  commit_file "$w" conf/app.txt "DB_PASSWORD=$LITERAL" 'docs: a setting'
  push_branch "$w"
}

# One vendor token a line. Line 1 is a literal too, and the last line is only that.
setup_vendor_tokens() {
  local w
  w="$(here)"
  commit_file "$w" src/keys.txt "$(printf '%s\n' \
    "token = \"gh""p_$A36\"" \
    "-----BEGIN RSA PRIV""ATE KEY-----" \
    "xo""xb-$A36" \
    "xo""xe-1-$A36" \
    "sk-""ant-api03-$A36" \
    "sk-""proj-$A36" \
    "sk_""live_$A36" \
    "rk_""live_$A36" \
    "gl""pat-$A36" \
    "np""m_$A36" \
    "password = \"$LITERAL\"")" 'feat: tokens'
  commit_file "$w" .env "AWS_SECRET=AK""IA""ABCDEFGHIJKLMNOP" 'feat: an environment file'
  push_branch "$w"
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

# gh opens the pull request, and cannot read it back.
setup_pr_unreadable() {
  gh_state '.fail["pr view"] = {message: "HTTP 502: Bad Gateway", after: "pr create"}'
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
# A ruleset wants an approval: nobody has reviewed, a reviewer asked for changes, or one
# approved and something else is outstanding.
setup_pr_review_required()   { pr_set '.mergeStateStatus = "BLOCKED" | .reviewDecision = "REVIEW_REQUIRED"'; }
setup_pr_changes_requested() { pr_set '.mergeStateStatus = "BLOCKED" | .reviewDecision = "CHANGES_REQUESTED"'; }
setup_pr_approved_blocked()  { pr_set '.mergeStateStatus = "BLOCKED" | .reviewDecision = "APPROVED"'; }
setup_pr_approved()    { pr_set '.reviewDecision = "APPROVED"'; }
setup_pr_behind()      { pr_set '.mergeStateStatus = "BEHIND"'; }
setup_pr_dirty()       { pr_set '.mergeStateStatus = "DIRTY"'; }
setup_pr_conflicting() { pr_set '.mergeable = "CONFLICTING"'; }
setup_pr_quoted_title() { pr_set '.title = "feat: a \"token\" bucket"'; }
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

# gh pr merge exits 0 and the pull request is only queued, or ends up closed.
setup_merge_queue()  { gh_state '.mergeLeaves = "OPEN"'; }
setup_merge_closes() { gh_state '.mergeLeaves = "CLOSED"'; }
# The queue gets to it, and squashes it as setup_landed does.
setup_queue_lands()  { gh_state 'del(.mergeLeaves)'; setup_landed; }

# GitHub answers that it merged, with no merge commit.
setup_merge_commit_absent() { gh_state '.mergeLeaves = "MERGED"'; }

setup_auto_delete() { gh_state '.autoDelete = true'; }

setup_pr_ready_fails() { gh_state '.fail["pr ready"] = "HTTP 502: Bad Gateway"'; }

# --------------------------------------------------------------------------- other claims

# bob_claims <branch> <touches> [date]: Bob's claim, in his clone alone. RIVAL is its branch
# and RIVAL_SHA the claim commit.
bob_claims() {
  [ -d "$BOX/bob" ] || make_clone bob "$BOB"
  git -C "$BOX/bob" switch -q --no-track -c "$1" origin/main
  GIT_COMMITTER_DATE="${3:-2026-01-02T03:04:05Z}" git -C "$BOX/bob" commit -q --allow-empty \
    -m 'claim: retries after a 429' -m 'Scope: Retry storm.' -m "Touches: $2" -m 'Split: No'
  set_var RIVAL "$1"
  set_var RIVAL_SHA "$(git -C "$BOX/bob" rev-parse HEAD)"
}

setup_rival() {
  bob_claims fix/api-429-retry-storm 'src/*' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  push_branch "$BOX/bob"
}
setup_rival_dormant() { bob_claims fix/api-429-retry-storm 'src/*' 2020-01-01T00:00:00Z; push_branch "$BOX/bob"; }
setup_rival_abandoned() {
  setup_rival
  git -C "$BOX/bob" commit -q --allow-empty -m 'abandoned: superseded by feat/api-rate-limiting'
  push_branch "$BOX/bob"
}
setup_rival_same_name() { bob_claims "$(get_var BRANCH)" 'src/*'; push_branch "$BOX/bob"; }

# A branch from before the workflow: work, and no claim commit.
setup_rival_no_claim() {
  make_clone bob "$BOB"
  git -C "$BOX/bob" switch -q --no-track -c api-retries origin/main
  commit_file "$BOX/bob" src/retry.txt 'retry' 'retry after a 429'
  push_branch "$BOX/bob"
}

# Bob's push reaches origin after Alice has looked and before hers does: her pre-push hook
# makes it.
push_bob_inside_alices() {
  cat > "$BOX/alice/.git/hooks/pre-push" <<EOF
#!/bin/sh
unset \$(git rev-parse --local-env-vars)
exec git -C '$BOX/bob' push -q origin HEAD
EOF
  chmod +x "$BOX/alice/.git/hooks/pre-push"
}
setup_rival_at_push()       { bob_claims fix/api-429-retry-storm 'src/*'; push_bob_inside_alices; }
setup_rival_at_push_later() { bob_claims fix/api-429-retry-storm 'src/*' 2037-01-01T00:00:00Z; push_bob_inside_alices; }
setup_same_name_at_push()   { bob_claims "$(get_var BRANCH)" 'src/*'; push_bob_inside_alices; }

setup_local_branch() { git -C "$BOX/alice" branch -q --no-track "$(get_var BRANCH)" origin/main; }

setup_one_branch_clone() {
  git -C "$BOX/alice" config remote.origin.fetch '+refs/heads/main:refs/remotes/origin/main'
}

setup_push_refused() {
  printf '#!/bin/sh\necho "not today" >&2\nexit 1\n' > "$BOX/remotes/widget.git/hooks/pre-receive"
  chmod +x "$BOX/remotes/widget.git/hooks/pre-receive"
}

# A hook that puts a ticket number in front of every subject.
setup_rewriting_hook() {
  cat > "$BOX/alice/.git/hooks/commit-msg" <<'EOF'
#!/bin/sh
{ printf 'ABC-1 '; cat "$1"; } > "$1.new" && mv "$1.new" "$1"
EOF
  chmod +x "$BOX/alice/.git/hooks/commit-msg"
}

# --------------------------------------------------------------------------- one identity, two checkouts

# Alice is in a worktree on no branch, as an agent starting a task is.
setup_empty_worktree() {
  git -C "$BOX/alice" worktree add -q --detach "$BOX/trees/rate limiting" origin/main
  set_var CWD "$BOX/trees/rate limiting"
}

setup_work_pushed() {
  commit_file "$(here)" src/bucket.txt 'a token bucket' 'feat: add the token bucket'
  push_branch "$(here)"
}

# The branch is checked out in a second worktree, and Alice is there.
setup_second_worktree() {
  git -C "$BOX/trees/rate limiting" switch -q --detach
  git -C "$BOX/alice" worktree add -q "$BOX/trees/second" "$(get_var BRANCH)"
  set_var CWD "$BOX/trees/second"
}

# Back to the worktree that claimed it, and the second one is gone.
setup_first_worktree() {
  set_var CWD "$BOX/trees/rate limiting"
  if [ -d "$BOX/trees/second" ]; then git -C "$BOX/alice" worktree remove "$BOX/trees/second"; fi
  git -C "$(here)" switch -q "$(get_var BRANCH)"
}

setup_from_primary() { set_var CWD "$BOX/alice"; }

setup_claimant_set() { echo 'AGW_CLAIMANT=loop-a' >> "$BOX/env"; }
setup_claimant_unset() {
  grep -v '^AGW_CLAIMANT=' "$BOX/env" > "$BOX/env.new"
  mv "$BOX/env.new" "$BOX/env"
}
