# Finishing Work

## 0. What you can do after reading this

**You can take a finished branch onto `main` as one squashed commit without destroying it on the way, and stop at every point where the next command would.** Start after the last line of feature code. [`README.md`](README.md) §1 routes to the other development documents.

Where this document says `main`, read the base branch `scripts/finish.*` resolves: `DEFAULT_BASE` in `scripts/workflow.conf`, or an alternate base per [`starting-new-work.md`](starting-new-work.md) §4.3.

### The fast path — run the script

Sections 1 to 7 are the steps the script runs. Three commands, in order, and you never touch `main`:

```powershell
.\scripts\finish.ps1                                    # sections 1-2: reports, changes nothing
.\scripts\finish.ps1 -Pr -Testing "what you ran"        # sections 3-4: updates, pushes, opens the PR
.\scripts\finish.ps1 -Merge                             # sections 5-6: verifies, squashes, cleans up
```

```bash
./scripts/finish.sh
./scripts/finish.sh --pr --testing "what you ran"
./scripts/finish.sh --merge
```

Add `-DryRun` / `--dry-run` to any stage to print the commands without running them; every line it prints says what a real run does, and none of it reports an action as taken. `-Cleanup` / `--cleanup` is the recovery path if a merge landed but cleanup did not: it confirms the branch is yours and its content is on the base, per §6, then deletes the remote branch, the worktree and the local branch. `--branch <name>` (`-Branch`) names the branch when you are not on it. `--sha <commit>` (`-Sha`) is optional: the script checks that commit is on the base and reports it, and never takes it as proof that the branch landed. A file the bare run flagged that the branch means to include is acknowledged on the `--pr` run with `--acknowledge <path,...>` (`-Acknowledge` in PowerShell), and an added line it flagged as a possible secret with `--acknowledge "secret:<path>:<line>"`; it accepts only what that run flagged, and writes what you acknowledged into the pull-request body where a reviewer sees it. A project stop that needs a human assertion is answered with `--declare <name,...>` (`-Declare`), per §2 check 5.

**Every stop names the section of this document that explains it**, and says whether this run already changed anything — `Nothing was changed`, or the commands under `Already done in this run`, which are not undone. A stop, a `Not yet:` and a usage error go to stderr, and the report to stdout. The exit code is 0 where the stage completed, 1 for a stop, 2 for a usage error and 3 for not yet. A flag is spelled in full: an abbreviation, an unknown flag, a word that belongs to no flag and a flag left without its value are usage errors.

**Run sections 1 to 7 by hand only when the script cannot run** — it does not start, or it ends on an error of its own because of the machine it is on, and prints no `Stop:` line. After a `Stop:`, never perform the same operation by hand: report the stop and wait. Where a stop, or its row in §8, prints a command, that command is the route and not a way round it.

**What the bare run guarantees.** It creates no commit, no branch and no pull request; it deletes nothing; it changes no local branch, no working tree and nothing on the remote. It *does* update your remote-tracking refs, which is what makes its answers true.

**What it deliberately will not do.** It will not judge your diff, run your tests, resolve a merge conflict, or decide whether a change a project scan stopped on was intended. **It has no override flag — no `-Force`, no `-Yes`, no `--skip-checks` — and nobody adds one**, because permission systems match on command prefixes: the moment `-Merge` is approved, `-Merge -Force` is approved too.

Two places where the script differs from the literal commands below:

- It does not pass `--delete-branch` to `gh pr merge`. That flag deletes the *local* branch before the work is confirmed on the base, which §9 forbids. The script deletes the remote branch with `git push origin --delete` after confirming.
- It resolves the base branch from `scripts/workflow.conf` rather than assuming `main`. Where it cannot tell which base a branch belongs to, it refuses and asks.

**After any change to `scripts/finish.*`, rehearse it on a throwaway branch from the primary checkout and from a worktree.** Only the second exercises the worktree removal path.

---

## 1. Before you open anything

`scripts/finish.*` needs git 2.38 or newer and stops on anything older, at every stage: [`setting-up.md`](setting-up.md) §3.1.

Five preconditions. If any fails, stop and resolve it before going further.

- [ ] **Working tree is clean.** `git status --porcelain` returns nothing.
- [ ] **Your view of the remote is current.** `git fetch --prune origin`. If the fetch fails, stop.
- [ ] **You are on the branch you are finishing.** `git rev-parse --abbrev-ref HEAD`
- [ ] **You created this branch.** The claim commit's author is you: `git log origin/main..HEAD --reverse --format='%an <%ae>' | head -1`. Where the claim has a `Claimant:` line, its value is also this checkout's: `cat "$(git rev-parse --git-dir)/agw-claimant"`
- [ ] **`gh` is installed and authenticated.** `gh auth status` — see [`setting-up.md`](setting-up.md) §3.3 if not.

