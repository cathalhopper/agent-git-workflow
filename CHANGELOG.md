# Changelog

Each version is a git tag, `v` and the number. [`ADOPTING.md`](ADOPTING.md#upgrading) says how to move from one to another.

## 0.1.0 - 2026-12-22

The first numbered version.

### Procedures

- Claiming work: check every branch and pull request for overlap, then push an empty claim commit.
- Landing work: review against the claim, merge the base in, open a pull request, wait for checks and review, squash-merge, clean up.
- Setting up a machine, and the standard the documents are written to.
- Work can land on `develop` while `main` is the release branch, or on an alternate base.
- `LITE.md`: the rules alone, to paste into an `AGENTS.md`.

### `scripts/claim.*`

- Reports every claim on `origin`, and makes one after comparing the files each touches.
- Compares again after the push, which catches a claim made at the same moment.
- Writes a `Claimant:` line, so agents that share one git identity can be told apart.

### `scripts/finish.*`

- One script for the report, the pull request, the merge and the cleanup, in bash and PowerShell. It has no override flag.
- Each stop names the cause it read, and says what the run had already changed.
- Cleanup proves that a branch's content is on the base before it deletes anything.
- The secret scan leaves ordinary code alone, and stops on known vendors' tokens.
- `--merge` names a missing review, or one that asks for changes, when GitHub blocks the merge for it.
- With a check still running, `--merge` exits 3, whether or not a ruleset requires the check.
- `--merge` reads the pull request back. If a merge queue or auto-merge only accepted it, nothing is deleted and the run exits 3.
- Usage errors exit 2 in both shells. Flags are spelled in full, and a flag is never taken as another flag's value.
- Stops on a git older than 2.38.

### Adoption

- `ADOPTING.md`, with the questions to ask before copying anything, and how to upgrade.
- `scripts/workflow.conf` holds every project setting, and `WORKFLOW_VERSION`.
- `scripts/finish-project.*` holds a project's own stops, with a worked example under `examples/`.

### Checks on this repository

- `.github/check.sh` checks the invariants the documents state, and lints both shells.
- One table of scenarios runs through both shells on Linux, macOS and Windows.
