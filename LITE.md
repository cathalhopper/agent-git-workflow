## Claiming and landing work

Several agents work in this repository at once. The branches on `origin` are the list of what is taken.

**Before the first edit, look for overlap.** Read each branch's claim and the files it changes:

```bash
git fetch --prune origin
for b in $(git for-each-ref --format='%(refname:short)' refs/remotes/origin | grep / | grep -vE '^origin/(HEAD|main)$'); do
  echo "== $b"; git log --reverse --format='%an, %ar: %B' "origin/main..$b" | head -8; git diff --stat "origin/main...$b"
done
```

**Then claim, with an empty commit, and push it at once:**

```bash
git switch --no-track -c feat/api-rate-limiting origin/main
git commit --allow-empty -m "claim: rate limiting on the public API" \
  -m "Scope: Token-bucket rate limiting per API key." -m "Touches: src/api/*" -m "Split: No"
git push -u origin HEAD
```

Run the overlap check again after the push: someone may have claimed at the same moment. Land the branch as a squash-merged pull request.

1. Check for overlap before writing code. On any overlap, stop and ask.
2. Never commit or push directly to `main`.
3. Never force-push, and never rebase. Bring a branch up to date with `git merge origin/main`.
4. Never change a branch you did not create, and never merge a pull request you did not open.
5. Never resolve a conflict whose other side you cannot explain, or in a file that does not merge.
6. Never stash or discard someone's uncommitted work to make a command possible.
7. Never delete a branch until `git log origin/main` shows the work landed.
8. Never report "all clear" from a failed or stale `git fetch`.

From [agent-git-workflow](https://github.com/cathalhopper/agent-git-workflow), whose scripts do these checks for you.