If the working tree is dirty, **stop and ask the user what to do with those changes.** Never stash them, never sweep them into the commit, never switch branches over them.

If the branch is not yours, stop. Report the owner and wait.

**The author and the claimant are both checked, at every stage.** Several agents sharing one git identity all pass the author check, and only the checkout that made the claim passes the second. A claim with no `Claimant:` line is judged by its author alone. [`starting-new-work.md`](starting-new-work.md) §4.4 says where the value comes from.

**Taking a branch over** from another checkout of the same person is the user's decision, once they know nobody is working on it. Make this checkout that claimant by writing the value the stop prints to this worktree's `agw-claimant` file:

```bash
printf '%s\n' '<the Claimant: value>' > "$(git rev-parse --git-dir)/agw-claimant"
```

The file holds one claimant, so branches claimed as the previous one stop matching. A branch another person claimed is not taken over this way: the author check still stops it.

**A branch created before this repository adopted these documents** has no `scripts/finish.*` and no claim commit. Its owner merges the base in first, which brings the scripts, then passes the scope on every stage:

```bash
git merge origin/main
./scripts/finish.sh --scope "what this branch does"
```

Without `--scope` the script stops at `the first commit on this branch is not a claim commit`.

---

## 2. Is it actually finished?

Run all of it and report what you found before opening anything. The bare run also says how far the branch is behind its base, where a merge conflicts, and which commits are not pushed. Each is a finding: a predicted conflict is §3's to resolve.

**1. Does the work match the claim?**

```bash
git log origin/main..HEAD --reverse --format='%B' | head -20
```

If the scope changed while you worked, add an empty follow-up commit updating it *before* opening the PR, so the claim and the PR tell the same story.

**2. Is every changed file one you meant to change?**

```bash
git diff --stat origin/main...HEAD
```

Read the whole list. Editor config, a lockfile, a stray `.env`, a file you opened to look at and reformatted.

**3. Read your own diff.**

```bash
git diff origin/main...HEAD
```

Looking for: debug scaffolding, commented-out blocks, `TODO: remove before merge`, print statements, hardcoded local paths, secrets or tokens, and unrelated formatting churn burying the real change.

**4. Do the checks pass locally?** Run the project's check command, `CHECK_COMMAND` in `scripts/workflow.conf`:

```bash
./scripts/check.sh          # scripts\check.ps1 on Windows
```

Do not open a PR you already know is red.

**5. Did you change a file that needs a decision?** `scripts/finish.*` reports these and gates the `--pr` run on them.

**What the script looks at, on every repository:**

| Finding | Matches | Gate |
|---|---|---|
| `credentials` | `.env`, `*.pem`, `*.key`, `id_rsa*`, `*.p12`, `*.pfx`, in any case | `--acknowledge` |
| `editor or OS` | `.vscode/`, `.idea/`, `*.swp`, `.DS_Store`, `Thumbs.db`, in any case | `--acknowledge` |
| `lockfile` | the file names in `LOCKFILES`, case-sensitive | `--acknowledge` |
| `repo-governing` | the patterns in `GOVERNING_PATHS`, case-sensitive | `--acknowledge` |
| `binary file` | an added file `.gitattributes` marks `binary` | `--acknowledge` |
| `debug scaffolding` | the content of an added line matching the built-in leftover pattern or `SCAFFOLDING_PATTERN`, case-sensitive, outside the shipped `scripts/finish.*`, `setup.*` and `env-capabilities.*` | none — a finding only |
| `behind the base` | commits on `origin/main` the branch does not hold, and the files `git merge-tree` predicts a merge conflicts in | none — a finding only, on the bare run |
| `not pushed` | commits not on `origin/<branch>`, or a branch `origin` does not have | none — a finding only, on the bare run |
| `large diff` | more changed lines than `LARGE_DIFF_LINES` | none — a finding only |
| `possible secret` | an added line that assigns a quoted literal to a name holding `secret`, `token`, `passwd`, `password` or `api_key`, in any case: 16 characters or more from letters, digits and `_+/=.-`, with a letter and a digit among them. In `.env*`, `*.ini`, `*.properties` and `*.cfg` files the value needs no quotes | `--acknowledge "secret:<path>:<line>"` |
| a credential in an added line | a private key header, or a vendor's token prefix with a token's length after it: GitHub, AWS, Google, Slack, Anthropic, OpenAI, Stripe, GitLab and npm. A line that also matches `possible secret` is this one alone | **a stop, with no flag.** Remove it, per §8 |

**What a project adds.** `scripts/finish-project.sh` and `scripts/finish-project.ps1`, when present, run the project's own scans after these. A project scan that needs a human assertion stops unless the run declares it by name with `--declare <name>`, and the declaration is written into the pull-request body. `--declare` refuses any name no scan asked for on that run, so it cannot pre-authorise a stop that has not fired. `scripts/finish-project.sh.example` carries the contract.

