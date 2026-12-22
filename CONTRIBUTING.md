# Contributing

This repository uses its own workflow. [`AGENTS.md`](AGENTS.md) has the rules for changing it, for people as well as agents.

## 1. Claim it first

See what is taken, then claim yours before the first edit:

```bash
./scripts/claim.sh
./scripts/claim.sh --claim fix/short-outcome --scope "What it does." --touches "scripts/finish.*" --split no
```

A fork's branches are not visible to that check. If you cannot push here, open a draft pull request early and put `Scope:` and `Touches:` in its description.

## 2. Change both shells

`scripts/finish.sh` and `scripts/finish.ps1` behave identically, and so does every other pair. Change them together, with the same message text. The bash half runs on macOS's bash 3.2, and the PowerShell half on Windows PowerShell 5.1.

A change in behaviour also changes, in the same commit:

- the document under `docs/development/` that states it
- a row in `tests/scenarios.txt` that fails without it

## 3. Run the checks and the tests

```bash
bash .github/check.sh
bats tests/finish.bats
```

```powershell
Invoke-Pester tests/finish.Tests.ps1 -Output Detailed
```

[`tests/README.md`](tests/README.md) lists what to install and how to add a scenario. The check skips a linter you do not have; CI runs them all.

If a script's output changes, record the demo again with `vhs docs/demo/stop.tape`.

## 4. Write the commit

The subject is a [conventional commit](https://www.conventionalcommits.org/) that names the change:

```
fix(cleanup): verify branch content before deleting
```

Use `feat`, `fix`, `docs`, `test`, `chore` or `spike`. The part in brackets is optional and says which piece changed. Pull requests are squash-merged, so the pull request title follows the same form. `finish.sh` builds the title from the branch type and the claim; pass `--title` to write your own.

A change an adopter would notice gets a line in [`CHANGELOG.md`](CHANGELOG.md).

## 5. Land it

```bash
./scripts/finish.sh
./scripts/finish.sh --pr --testing "what you ran"
```

After the checks and the review, whoever opened the pull request runs `./scripts/finish.sh --merge`. If a script stops, say so on the pull request. Do not do the same thing by hand.
