# agent-git-workflow

A git workflow for repositories where several coding agents, or people driving them, work at the same time. Two scripts stop them building the same thing twice, and stop finished work being lost on its way to `main`.

<p><img src="docs/demo/stop.gif" width="600" alt="Terminal recording. A second agent runs scripts/claim.sh to claim fix/api-429-retries, touching src/api/client.ts. The script finds Agent A's three-hour-old claim on src/api/*, prints its owner and scope, and ends with: Stop: this work overlaps a claim that is already on origin. Nothing was changed."></p>

**Try it on a repository you already have.** This installs nothing. It fetches, lists what every branch on `origin` is doing, and changes no branch or file:

```bash
git clone https://github.com/cathalhopper/agent-git-workflow.git
cd your-repository
../agent-git-workflow/scripts/claim.sh
```

On Windows the last line is `..\agent-git-workflow\scripts\claim.ps1`. It needs git 2.38, a clean working tree and an `origin` remote.

[How it works](#how-it-works) · [Why not just…?](#why-not-just) · [Known limits](#known-limits) · [Adopting it](#adopting-it) · [What is in it](#what-is-in-it) · [Versions](#versions)

## How it works

The branch list on `origin` is the registry. You claim work by pushing a branch whose first commit is empty and says what you will do and which files you expect to touch. Everyone else's check reads it.

```mermaid
%%{init: {"flowchart": {"wrappingWidth": 420, "rankSpacing": 28, "nodeSpacing": 40}}}%%
flowchart TD
    claim["<b>Claim</b>: claim.sh --claim"] --> work["<b>Work</b>: commit on your branch"]
    work --> report["<b>Report</b>: finish.sh"]
    report --> pr["<b>Pull request</b>: finish.sh --pr"]
    pr --> review["<b>Checks and review</b> on GitHub"]
    review --> merge["<b>Squash-merge</b>: finish.sh --merge"]
    merge --> cleanup["<b>Clean up</b>: in the same run"]

    claim -.-> s1["Stop: another claim touches these files"]
    report -.-> s2["Stop: not your branch, uncommitted<br/>changes, or a credential in the diff"]
    pr -.-> s3["Stop: main conflicts, or a flagged<br/>file is not acknowledged"]
    merge -.-> s4["Stop: a check failed, a required review<br/>is missing, or the branch moved"]
    cleanup -.-> s5["Stop: the branch holds work main does not"]

    classDef stop fill:#ffebe9,stroke:#cf222e,color:#82071e
    class s1,s2,s3,s4,s5 stop
```

```bash
./scripts/claim.sh --claim feat/api-rate-limiting \
  --scope "Rate limiting per API key." --touches "src/api/*" --split no
./scripts/finish.sh                                # reports. Changes nothing
./scripts/finish.sh --pr --testing "what you ran"  # merges main in, pushes, opens the pull request
./scripts/finish.sh --merge                        # verifies, squash-merges, cleans up
```

`claim.ps1` and `finish.ps1` do the same in PowerShell 5.1 and 7, with flags spelled `-Claim`, `-Pr`, `-Testing` and `-Merge`.

A stop says what it found, what to do, and whether the run had already changed anything. It exits 1, and an agent is told to report it and wait. **There is no override flag.** Agent permission systems often match the start of a command, so approving `finish.sh --merge` would approve `finish.sh --merge --force` too.

The procedures behind the scripts are written to be followed exactly, by a person or an agent: [`starting-new-work.md`](docs/development/starting-new-work.md) and [`finishing-work.md`](docs/development/finishing-work.md).

**Want the rules without the scripts?** [`LITE.md`](LITE.md) is a short block to paste into any `AGENTS.md`.

## Is it for you?

It fits a repository where several agents or people work in parallel and land through GitHub pull requests that are squash-merged.

It is more than you need if you work alone, one branch at a time. It does not fit if you rebase shared branches, or need merge commits for ordinary work. With a merge queue, cleanup becomes a step you run yourself.

## Why not just…?

**Branch protection or rulesets?** Use them as well. They protect `main` on the server. They do not see your stashes and uncommitted files, they do not tell you that two branches are doing the same work, and they do not check that a branch's content landed before someone deletes it. A ruleset can cover other branches too, but the rules for who may push to each one are yours to write.

**Hooks or deny rules?** Use them as well. They block a command. They do not land work, so an agent that is denied `git push --force` still has to know what to do instead. A list for Claude Code, in `.claude/settings.json`:

```json
{
  "permissions": {
    "deny": [
      "Bash(git push *--force*)",
      "Bash(git push -f*)",
      "Bash(git push * -f*)",
      "Bash(git push origin main)",
      "Bash(git rebase *)",
      "Bash(git stash *)",
      "Bash(git reset --hard *)",
      "Bash(git clean *)",
      "Bash(gh pr merge *)"
    ]
  }
}
```

Replace `main` with your base branch. For PowerShell, repeat each rule as `PowerShell(...)`. The rules match the command the agent types, not what a script runs, so `finish.sh --merge` still works.

These rules are a guard rail, not a boundary. They match text, so `git -C x push --force` gets past every one of them, and so do `git push origin +branch` and `sh -c '...'`. The syntax follows [Claude Code's permission documentation](https://code.claude.com/docs/en/permissions) as of December 2026. The list has not been run inside Claude Code, and other agents have their own syntax.

**Assigning issues?** That works when all work starts from an issue. Agents often start from a prompt, and an assignee does not say which files are being changed. A pushed branch is visible to every tool that can run `git fetch`.

**A worktree manager?** Worktrees keep two agents out of each other's files. They do not tell either one that the other is building the same thing. The scripts run in worktrees, and removing one is part of cleanup.

## Known limits

**Claims**

- **Two claims made at the same moment are caught, not prevented.** git has no lock across branches. `claim.sh` looks again after its push, and at least one side stops then.
- **The comparison is of file paths.** Two branches doing the same work in different files are listed, not flagged. Someone has to read the list.
- **Forks are not in the registry.** Only branches on `origin` are compared. An open pull request from a fork is listed when `gh` is available, but not compared.
- **Agents that lose their checkout between sessions need `AGW_CLAIMANT`.** Each checkout has its own claimant ID. A rebuilt one gets a new ID, and `finish.sh` then says the branch was claimed from another checkout. Set the variable to one fixed value per agent.
- **Bot identities fail the author check.** If a hosted agent commits the claim under its own name, `finish.sh` run by you stops with `you did not create this branch`.

**Landing**

- **Stacked branches do not work.** `finish.sh` reads the first commit off `main` as the claim, so a branch cut from another branch shows its parent's claim. Once the parent is squash-merged, the child can conflict with its own history. The usual repair is `git rebase --onto`, which the rules ban.
- **A merge queue or auto-merge splits the last step in two.** `--merge` hands the pull request over, sees that it is still open, deletes nothing and exits 3. You run `--cleanup` once it lands. This is tested only against a stand-in for `gh`, not a real queue.
- **You poll for checks.** `--merge` exits 3 while a check is running, and you run it again. It does not wait or watch. A required check that has not started yet can show only as a blocked pull request, which exits 1.
- **Reviews are enforced by GitHub, not by the script.** Where a ruleset requires a review, `--merge` stops and names the missing one. Without such a rule it merges, even if a reviewer asked for changes. This is tested against a stand-in for `gh`, not against a real GitHub ruleset.
- **The pull request stages are GitHub only.** Without `gh`, `--pr` pushes and prints what to open, and `--merge` stops.
- **git 2.38 or newer.** Both scripts stop on an older one.

**Cleanup**

- **It can refuse a branch that did land.** If `main` has since changed the same lines, the script cannot show that the content is there, and stops. Someone reads the diff and deletes the branch by hand.
- **A push during the delete is lost from `origin`.** The script reads the remote branch just before deleting it. A commit pushed between the two goes with the branch, and only the clone that pushed it still has it.

**Secrets**

- **The secret scan is not a secret scanner.** It knows a few vendors' token formats, and quoted values given to names such as `password` or `api_key`. It misses Go's `:=`, typed declarations such as `const password: string = "..."`, values holding characters such as `@` or `!`, and anything under another name. Run a real scanner as well.

**Out of scope:** releases and tagging, your CI configuration, and your code conventions.

## Adopting it

Follow [`ADOPTING.md`](ADOPTING.md), or point an agent at it from the root of your repository. It lists what to ask first, each step with its commands, how to add your own stops, and [how to upgrade](ADOPTING.md#upgrading).

You copy two directories and edit one settings file. You need `gh`, and a repository that allows squash merging.

## What is in it

| Path | What it is |
|---|---|
| [`docs/development/`](docs/development/README.md) | The procedures: claiming work, landing it, and setting up a machine |
| `scripts/claim.*` | Reports and makes claims, in bash and PowerShell |
| `scripts/finish.*` | Reports on, opens, merges and cleans up a branch |
| `scripts/workflow.conf` | The one file you edit: base branches, branch prefixes, check command, flagged files |
| `scripts/finish-project.*.example` | How to add your own stops |
| `scripts/setup.*`, `scripts/env-capabilities.*` | Installs git and `gh`, and reports what this session can do |
| `templates/AGENTS.md` | The entry file an agent reads first |
| [`LITE.md`](LITE.md) | The rules alone, to paste |
| [`examples/tsunami-defence/`](examples/tsunami-defence/README.md) | A worked example: a second base branch, and a project's own stop |
| [`tests/`](tests/README.md) | One table of scenarios, run through both shells on Linux, macOS and Windows |
| `docs/demo/` | The recording above, and the tape that regenerates it |

## Versions

`WORKFLOW_VERSION` in `scripts/workflow.conf` says which version a repository has. [`CHANGELOG.md`](CHANGELOG.md) lists what each one changed. To change this repository itself, read [`CONTRIBUTING.md`](CONTRIBUTING.md).

## Licence

MIT. See [`LICENSE`](LICENSE).