If a project scan stopped and the change was not intended, the branch changed something you did not think you were touching. That is a stop-and-investigate, not a declaration.

**6. Did you change what a script, a check or a procedure does?** If the diff changes what `scripts/*` does, what a check catches, what a stop condition is, or what a step in a procedure is, then the document under `docs/development/` that states it is wrong — edit it in place **in this pull request**. [`README.md`](README.md) §5 is the rule.

- **A finding, not a stop, and no script checks it.** The reviewer reads the diff against [`README.md`](README.md) §6.

---

## 3. Bring your branch up to date with `main`

```bash
git fetch origin
git merge origin/main
```

**On a branch off an alternate base, substitute `origin/<alternate-base>` for `origin/main` here and everywhere below.**

### Merge, never rebase

Never rebase, and never force-push: a rebase needs a force-push, which can destroy work existing nowhere else. §5 squashes the branch anyway, so `main` stays linear.

### If there are conflicts

`git merge --abort` is the answer the moment you are unsure, and it is the one recovery this step needs. Confirm it landed before you act on it: `git rev-parse -q --verify MERGE_HEAD` prints a SHA while a merge is in progress and nothing once one ends. An abort that fails — on Windows a process holding one of the files open is enough — leaves the merge in progress and the working tree part way through it.

| Situation | What happens |
|---|---|
| Merge is clean | Continue to §4 |
| Every conflicting hunk is one where you can state what both sides intended, and the resolution keeps both | Resolve it, then **show the user the resolution before committing it** |
| A conflicting hunk whose other side you cannot explain | **Stop.** Report the file, the hunk and who wrote the other side, and wait |
| Conflicts you cannot resolve with confidence | **Stop.** `git merge --abort`, report, wait |
| Conflicts in a binary, generated, scene or asset file | **Stop.** These do not merge. One side wins and that is a human decision |

Never resolve a conflict by picking whichever side looks more complete, and never with `git checkout --ours`/`--theirs` or by taking one side of a file whole. After resolving, read `git diff origin/main...HEAD` and confirm every line the other side added is in the result.

**What `scripts/finish.*` does here.** A merge that exits non-zero is not by itself a conflict: a hook that refuses the merge, histories with nothing in common, a merge driver and local changes the merge would overwrite all fail with no file conflicted. The script reads `git diff --name-only --diff-filter=U` and says which it has. Where files conflict it names each one and who wrote the other side; where none do it leaves git's own output as the evidence and names no cause. It then aborts, reads `MERGE_HEAD`, and says the branch is unchanged only where the abort succeeded and no merge is in progress. It stops either way, and it attempts the abort once. §8 has the rows for a merge that fails without conflicting and for an abort that does not restore the branch.

---

## 4. Open the pull request

```bash
gh pr create --base main --title "<type>: <outcome>" --body "..."
```

The title uses the same `<type>: <outcome>` shape as the branch name, with a type from `BRANCH_TYPES`.

**A branch off an alternate base targets that base, not `main`:** `gh pr create --base <alternate-base>`. Check the base before you create, not after.

The body mirrors the claim commit:

```
Scope:    Token-bucket rate limiting per API key, with 429 responses and a Retry-After header.
Touches:  src/api/limits.ts, src/api/middleware.ts (+218 -11)
Testing:  the check script passes; burst and refill tests added.
Notes:    Bucket size left as a named constant - tuning is a follow-up, not this branch.
```

`Touches` is the **actual** file list from `git diff --stat`, not the guess in the claim. `Testing` says what you ran, not what you believe. `Notes` carries anything a reader would otherwise have to reconstruct — deliberate omissions, follow-up work, decisions that could reasonably have gone the other way. The script adds what you acknowledged and what you declared.

**If `gh` cannot run here**, the `--pr` run merges the base in and pushes, then prints the title and body and exits 3. Open the pull request with those values: by hand at the `pull/new/<branch>` URL git prints, or, in an agent session with GitHub tools, with those tools. The web form is not a reason to skip §2. Where `origin` is not on a GitHub host `gh` is logged in to, `scripts/env-capabilities.*` says so, and `--merge` stops naming that as the cause. It reads an SSH host alias, such as `git@github-work:<owner>/<repo>`, through `ssh -G`.

**Draft PRs.** Use `--draft` for work you want visible but not landable. A draft tells the next person's [`starting-new-work.md`](starting-new-work.md) §2 check 4 that the work exists *and* that it is not finished. A `--pr` run without `--draft` marks your own draft ready with `gh pr ready`, after it pushes and refreshes the body. `scripts/claim.* --draft-pr` opens such a draft with the claim.

### Wait for checks and review

Between `--pr` and `--merge` the pull request is with its checks and its reviewers.

1. **Read the state.**

   ```bash
   gh pr checks
   gh pr view --json reviewDecision,mergeStateStatus
   ```

