# Starting New Work

## 0. What you can do after reading this

**You can say whether the work you want to do is already on somebody's branch, and claim it so that the next person's check finds you.** The branch list is the registry: there is no board to maintain. Stop before the first line of feature code; [`finishing-work.md`](finishing-work.md) takes over after the last. [`README.md`](README.md) §1 routes to the other development documents.

### The fast path — run the script

```bash
./scripts/claim.sh                                     # sections 1-2: reports, changes nothing
./scripts/claim.sh --claim feat/api-rate-limiting \
  --scope "Token-bucket rate limiting per API key." \
  --touches "src/api/limits.*, src/api/middleware.*" \
  --split "yes - the admin dashboard is separable"     # sections 3-4: compares, claims, pushes, compares again
```

```powershell
.\scripts\claim.ps1
.\scripts\claim.ps1 -Claim feat/api-rate-limiting -Scope "..." -Touches "src/api/limits.*" -Split yes
```

| Flag | What it does |
|---|---|
| `--subject "..."` | The claim commit's subject. The branch name supplies it otherwise |
| `--base <branch>` (`-Base`) | An alternate base, per §4.3 |
| `--acknowledge <branch,...>` (`-Acknowledge`) | Goes ahead over an overlap the user has seen and decided on. It accepts only branches this run flagged, and the claim commit records it |
| `--draft-pr` (`-DraftPr`) | Opens a draft pull request holding the claim |
| `--dry-run` (`-DryRun`) | Prints the commands without running them |

**What the bare run guarantees.** It creates no branch, no commit and no file, and changes nothing on the remote. It *does* update your remote-tracking refs, which is what makes its answers true.

**What it deliberately will not do.** It compares paths and prints what every claim says. Whether two claims are the same work under different names is §2's judgement, and stays yours. **It has no override flag**, for the reason [`finishing-work.md`](finishing-work.md) §0 gives.

**Run §1 to §4 by hand only when the script cannot run** — it does not start, or it ends on an error of its own because of the machine it is on, and prints no `Stop:` line. After a `Stop:`, never perform the same operation by hand: report the stop and wait. The exit code is 0 where the report ran or the work is claimed, 1 for a stop, 2 for a usage error, and 3 where the work is claimed and the draft pull request is left for you to open. A flag is spelled in full: an abbreviation, an unknown flag, a word that belongs to no flag and a flag left without its value are usage errors.

---

## 1. Before you check anything

Four preconditions. If any fails, stop and resolve it before §2.

- [ ] **Working tree is clean.** `git status --porcelain` returns nothing.
- [ ] **Your view of the remote is current.** `git fetch --prune origin`. Everything below reads `origin/main`, which only `fetch` moves; a stale local `main` is fine, and `git status` will not tell you it is stale.
- [ ] **`origin` is reachable.** If the fetch failed, everything below is unreliable.
- [ ] **`gh auth status`** — optional here, required for [`finishing-work.md`](finishing-work.md). It enables check 4 in §2. If it is not installed, see [`setting-up.md`](setting-up.md) §3.3.

If the working tree is dirty, **stop and ask the user what to do with those changes.** Do not stash them, do not commit them alongside unrelated work, do not switch branches over them.

Where this document says `main`, read the `DEFAULT_BASE` in `scripts/workflow.conf` if your project sets one.

---

## 2. The check — is this already being worked on?

Run all six; none is optional. `scripts/claim.*` with no flags runs checks 1 to 5 and prints what they find. The search for a keyword in check 5, and check 6, are yours.

**1. List every branch, newest first, with its owner.**

```bash
git for-each-ref --sort=-committerdate refs/remotes/origin \
  --format='%(refname:short) | %(committerdate:relative) | %(authorname)' \
  | grep -vE '^origin(/HEAD)? \| '
```

```
origin/feat/api-rate-limiting | 6 hours ago | Sam Rivera
origin/main                   | 2 days ago  | Alex Chen
```

The `grep` drops `origin/HEAD`, which git shortens to `origin` or to `origin/HEAD`. It is a pointer to the default branch, not a claim.

**2. Read the claims.** For any branch that looks even loosely related, its claim commit is the first commit off `origin/main`:

