# Tests

After reading this you can run the claim and finish scripts against throwaway repositories in either shell, and add a scenario for a behaviour you changed.

`scenarios.txt` is one table of setups, commands and expected outcomes. `finish.bats` runs every row through `scripts/finish.sh`, or `scripts/claim.sh` where its arguments start with the word `claim`, and `finish.Tests.ps1` runs the same rows through the PowerShell halves. A row that passes in both is the proof that the two halves behave identically there. `finish.Tests.ps1` also types commands at a prompt, for the arguments a command line cannot pass.

This directory belongs to this repository. It is not part of what `ADOPTING.md` copies.

## Run them

| Needs | Version | For |
|---|---|---|
| git | 2.38 | the fake squash merge |
| jq | 1.6 | the fake `gh` |
| [bats-core](https://github.com/bats-core/bats-core) | 1.13.0 | `finish.bats` |
| [Pester](https://pester.dev) | 5.7.1 | `finish.Tests.ps1`: `Install-Module Pester -RequiredVersion 5.7.1` |

```bash
bats tests/finish.bats
bats tests/finish.bats --filter 'cleanup'
TEST_BASH=/bin/bash bats tests/finish.bats      # macOS's own 3.2, whatever bash is first on PATH
```

```powershell
Invoke-Pester tests/finish.Tests.ps1 -Output Detailed
$env:TEST_ONLY = 'cleanup'; Invoke-Pester tests/finish.Tests.ps1 -Output Detailed
```

The PowerShell run uses bash to build and judge the repositories, on Windows the Git Bash that comes with git. It tests the PowerShell it runs in; `TEST_POWERSHELL` names another.

A failure prints each expectation that did not hold, what the script said, and every call `gh` received. `TEST_KEEP=1` keeps the repositories and prints where they are. `TEST_SCRIPTS_DIR` tests another copy of `scripts/`. `TEST_SHARD=1/3` runs every third scenario, and `TEST_ONLY='^(claim|race)'` the ones whose id matches a regular expression. The commands typed at a prompt run in the first shard, and not under `TEST_ONLY`. Pester's own name filters see `<Id>` rather than the id, and match nothing.

Nothing here reaches GitHub, your git configuration or your `gh` login.

## Add a scenario

1. **Add a row to `scenarios.txt`.** Its header describes each column. Compose the setup from the words in `lib/setups.sh`.
2. **Add a word to `lib/setups.sh`** when no existing one makes the state you need, and to `lib/checks.sh` when the exit code, the `Stop:` line and the state column do not say enough about the outcome.
3. **Run the row in both shells.** Then break the behaviour in a copy of `scripts/`, point `TEST_SCRIPTS_DIR` at it, and see the row fail.

A row whose state is `same` proves more than its exit code. Every ref, working tree, stash, worktree, configuration value and pull request is compared before and after, on origin as well as in the clone. Remote-tracking refs have to be exactly what the run's fetch leaves. A run that says nothing was changed fails when something was, whatever the row expects.

## Pending rows

A `pending` row states the behaviour the scripts are meant to have and do not. It runs every time and is reported as pending, with the reason, while it fails. Once it passes, the build fails until its group is changed to `live`. A pending row whose setup is broken fails the build.

Never mark a row pending to get a build green. A live row that starts failing is a bug in the change, or a behaviour changed on purpose, and then the row changes with it.

## What is where

| Path | Holds |
|---|---|
| `lib/fixture.sh` | Repositories, identities, worktrees and snapshots. Source it from a new test of any script |
| `lib/setups.sh`, `lib/checks.sh` | The words the table is written in |
| `lib/scenario.sh` | Builds a row's repositories and judges its outcome, for both runners |
| `lib/Runner.ps1` | Runs a row from PowerShell |
| `fakes/gh` | The subcommands of `gh` the scripts call, over a JSON file. Any other call fails |
| `fakes/gh-shim.cs` | Compiled to `gh.exe` on Windows, in front of `fakes/gh` |
| `fakes/ssh-local` | Serves the bare repository under a GitHub URL |