2. **Where a review is required, ask for it and wait.** `REVIEW_REQUIRED` means nobody has approved the pull request, and `CHANGES_REQUESTED` that a reviewer wants something different.
3. **Make the changes a reviewer asks for on the branch**, commit them, and run `--pr` again. It pushes them and refreshes the body. Then ask the reviewer to look again: a push can dismiss an approval.
4. **Go to §5 once the checks pass and the review it needs is in.** While a check is running `--merge` exits 3, required check or not: run it again later.

GitHub decides whether a review is required, from the branch protection or ruleset on the base. Where it blocks the merge, `--merge` reads the checks first, and with none running or failing it stops and names the missing review. Where it does not, `--merge` goes ahead without one, and does not read a `CHANGES_REQUESTED`: the user decides whether to wait.

Never approve a pull request to get your own work past this step, and never merge with `gh pr merge --admin`.

---

## 5. Merge it

```bash
gh pr checks
gh pr merge --squash --delete-branch
```

Where branch protection is unavailable, enforcement is script-side: `scripts/finish.*` refuses on any failing check, and a hand-run `gh pr merge` does not.

**Squash, always.** Every commit on your branch becomes one commit on `main`; `main` reads as one entry per piece of work, and stays linear.

**A `gh pr merge` that succeeds is not proof of a merge.** Where the base has a merge queue, or auto-merge is on, it only hands the pull request over. `scripts/finish.*` reads the state back: where the pull request is still open it says so, deletes nothing and exits 3, and `--cleanup` finishes the job once it lands.

Set the squash commit message deliberately: title `<type>: <outcome>` matching the PR, body carrying the `Scope` line. Left alone, `gh` concatenates every commit message on the branch, claim commit included.

### What can go wrong here

| Situation | What happens |
|---|---|
| GitHub reports the PR has conflicts | Back to §3. **Do not** resolve conflicts in the GitHub web editor |
| A check is failing | Fix it on the branch and push. Never merge red |
| A required review is missing, or a reviewer asked for changes | Back to §4 *Wait for checks and review* |
| The PR is not yours | **Stop.** Never merge or close a PR you did not open |
| It is urgent and pushing straight to `main` would be faster | **Stop.** There is no situation in this document where that is the answer |

### Release and back-merge, when `main` is released from `develop`

Where `BASE_BY_PREFIX` maps a hotfix prefix to `main` ([`starting-new-work.md`](starting-new-work.md) §4.3), two merges move work between the long-lived branches. `scripts/finish.*` performs neither: it refuses to run on a base branch. A maintainer the user names performs them, each through a pull request, **with a merge commit, never a squash**.

1. **Release.** Open `develop` into `main`, and merge it once its checks pass:

   ```bash
   gh pr create --base main --head develop --title "release: <version or date>" --body "<what is in it>"
   gh pr merge <number> --merge
   ```

2. **Back-merge, after every hotfix lands on `main`.** Open `main` into `develop` the same way, with `--head main --base develop`, and merge it with `--merge`.

| Situation | What happens |
|---|---|
| The release or back-merge pull request has conflicts | **Stop.** Report the files and wait for the maintainer. Never resolve them on `main` or `develop` directly |
| Anyone proposes squashing a release or a back-merge | **Stop.** Merge commits only |

---

## 6. Clean up locally

```bash
git switch main
git pull --ff-only origin main
git log --oneline -3
git branch -D feat/api-rate-limiting
```

Confirm your squashed commit is on `main` before deleting anything. `git branch -d` refuses after a squash merge because the squashed commit has a new SHA; once the log shows it, `-D` is correct.

`--delete-branch` in §5 removed the remote branch, and that is the step that retires your claim. A merged branch left on the remote reads as an active claim to the next person running [`starting-new-work.md`](starting-new-work.md) §2.

### What `scripts/finish.*` proves before it deletes

`--merge` and `--cleanup` both delete the branch, and both prove all of this first. Any one that fails is a stop, before the primary checkout is switched, a worktree is removed or a branch is deleted.

1. **The branch is yours**, by the author and claimant checks in §1, read on the local tip and on `origin`'s. A branch from before the workflow is judged by the author of its first commit off the base, and needs no `--scope` here. A branch the base already contains has no claim commit to read, so it stops.
2. **`origin` answers.** A remote branch whose state cannot be read is not treated as gone.
3. **The content of the local tip is on `origin/main`**: merging it there changes nothing, and none of its commits takes back work `origin/main` holds.
4. **The same of the remote tip**, where `origin` has the branch.

It compares content because a squash gives the work a new SHA, and it ignores the repository's merge drivers, so a driver that keeps one side cannot pass for work that landed. It reads each tip again immediately before deleting it. `git push --delete` carries no expected commit, so a push that arrives during the delete itself is not caught.

