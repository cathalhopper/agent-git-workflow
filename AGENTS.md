# agent-git-workflow

**This file governs changes to this repository only.** If you were asked to install this workflow into another repository, nothing below applies: follow `ADOPTING.md`, and the file you copy is `templates/AGENTS.md`.

This repository is a template other projects copy. Everything under `docs/development/`, `scripts/` and `templates/` lands in someone else's repository unedited, so none of it may name this repository or any one project. Project-specific material lives only under `examples/`.

## Before changing any file in this repository

**Follow `docs/development/starting-new-work.md` as written**: check for overlap, then claim the work with a named branch and a claim commit before the first edit. Run it with `scripts/claim.sh` or `scripts/claim.ps1`, and report and wait on a `Stop:`.

## Before releasing a version

**`WORKFLOW_VERSION` in `scripts/workflow.conf`, the copy in `examples/`, and the newest heading in `CHANGELOG.md` are one number.** They change in one commit, and the check command compares them.

## Before landing any change

**Follow `docs/development/finishing-work.md` as written, and run it with `scripts/finish.sh` or `scripts/finish.ps1`.** If the script prints `Stop:`, report the stop and wait, and never perform the same operation by hand. That document's manual steps are only for a script that cannot run at all.

## Before changing a document

- **Read `docs/development/README.md`.** Every document under `docs/development/` is written to its §2 standard and reviewed against its §6 list.
- **The root `README.md` and `LITE.md` are exempt from that standard.** They are written for a person deciding whether to adopt this, so they explain, compare and give reasons. Every claim in them is still true of the code on `main`.
- **A section number a script cites is kept**, or every citation to it changes in the same commit. §2 of that README has the grep that lists them.

## Before changing a script

- **The bash and PowerShell halves behave identically.** A change to `finish.sh` is a change to `finish.ps1`, and the same for every pair.
- **Never add an override flag** to `claim.*` or `finish.*` — no `--force`, `--yes` or `--skip-checks`. The header of `finish.sh` says why.
- **Every command that changes state goes through `run` in `claim.sh` and `finish.sh`, and `Invoke-Mutating` in `claim.ps1` and `finish.ps1`.** Each header lists them, and the list is kept complete.
- **A change to what a script does updates the document that states it**, in the same commit.

## Before committing

**The subject is a conventional commit that names the change**: `fix(cleanup): verify branch content before deleting`, not `fix: cleanup bug`. `CONTRIBUTING.md` has the types.


This repository's check command is `bash .github/check.sh`. Run it wherever `finishing-work.md` says to run `CHECK_COMMAND` or `scripts/check.sh`. It runs both parsers, the grep that proves nothing project-specific leaked, and every other invariant this repository states, and its summary names each step.

**A change under `scripts/` or `tests/` also runs the behavioural tests** in both shells. They run the finish scripts against throwaway repositories, and CI runs them on every platform the scripts support. `tests/README.md` has the commands, and how to add a scenario for the behaviour you changed.
