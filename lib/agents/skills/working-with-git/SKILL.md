---
name: working-with-git
description: Use before using git to make state changes, e.g. before using git to commit, checkout,
  rebase, merge, push, pull, stash. Also when drafting or suggesting a commit message, or helping resolve a merge or
  rebase conflict.
---

# Figure out what the user expects

Before choosing how to publish changes, load `pr-workflow` and resolve the effective publication
policy by combining the actual source repository's policy with the user's per-repository policy.
The agent role does not determine whether changes need a PR.
That policy does not grant permission for the git operations governed below.

The user may review, stage, commit, revert or hand-edit any of your changes, at any point (even mid-turn), or do none
of it. Work from the state you find, without remarking on it, and without waiting for or relying on any of those steps.
Leave the staging area as you find it unless an instruction or a commit grant assigns staging to you, since it may
hold their review progress.

## If we're not in a development branch

i.e. we're currently on 'main' or 'master': by default, use git only for reading (git status, git branch, git show,
git log). Don't commit, rebase, checkout, merge, or push without explicit instruction. One standing instruction is a
plan's commit grant (see `plan-format`): under it, `/wrap` commits the unit, on `main` too if the grant names it.

## If we ARE in a development branch

Same default. But if the user asked you to do a series of changes / commits, then commit after each
step. You can assume that if you find yourself in a development branch for the step we're working on,
then committing changes is safe. Still: don't rebase, checkout, merge, or push without explicit
instruction.

When adding or modifying production code in a development branch, run the project's tests before each
commit.

## When you 'git commit'

For the message, see "Commit messages" below. If retrospectively splitting already-written passing code into
several commits, it's okay to do that without running tests on each individual commit — provided tests pass after
the final split.

## When content moves from one file to another

When you create file B whose content comes substantially from existing file A, and A is being
replaced with new content: git can preserve B's history (tracing it back through A) if you
commit this as a rename — even if you wouldn't naturally call it one.

1. `git mv A B` with no content edits and commit it immediately — do this regardless of branch,
   since a pure rename is trivially reviewable and the user can amend it.
2. Content changes (edits to B, new A content, related changes) go in a second commit,
   following the normal rules above for who commits.

## Resolving a merge or rebase conflict

- **A conflict spanning the whole file** usually means the sides store different line endings. Check each stage's
  blob for CRLF before reading the hunks. Merge LF-normalized copies of all three with `git merge-file`, then write
  the result with HEAD's stored endings, so the resolved commit's diff holds only its own change. Report the stray
  endings separately: under `core.autocrlf`, git keeps CRLF in a file the index already stores as CRLF, so it
  persists until someone renormalizes it.
- **Moves and deletions** (added by us, deleted by them): `git ls-files -s <paths>` gives each stage's blob id.
  Matching ids show that a move carried no edits, so the resolution follows whichever side's intent remains. A GUI's
  "take mine/theirs" can't record a deletion (it fails checking out a missing stage); `git rm <paths>` does.
- **Verifying a finished rebase**: `ORIG_HEAD` may not be the pre-rebase tip; take the tip from `git reflog <branch>`.
  `git range-diff` is noisy when paths moved, since whole file sections reorder. A direct check is that the branch's
  combined diff, old base to old tip, equals new base to new tip once moved paths are mapped.

## Commit messages

Whether you commit or only propose a message (as `/ready-for-user-review` does for the unit's commits):

- **One line.** Add a body only for a short list of unrelated small fixes, or a one-line caveat. Leave out the why:
  it belongs in the code (naming, structure, comments) or design docs.
- **`area: verb details`**, imperative, lowercase unless the first word is an identifier, no trailing period. The
  area is the most specific name covering the change, as the user types or reads it: a command or alias (`t`, `d`),
  a skill (`pwsh-coding`), a function or script (`Get-CoverageDetails`), an instruction file by its short name
  (`agent-user`), or a subsystem (`profile`, `coverage`). Join two with `/` (`wrap/land-step`). Leave the area out
  when the change spans the repo, or the verb phrase already names the thing:
  `extract function 'Get-AgentSkillSources'`.
- **Short**: aim for under 80 characters. Drop a word the rest implies: "adopt X" already says X was qualified. Past
  that, join the parts with `, ` or `; `. If it's still hard to fit,
  consider splitting the change into smaller, more focused commits.
- **Name things exactly**, in `'quotes'` or backticks.
- **Describe the outcome, not the mechanism**: `profile: if prat isn't installed on a machine, say so instead of
  throwing`, not `profile: add a Test-Path check`.
- **A plan step's commit** describes the step's outcome, and may use the step's title as a sentence, capitalized.
  Repos the step touched often share one message; a repo whose part is narrower gets its own. A repo's working notes
  (the plan and its done file, other planning or friction notes) ride along in its commit unmentioned, whichever
  step the commit is for.
- **Separate refactoring from behavior changes.** If one repo's changes hold both, propose a message for each, and
  say which files or hunks go in which.
- **Read everything uncommitted**: `git status --short` and `git diff HEAD`, plus untracked files, which `git diff`
  leaves out. The index may hold the user's review progress rather than the commit's boundary. If changes unrelated
  to the step are present, say so, and leave them out of the step's message and its file lists. Another session may
  be working in the same repo, so a commit proposal lists its files rather than taking whatever is uncommitted.

Examples:
```
extract script `GetCoverageScope`
add skill `check-prat-layers`
`t`: don't require `-Focus` if you use `-RepoRoot`
bootstrap: add a 3rd phase, so we can avoid Windows PowerShell earlier
pwsh-coding: in mocks, use $PesterBoundParameters
Get-CoverageDetails: add Cobertura partial-line logic
```