**Run `--cleanup` from the worktree that claimed the branch.** The claimant is that worktree's own, so `--cleanup --branch <name>` from the primary checkout, or from any other worktree, stops with `this branch was claimed from another checkout` even where the work has landed: cleanup also removes the branch's worktree, and another agent may be sitting in it. Run from its own worktree, the script leaves that directory before removing it. Where the worktree is gone, its claimant went with it: take the branch over per §1. A branch claimed under `AGW_CLAIMANT` is cleaned up from any checkout with the same value set.

### If you were working in a git worktree

The block above does not run there: `main` is checked out in the primary checkout, and nothing depends on local `main` being current.

From the worktree, confirm the work landed against the remote-tracking ref:

```bash
git fetch origin
git log --oneline -3 origin/main
```

Then leave the worktree, and finish from the primary checkout:

```bash
git worktree remove <path-to-worktree>
git branch -D feat/api-rate-limiting
```

A worktree cannot remove itself, and git will not delete the branch you have checked out. Leave it in the shell you are typing in, not only in the script: a directory any process is sitting in does not delete on Windows, and git empties the worktree and deregisters it before it finds that out. What survives is a directory, and §8 has the row for it.

Local `main` catches up the next time anyone runs the block at the top of this section from the primary checkout.

---

## 7. Tell the user

```
Merged:  feat/api-rate-limiting -> main
PR:      #12 (squashed, 4 commits -> 1)
Files:   src/api/limits.ts, src/api/middleware.ts (+218 -11)
Checks:  2 check(s) passed
Cleanup: remote branch deleted, local branch deleted, main up to date
```

Plain ASCII arrows and hyphens: `scripts/finish.*` prints this block verbatim, and PowerShell 5.1's console encoding makes non-ASCII output unreliable. The `Cleanup` line is assembled from what happened, so a skipped step says so — `main not updated (primary checkout is on chore/other)`.

Each note names what the repository holds after the step, not what the step set out to do. A branch the remote retires before the delete reaches it reads as `remote branch already gone`, a branch deleted by hand before a `--cleanup` run reads as `local branch already gone`, and a step whose outcome the script cannot read names the read it is missing — `remote branch not deleted (origin unreadable)`.

Under `--dry-run` each note names what a real run does instead — `remote branch would be deleted`, `worktree would be removed`, `main would be brought up to date`, `local branch would be deleted`. A step the dry run reads the answer to keeps its note either way: a branch already off the remote reads as `remote branch already gone` in both.

---

## 8. When it has already gone wrong

Almost everything in git is recoverable, provided you stop before doing the second thing.

**You committed to `main` by accident.** [`starting-new-work.md`](starting-new-work.md) §6. Do not improvise a fix.

**You merged the wrong branch.** Revert it on a new branch and open a PR for the revert: `git revert -m 1 <merge-sha>`. Never `reset --hard` a `main` that has been pushed — that breaks the repository for everyone who has pulled it.

**You force-pushed something.** Stop touching the branch immediately and tell the team. The old commits are in `git reflog` on whichever machine created them; reflog expires and clones do not share it.

**You deleted an unmerged branch.** The SHA is recoverable from `git reflog`, or from the GitHub PR page if one exists. Act before the next `git gc`.

**You are not sure what you did.** `git reflog` shows every position HEAD has held, including ones no branch points at. Read it before running anything else, and if the situation involves someone else's work, ask before acting.

### When `scripts/finish.*` stops