```bash
git log origin/main..origin/<branch> --reverse --format='%an <%ae>%n%ad%n%n%B' | head -40
```

This is the owner, the date, and the `Scope`, `Touches`, `Split` and `Claimant` fields. A branch whose last commit's subject starts `abandoned:` is not a live claim.

**3. Check file-level overlap.**

```bash
git diff --stat origin/main...origin/<branch>
```

Two branches editing the same file are in conflict whatever their names say.

**4. Check open and draft pull requests.**

```bash
gh pr list --state open --json number,title,headRefName,author,isDraft
```

If `gh` is not installed, skip this and say so, and point the user at [`setting-up.md`](setting-up.md) §3.3. Every open PR has a remote branch that check 1 surfaced; what you lose is the review status and the draft flag.

**5. Check whether it is already done.**

```bash
git log origin/main --oneline -30
git log --all --oneline -i --grep='<keyword>'
```

**6. Check whether it already exists in the code.** Grep the working tree for the feature's key identifiers — function names, type names, config keys. A partial implementation is itself an overlap signal.

### Judge overlap by meaning, not by string match

Branch names will not match. Ask instead: *would these two branches edit the same code?*

| Your task | Existing branch | Overlap? |
|---|---|---|
| `feat/api-rate-limiting` | `fix/api-429-retry-storm` | **Yes** — the retry storm is what rate limiting answers. Same code path, same bug |
| `feat/editor-copy-paste` | `feat/editor-undo-redo-stack` | **Yes** — both add commands to the same command stack |
| `feat/billing-invoice-pdf` | `feat/search-fuzzy-match` | **No** — different subsystems, no shared files |
| `feat/pricing-tiers` | `feat/hot-reload-config-files` | **Probably** — pricing tiers are one of the config files being made hot-reloadable. Ask |

When you are unsure, treat it as overlap.

### Dormant branches

No commits for 14 days or more means dormant, not free.

### Branches from before the workflow

A branch created before this repository adopted these documents has no claim commit, so check 2 has nothing to read. Judge it by its name, its author from check 1, and its files:

```bash
git diff --stat origin/main...origin/<branch>
```

A branch merged but never deleted reads as a claim. It is merged when either of these lists it:

```bash
git branch -r --merged origin/main                        # landed by a merge commit
gh pr list --state merged --head <branch> --json number,url   # landed by a squash
```

A merged branch is not overlap. Report it to the user as one its owner can delete; never delete it yourself.

---

## 3. What you found → what you do

| What the check found | What happens |
|---|---|
| Nothing related | Claim it — go to §4 |
| A branch doing the same thing | **Stop.** Report owner, scope and age. Recommend the user picks up something else |
| A branch touching the same files, different goal | **Stop.** Report it. Recommend the user agrees a boundary with the owner before either of them starts |
| A large branch your work is a slice of | **Stop.** Report it. Recommend the user asks the owner to split the slice off |
| An open PR that supersedes this | **Stop.** Report the PR. Recommend reviewing it rather than rebuilding it |
| Already merged into `main`, or partly built there already | **Stop.** Show the commits or the existing code. Establish what is actually missing before building anything |
| A dormant branch (14+ days) | **Stop.** Report it. Recommend the user asks the owner before adopting or abandoning it |

> **On any "Stop": create no branch, write no code, check out nothing. Report, recommend, and wait for the user to decide.**

The user may say "proceed anyway" — that is their call to make.

### Never, under any circumstances

- Commit to a branch you did not create
- Rebase, amend, force-push, rename or delete a branch you did not create
- Push to `main`

### Report in this format

```
Overlap: origin/feat/api-rate-limiting
Owner:   Sam Rivera <sam@example.com>
Claimed: 3 days ago  (last commit: 6 hours ago)
Scope:   "Token-bucket rate limiting on the public API, per key."
Files:   src/api/limits.*, src/api/middleware.*
Why:     your task also needs to change src/api/middleware.*

Recommendation: <one sentence>
Contact:        Sam Rivera — agree a boundary before starting
```

---

## 4. Claiming the work

You are here because the check came back clear.

**`scripts/claim.* --claim` performs §4.3 to §4.5, and the comparison in §4.7.** Do §4.1 and §4.2 first, then run it. The commands below are for a script that cannot run, per §0.

