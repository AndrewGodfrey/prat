---
name: ready-for-user-review
description: Invoke at the end of the turn where you complete coding for the active unit of work,
  and tests are green — this is the agent's own transition, not a user request. Also use when picking
  up a plan already in ready-for-user-review state (see "Review mode").
---

The "active plan" is the plan file most relevant to this session — infer from context, or ask if
unclear.

## Marking ready-for-user-review

At the end of the turn where the active unit's coding is done and tests are green, verify before
recording the transition — once the user starts reviewing, further changes from these checks cost
a second review pass:

1. **Public repo check.** If any changes in this unit touch a public repo (prefs, prat), invoke
   `/check-prat-layers`.
2. **Wrap list + inline requirements.** Work through the plan's "## Wrap list" section (near the
   top of the active plan) if present, and any requirement stated in the unit's own step body/bodies
   (e.g. "Conclude with `/review-changes`"). Fix anything found, and re-verify tests are still green.
3. **Commit proposals** (not in a `branch-review` run, where you commit as you go). Load `working-with-git`; its
   "Commit messages" section decides the messages and the split. Write the proposals into the unit's step body,
   under a `Commit proposals:` line: per commit, a repo, a message, and the files it takes, by repo-relative path.
   List every file, the plan's own working notes included, rather than ending with "the rest": another session
   may have uncommitted work in the same repo, and an explicit list keeps it out. Where one repo gets several
   commits (e.g. refactoring separated from a behavior change), each lists its own files. A split may divide one
   file's hunks between commits; say so loosely ("part of `foo`") and `/wrap` works out which hunks go where. Show
   the proposals in the hand-off too. The user may change them in
   review, by editing them or asking you to.
4. Record the transition:
   ```powershell
   . "$home/prat/lib/agents/PlanState.ps1"
   Set-PlanState -PlanFile <active plan> -State ready-for-user-review
   ```
5. Invoke `/reflect` — implementation lessons, captured now while the implementation context is
   loaded. (After that, review of the current step may continue in the current session, or may start in a new session).
6. **In a `branch-review` run, continue in this same turn**: invoke `/wrap` yourself to close the
   unit and move to the next step, rather than stopping for Review mode below — see `plan-format`'s
   workflow section for why.

## Review mode

In `tick-tock` and `step-review`, once a unit is ready-for-user-review, the user reviews and/or
manually tests it. Expect a user-directed pass that isn't written in the plan, typically including
one or more of: bug reports (investigate; fix immediately if small, report back otherwise), edits
made directly by the user, change requests (cleanup, refactoring — including pre-existing issues
that only surface during this pass — or even additional features in the same unit), test-coverage
work (including pre-existing gaps), and plan additions. The user may stage and commit some changes
while keeping others under review/test.

Do not push toward `/wrap`. Only the user closes a unit — an explicit approval (e.g. "lgtm") or
invoking `/wrap` themselves.

Before starting additional work connected to the unit (a requested change, a bug fix), first write
at least a one-line description of it into the relevant step's body in the plan. When the work isn't covered by the
step's commit proposals, update them as part of it.