| It says | Cause | What to do |
|---|---|---|
| `git <version> is too old: this script needs 2.38 or newer`, or `git's version could not be read` | The first `git` on `PATH` is older than 2.38, or answers `git --version` with no version | Upgrade it: [`setting-up.md`](setting-up.md) §3.1 |
| `git will not read a repository here` | `git rev-parse --git-dir` failed, and git's own line above the stop says which reason: no repository at this path, or a checkout git refuses — `detected dubious ownership`, which a container, a sandbox and a network or cloud-synced path all produce | Act on what git said. Where it names dubious ownership, run the `git config --global --add safe.directory <path>` line git prints with it |
| `git fetch could not reach origin` | The fetch failed, and `origin` does not answer `git ls-remote` either | Fix the connection and re-run. Every check reads remote-tracking refs, and one against a stale remote answers with an authority it has not earned |
| `warning  git fetch could not update <remote>` (a warning, not a stop) | Another remote in this checkout does not fetch — a fork keeps its `upstream` here. The run reads `origin` alone and goes on | Fix that remote's URL, or remove it with `git remote remove <name>` |
| `git fetch --prune origin failed` | The fetch failed while `origin` answers a read, so the connection is not the cause | Act on what git said above the stop, then re-run |
| `workflow.conf: SCAFFOLDING_PATTERN …` (exit 2) | The pattern is not valid, or holds a form the bash and PowerShell scripts read differently | Rewrite it with what the comment above the key in `scripts/workflow.conf` allows |
| `the working tree is not clean` | Uncommitted changes exist in exactly one place | Decide what they are for and commit or remove them yourself. The script never stashes them |
| `you did not create this branch` | The claim commit's author is not your git identity. Every stage checks it, `--cleanup` included | Tell the owner it looks ready, and wait. If the base the stop names is wrong, re-run with `--base <branch>` instead |
| `this branch was claimed from another checkout` | The claim commit's author is you, and its `Claimant:` is not this checkout's: another agent, another worktree or another clone made it. `--cleanup` from the primary checkout after working in a worktree stops here too | Run the script from the worktree the stop names. Where that worktree is gone, or the user decides to take the branch over, §1 *Taking a branch over* |
| `origin/<base> does not exist` | The resolved base is not on the remote, usually because `origin/HEAD` is unset and the base is not `main` | Set `DEFAULT_BASE` in `scripts/workflow.conf` |
| `cannot tell which base branch this branch targets` | Two candidate bases are equally distant from `HEAD`, and the script does not guess | Say which: `--base <branch>` (`-Base` in PowerShell). See [`starting-new-work.md`](starting-new-work.md) §4.3 |
| `some changed files need a decision` | A path or an added line from the §2 check 5 table was flagged | Look at each one. A `secret:<path>:<line>` entry that is a credential is removed and rotated, never acknowledged. Add the ones that belong to the same `--pr` run with `--acknowledge "<path,...>"`, spelled as the stop lists them. The stop lists them and does not write that command for you |
| a project scan stops, naming a `--declare` value | `scripts/finish-project.*` found a change that needs a human assertion | If intended, re-run with `--declare <name>`. If not, investigate before anything else |
| `--declare names something no scan asked for` (exit 2) | The declared name matched no stop on this run | Remove it. A declaration only answers a stop that fired |
| `--acknowledge names a path this run did not flag` (exit 2) | The entry matches nothing this run flagged. A `secret:` entry holds a line number, which moves when the file changes | Copy the entries from the bare run's list. A path holding a comma cannot be named: rename the file |
| `an added line looks like a credential` | An added line holds a private key header or a vendor's token | Remove it, and rotate it if it was ever pushed. Removing it in a new commit leaves it in the branch's history: ask the user how to get it out, and never force-push. No flag clears this stop |
| `this repository has workflows but the pull request has no check runs` | CI is configured and produced nothing | Broken CI, not a green branch. Do not merge; report it |
| `checks none configured on this repository - nothing was verified` (a finding, not a stop) | The checkout carries no `.github/workflows` tree | Expected on a repository without CI. On one that has CI, it means the workflow is missing: stop and report it |
| `you are on <base>` | The checkout is on a base branch, not on a claimed branch | Claim the work per [`starting-new-work.md`](starting-new-work.md) §4, or §6 there if you already committed to the base |
| `the first commit on this branch is not a claim commit` | The first commit off the base does not start `claim:`, or the base resolved wrongly | Check the resolved base on the `base` line. If it is right and the branch predates the workflow, pass `--scope "<what it does>"` on every stage |
| `the merge failed without conflicting` | `git merge origin/<base>` exited non-zero and no file is conflicted: a hook that refused the merge, histories with nothing in common, a merge driver, or local changes the merge would overwrite | Read git's own output above the stop, act on what it names, then run `--pr` again |
| `git merge --abort did not end the merge` (at §3) | `MERGE_HEAD` is set after the abort, so the merge is in progress and the working tree holds part of it | Read `git status` on the branch, then end the merge yourself: `git merge --abort`. The script attempts it once and goes no further |
| `git merge --abort failed, and no merge is in progress` (at §3) | The abort exited non-zero and `MERGE_HEAD` is unset, so what the working tree holds is what git left in it | Read `git status` and decide what those changes are before running anything else |
| `pull request #<n> was opened by <login>, not by you` | The branch has an open pull request, and its author is not the login `gh` reports. `--pr` reads this before it merges or pushes anything | Never change a pull request you did not open. Tell its author what you have, and wait |
| `a pull request already exists for this branch and its state is <state>` | The branch's pull request is merged or closed. `--pr` reads this before it merges or pushes anything | A merged one: finish with `--cleanup`. A closed one: ask the user before reopening it |
| `gh pr create failed` | `gh` refused after the branch was pushed | Read gh's message above the stop. The branch is pushed, as `Already done in this run` lists; fix the cause and re-run `--pr` |
| `gh pr ready failed for pull request #<n>` | The branch is pushed and the body refreshed, as `Already done in this run` lists, and `gh` could not mark your draft ready | Act on what gh printed above the stop, then re-run `--pr`. `--merge` stops on a draft |
| `opened the pull request but could not read it back` | `gh pr create` succeeded, as `Already done in this run` lists, and the `gh pr view` after it failed or answered nothing | Do not open another. Read the pull request once `gh` answers, then continue from §5 |
| `there is no pull request for this branch` | `--merge` ran before `--pr` opened one | Run `--pr` first |
| `gh could not read the pull request for this branch` | `gh` failed for a reason it names, such as `origin` not being a GitHub host | Act on what gh said. Where no GitHub route exists, land the branch through the remote's own review and run `--cleanup` |
| `pull request #<n> is waiting for an approving review` | GitHub reports the merge as `BLOCKED` and the review decision as `REVIEW_REQUIRED` | Tell the user who needs to review it, and wait. Re-run `--merge` once it is approved |
| `a reviewer asked for changes on pull request #<n>` | GitHub reports the merge as `BLOCKED` and the review decision as `CHANGES_REQUESTED` | Read the review, make the changes on the branch, run `--pr`, and ask the reviewer to look again |
| `GitHub reports the merge state as BLOCKED`, or `as DIRTY` | A rule on the base is not satisfied, and neither a review nor a check that has reported is the cause: an unresolved conversation, or a required check that has not started. `DIRTY` is a conflict | For `BLOCKED`, read the pull request page, which names the rule, then report it and wait. For `DIRTY`, §3 |
| `the title of pull request #<n> cannot be used as the squash subject` | The title on GitHub is empty or holds a double quote, which PowerShell 5.1 cannot pass to `gh` intact | Change the title with `gh pr edit <n> --title "<type>: <outcome>"`, then re-run `--merge` |
| `gh could not read your GitHub login` | `gh api user` returns no login: a token without the `read:user` scope, a lapsed SSO authorisation, or an error from GitHub. The author check compares that login against the pull request's author, and the script never guesses it | Act on what gh said, then `gh auth status`. Authenticate again where that is the cause: [`setting-up.md`](setting-up.md) §3.3 |
| `this stage needs a route to GitHub, and there is none` | No usable `gh`: `origin` is not on a GitHub host `gh` is logged in to, or this is a cloud session without one | Follow the route the stop prints |
| `this branch was cut from origin/<a>, but resolves to origin/<b>` | The branch carries commits of one long-lived branch that its resolved base lacks: a hotfix cut from `develop`, or a feature cut from `main` | If it belongs on `<a>`, re-run with `--base <a>`. If it belongs on `<b>`, it was cut from the wrong branch: report it and wait |
| `note  ALT_BASES lists <branch>, which origin/<default> contains` (a note, not a stop) | `ALT_BASES` names a branch the default merges from, so no branch can be told apart by it | Move it to `BASE_BY_PREFIX` in `scripts/workflow.conf` |
| `no commit in this repository is named <sha>` | The squashed commit resolves to nothing: a truncated or mistyped `--sha` (`-Sha` in PowerShell), or a commit this repository has never held | Read the SHA off `git log --oneline origin/<base>` and re-run, or leave `--sha` out: cleanup does not need it |
| `the squashed commit is not on origin/<base>` | The commit `--sha` or the pull request names exists and the base does not contain it: the work landed on another base, or not at all | If the work targets another base, re-run with `--base <branch>`. Otherwise report it and wait |
| `<branch> holds work that is not proven to be on origin/<base>` | Cleanup read commits, listed in the stop, whose content the base does not hold: committed or pushed after the merge, or never merged. The base editing the same lines after the work landed reads the same way | Land new work through its own pull request. Where every listed commit did land, have someone read `git diff origin/<base>...<branch>`, and delete the branch by hand once they have |
| `<branch> holds a claim and no work` | No commit on the branch changes a file, so there is nothing whose landing can be shown | If the claim is abandoned, delete the branch by hand |
| `cannot tell who created this branch` | The base already contains the branch's tip, so no claim commit is left off the base to read the owner from | If the base the stop names is wrong, re-run with `--base <branch>`. If the branch is yours, `git branch -d <branch>` deletes it |
| `there is no branch called <branch>, here or on origin` | Cleanup already finished, or the name is mistyped | Check the name with `git branch --all` |
| `<branch> is a base branch` | `--cleanup` was given a branch work lands on | Name the feature branch with `--branch <name>`. The script never deletes a base branch |
| `origin could not be read to say whether it still has <branch>` | `git ls-remote` failed, so the remote branch may hold commits this checkout has not seen | Fix the connection and re-run |
| `origin/<branch> holds a commit this checkout does not have` | The branch was pushed to after the fetch, or this clone's fetch configuration leaves it out | `git fetch origin <branch>`, then re-run `--cleanup` |
| `the local branch <branch> moved while this was running`, or `the remote branch` | A commit arrived between the proof and the delete, and that branch was not deleted | Re-run `--cleanup`, which reads the new commits |
| `Not yet: pull request #<n> was accepted for merging, and has not merged` (exit 3) | `gh pr merge` succeeded and the pull request is open: a merge queue or auto-merge holds it. Nothing is deleted | Wait for it to land, then run the `--cleanup` line the message prints. Do not run `--merge` again. If the queue drops it, report that |
| `gh could not read pull request #<n> back after the merge command` | `gh pr merge` succeeded, as `Already done in this run` lists, and the `gh pr view` after it failed for the reason it names above the stop. Whether it merged is not known | Act on what gh said, then look at the pull request. Once it has merged, finish with `--cleanup --branch <branch>` (`-Cleanup -Branch` in PowerShell) |
| `pull request #<n> is <state> after the merge command, not MERGED` | `gh pr merge` succeeded and the pull request is neither merged nor open | Report it and wait. Nothing is deleted |
| `the pull request merged but GitHub did not report a merge commit` (after the merge) | The squash merge went through, and `gh` answered with no merge commit in it | Confirm the squashed commit is on `git log --oneline origin/<base>` and finish with `--cleanup --branch <branch>` |
| `<base> could not be fast-forwarded, and it has not drifted` (after the merge) | Local `<base>` is still on `origin/<base>`'s history, so the fast-forward failed on the working tree, for the reason in git's message above the note — a file it cannot write, held open by a process or read-only | Close whatever holds that file, or clear its read-only flag, then `git merge --ff-only origin/<base>` from the primary checkout |
| `worktree not removed - it is locked` (after the merge) | Another tool owns that worktree's lifecycle, such as an agent session | Leave it through that tool. Otherwise `git worktree unlock <path>` from the primary checkout first. The script does not unlock it for you |
| `worktree could not be removed` (after the merge) | The worktree holds modified or untracked files, and git will not delete them | Look at what is in it. Commit or remove it, then `git worktree remove <path>` from the primary checkout |
| `worktree emptied, but its directory is still there` (after the merge) | Git removed the checkout and deregistered the worktree, then could not delete the directory, because a process is sitting in it | Leave that directory in every shell that is in it, look at what the directory still holds, then delete it with `rmdir <path>`. `git worktree remove` no longer applies: it is not a worktree |
| `remote branch <branch> could not be deleted - it still reads as a claim` (after the merge) | The delete ran, and `origin` lists the branch after it | Delete it from a session that reaches `origin`: `git push origin --delete <branch>`. Until it is gone, [`starting-new-work.md`](starting-new-work.md) §2 reads it as an active claim |
| `origin could not be read to say whether it is still there` (after the merge) | `git ls-remote` failed: no route to the host, an expired credential, or an error from GitHub | Read it yourself: `git ls-remote origin refs/heads/<branch>`, and delete the branch if it is there |
| `local branch <branch> was not deleted` (after the merge) | The ref is still there after `git branch -D`, which refuses a branch checked out in a worktree this run left in place | Act on the worktree row above, then `git branch -D <branch>` from the primary checkout |