### 4.1 Size it before you name it

A branch is days of work, not weeks. If you cannot describe the outcome in one sentence, it is too big — split it, and claim only the first slice.

**A cleanup, retirement or deletion pass over existing code or documents is its own claim**, never a rider on a branch that came to do something else. Bundled into a feature branch, a deletion is not reviewed.

### 4.2 Name it

```
<type>/<short-description>
```

| Type | For |
|---|---|
| `feat` | New capability |
| `fix` | Something is broken |
| `spike` | Time-boxed investigation, expected to be thrown away |
| `docs` | Documentation only |
| `chore` | Tooling, CI, dependencies, repo hygiene |

`BRANCH_TYPES` in `scripts/workflow.conf` holds this list; `scripts/finish.*` builds the pull-request title from it.

Lowercase, hyphen-separated. **Name the outcome, not the area.**

```
bad:  feat/api                    area, not outcome — nobody can judge overlap from this
bad:  feat/improvements           says nothing at all
bad:  feat/sam-branch-2           tells the next person nothing
good: feat/api-rate-limiting
good: feat/editor-undo-redo-stack
good: fix/api-429-retry-storm
good: spike/websocket-transport
```

### 4.3 Branch from `origin/main`

```bash
git fetch origin
git switch -c feat/api-rate-limiting origin/main
```

Branch from `origin/main`, not from your local `main`, and the form above also works in a git worktree, where `main` cannot be checked out.

**If `git switch -c` cannot find `origin/main`, stop.** The fetch did not do what you think it did. Do not branch from local `main` instead.

Keeping local `main` current is hygiene, not a precondition, and only possible where `main` is not checked out elsewhere:

```bash
git switch main
git pull --ff-only origin main
```

`--ff-only` fails loudly if local `main` has drifted; if it fails, stop and ask rather than retrying without the flag.

When you are reading a file to decide something rather than to edit it, `git show origin/main:<path>` is the spelling that does not depend on local `main`.

### Alternate base branches

`ALT_BASES` in `scripts/workflow.conf` names any long-lived branch that work may target instead of `main` — a prototype branch that never merges to `main`, for instance. Work destined for one branches from it and merges back into it:

```bash
git fetch origin
git switch -c spike/websocket-transport origin/<alternate-base>
```

`scripts/finish.*` reads which base a branch was cut from, and refuses to guess when it cannot tell. With `ALT_BASES` empty, this section does not apply. Everything else in this document applies unchanged.

### When `main` is the release branch

Where work lands on `develop` and `main` is released from it, `BASE_BY_PREFIX` in `scripts/workflow.conf` maps the hotfix prefix to `main`, as in `hotfix:main`. A hotfix branches from `main`, and everything else from `develop`:

```bash
git switch -c hotfix/login-crash origin/main
git switch -c feat/api-rate-limiting origin/develop
```

The prefix decides the base. `scripts/finish.*` stops a branch cut from one of these but named for the other, before it merges anything into it.

### 4.4 Write the claim commit

An empty commit whose body declares what you are doing. **Its subject starts `claim: `, lowercase**, and the body carries the fields below. `scripts/finish.*` reads the first commit off the base as the claim, and refuses a branch whose first commit does not start `claim:`.

```bash
git commit --allow-empty \
  -m "claim: rate limiting on the public API" \
  -m "Scope: Token-bucket rate limiting per API key, with 429 responses and a Retry-After header." \
  -m "Touches: src/api/limits.*, src/api/middleware.*" \
  -m "Split: Yes - the admin dashboard for limits is separable." \
  -m "Claimant: sam@example.com#3f9a1c07"
```