---

## 9. Rules for agents

- [ ] Run §2 in full and report the findings **before** opening a PR
- [ ] After a `Stop:` from the script, report it and wait. Never perform the same operation by hand
- [ ] Never push directly to `main`
- [ ] Never force-push. Never `git rebase`. `--force-with-lease` is not an exception
- [ ] Bring branches up to date with `git merge origin/main`, never by rebasing
- [ ] Never merge or close a pull request you did not open
- [ ] Never open or merge a pull request that targets a different base than the branch was cut from (§4)
- [ ] Never resolve a conflicting hunk whose other side you cannot explain — stop and report it
- [ ] Never resolve a conflict with `--ours`/`--theirs` or by taking one side of a file whole
- [ ] Never resolve a conflict in a binary, generated, scene or asset file — stop and report it
- [ ] Show the user any conflict resolution before committing it
- [ ] Never `git branch -D` until `git log` has confirmed the work is on `main`
- [ ] Never stash, reset or discard uncommitted work to make an operation possible — ask
- [ ] Never merge with checks failing, or past a review GitHub requires
- [ ] Never `--declare` a change you did not intend, and never `--acknowledge` a path or a line you did not look at
- [ ] If `git fetch` or a `gh` command fails, say so. Never report success from a failed or stale command
- [ ] Always give the user the PR URL and the §7 report block

---

## 10. What is deliberately not here

- **Release, tagging and versioning** — no document in this set owns these
- **CI configuration** — what the checks *are* is your workflow files and the check command; this document holds only the rule that they are green
- **Commit message conventions beyond the PR title and the claim commit**
- **Long-lived branches** other than the default, the alternate bases and the `BASE_BY_PREFIX` bases in `scripts/workflow.conf`
- **Hotfix procedure** beyond its base — a hotfix is a branch through this same procedure, landing on `main` where `BASE_BY_PREFIX` maps its prefix there (§5)