In PowerShell the same command works with a backtick (`` ` ``) as the line-continuation character, or with every argument on one line. Keep each `-m` value on a single line and it behaves identically in every shell.

Each `-m` becomes its own paragraph, so the claim reads back cleanly under check 2. Each field is read by a later check:

| Field | Who reads it | What it holds |
|---|---|---|
| `Scope` | Check 2, and the pull-request body | One or two sentences |
| `Touches` | Check 3 | Your best guess at the files |
| `Split` | §3 | `Yes`/`No`. Whether the next person should ask you for a slice or back off entirely |
| `Claimant` | `scripts/finish.*`, before it lands or deletes the branch | Which checkout made the claim |

**`Claimant` tells apart agents that share one git identity.** `scripts/claim.*` uses `AGW_CLAIMANT` where that variable is set, and otherwise writes `<user.email>#<8 hex digits>` once to the file `agw-claimant` in the worktree's own git directory. The file is never committed, and every worktree and every clone has its own. An agent whose checkout is rebuilt between sessions needs `AGW_CLAIMANT` set to one fixed value.

In a claim written by hand the line is optional. Without it, `scripts/finish.*` judges the branch by its author alone. With it, the value has to be the one this checkout holds:

```bash
cat "$(git rev-parse --git-dir)/agw-claimant"
```

### 4.5 Push immediately

```bash
git push -u origin feat/api-rate-limiting
```

An unpushed branch is invisible to check 1.

**If the push is rejected because the branch exists, stop.** Someone claimed that exact name first, and their claim stands. Never run the `git pull` that git suggests: it merges your claim into a branch you did not create.

### 4.6 Tell the user

```
Claimed: feat/api-rate-limiting
Pushed:  origin/feat/api-rate-limiting
Scope:   Token-bucket rate limiting per API key.
No overlapping branches or open PRs found.
```

### 4.7 Two claims at the same moment

Two people who both ran §2 before either pushed find nothing, and git accepts both branches. Look again after the push: fetch, and compare with every branch that arrived since you looked.

```bash
git fetch --prune origin
git for-each-ref --sort=-committerdate refs/remotes/origin --format='%(refname:short) | %(committerdate:relative)'
```

A branch that touches the same files is a **Stop**: report both claims to the user and wait. One of the two gives way:

1. Where both branches have an open pull request, the lower number keeps the claim.
2. Otherwise the earlier claim commit keeps it, by its committer date: `git log -1 --format=%ct <claim commit>`.
3. Where the two dates are the same second, the claim commit with the lower SHA keeps it.

The side that gives way retires its own branch, with either of:

```bash
git push origin --delete <its branch>
```

```bash
git commit --allow-empty -m "abandoned: superseded by <the other branch>"
git push origin <its branch>
```

**The side that keeps the claim tells the other, and waits.** The other run can have finished before this one's push was visible, so its owner may not know. Never retire their branch for them.

### How `scripts/claim.*` compares paths

It compares your `--touches` with each live claim's `Touches` and with the files each branch changes. **Every doubt is an overlap.**

- Case is ignored, `*` matches `/` as well, and a directory covers everything under it.
- `?`, `[...]`, `{...}` and `...` are read as `*`.
- An entry holding a blank is compared whole and word by word. One in which no word looks like a path overlaps everything.
- A note in parentheses is ignored, and `nothing` or `none` overlaps nothing.
- A claim with no `Touches` and no changed file overlaps everything.

A dormant branch is compared like any other. A branch whose content is already on its base, and one that is abandoned, are not.

### When `scripts/claim.*` stops

Each stop says whether the run already changed anything. **Report it to the user and wait**; the last column says what settles it.

| It says | Cause | What to do |
|---|---|---|
| `git <version> is too old: this script needs 2.38 or newer`, or `git's version could not be read` | The first `git` on `PATH` is older than 2.38, or answers with no version | Upgrade it: [`setting-up.md`](setting-up.md) §3.1 |
| `the working tree is not clean` | Uncommitted changes exist | Ask the user what they are for, per §1 |
| `this clone does not fetch every branch of origin` | A single-branch clone, which cannot see the other claims | `git remote set-branches origin '*'`, then re-run |
| `git fetch could not reach origin`, or `git fetch --prune origin failed` | The fetch failed | Act on what git said, then re-run. Where it adds `after the push`, the claim is pushed and has not been compared: do §4.7 by eye before any work |
| `origin/<base> does not exist` | The base `scripts/workflow.conf` names is not on the remote | Correct `DEFAULT_BASE`, `ALT_BASES` or `BASE_BY_PREFIX` there |
| `the claimant file does not hold a usable claimant` | `agw-claimant` was edited into something that is not one word | Restore the value from the `Claimant:` line of a branch claimed there, or delete the file where there is none |
| `your git identity is not set` | `user.name` or `user.email` is empty | Set both: [`setting-up.md`](setting-up.md) §3.2 |
| `origin/<branch> already exists`, or `there is already a local branch called <branch>` | The name is taken | Read what the branch holds. If the work is the same, it is §3's |
| `this work overlaps a claim that is already on origin` | A live claim, printed above the stop with the reason, covers the same files. It may have arrived after your bare run | §3 decides. Where the user has seen each one and goes ahead, add `--acknowledge "<branch,...>"` to the same run |
| `--acknowledge names a branch this run did not flag` (exit 2) | The name matches no overlap on this run | Remove it. It only answers an overlap that this run found |
| `the claim commit was refused`, or `does not read back as it was written` | A commit hook refused or rewrote it. Nothing is pushed | Exempt subjects that start `claim:` from the hook, drop the local branch as the stop says, and claim again |
| `someone claimed this exact name a moment ago` | Another push of the same name arrived first | Their claim stands. Drop the local branch as the stop says, and never `git pull` |
| `git push failed` | The push failed and `origin` has no such branch, so the name is not the cause | Act on what git said |
| `origin could not be read just before the push`, or `to say whether the claim arrived` | `git ls-remote` failed | Read `git ls-remote origin refs/heads/<branch>` once origin answers, before any work |
| `origin/<branch> is not the claim this run pushed` | Someone deleted or replaced the branch after the push | Find out who, before any work |
| `possible simultaneous claim` | An overlapping claim arrived while this one was being made. Both are printed, with the side that keeps the work | §4.7 |
| `gh pr create failed` | The claim is pushed, and the draft was refused | The claim stands. Act on what gh printed, or leave the pull request to `scripts/finish.*` |

---

## 5. While the work is in progress

- **Push at least once a day.** It keeps your claim current and your work backed up.
- **Merge `origin/main` into your branch as it moves, not just at the end.** `git fetch origin` then `git merge origin/main`. A branch that meets a fortnight of drift at once meets it as one large conflict, often in hunks someone else wrote, which is a **Stop** in [`finishing-work.md`](finishing-work.md) §3. Merge, never rebase. On a branch off an alternate base, the upstream is `origin/<alternate-base>`.
- **If scope grows past the claim, update the claim.** An empty follow-up commit is enough.
- **If you abandon a branch, say so.** A dead claim blocks people as effectively as a live one. Delete the branch, or push an empty commit whose subject starts `abandoned:`, which `scripts/claim.*` reads as retired.
- **Re-run §2 if you return after a week away.**

---

## 6. If you already started on `main`

```bash
git switch -c feat/<name>       # your commits come with you
git log --oneline -5            # confirm your commits are here
git switch main
git reset --hard origin/main    # only safe once the line above confirmed it
git switch feat/<name>
```

Then pick up from §4.4 — you owe a claim commit and a push.

If uncommitted changes are also in play, stop and ask.

---

## 7. Rules for agents

- [ ] Run §2 before writing any code — every time, including for changes that look small
- [ ] Never commit directly to `main`
- [ ] On any Stop condition, report and wait. Do not proceed on your own judgement
- [ ] Never modify a branch you did not create — no commits, rebases, amends, force-pushes, renames or deletions
- [ ] Never force-push anything
- [ ] Never `git stash`, reset or discard a user's uncommitted work to make a checkout possible — ask
- [ ] If `git fetch` fails, say so. Never report "no overlap found" from a stale remote
- [ ] Always tell the user the branch name you created and confirm that you pushed it
- [ ] Write the claim commit before writing feature code, not after
- [ ] After a `Stop:` from the script, report it and wait. Never perform the same operation by hand
- [ ] Never `--acknowledge` an overlap the user has not seen and decided on
- [ ] After a rejected push, never `git pull`

---

## 8. What is deliberately not here

- **Merging, conflict resolution, pull requests and getting work onto `main`** — [`finishing-work.md`](finishing-work.md)
- **What to read once the work is claimed** — the code-conventions and documentation-conventions documents [`README.md`](README.md) §1 routes to
- **Commit message conventions beyond the claim commit** — the pull-request title and body are [`finishing-work.md`](finishing-work.md) §4's
