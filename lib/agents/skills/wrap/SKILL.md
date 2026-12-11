---
name: wrap
description: Close the active plan's current unit once the user has reviewed it, committing it under the plan's
  commit grant. Other transitions and scopes have their own verbs (`/tock`, `/wrap-session`,
  `/land-step`, `/end-plan`). User-invocable only, except in a `branch-review` run, where the agent
  invokes it itself at the close of each step — otherwise do not trigger autonomously.
---

The "active plan" is the plan file most relevant to this session — infer from context, or ask if
unclear. A "unit" is the plan's current-unit pointer — a contiguous run of one or more steps
(`first`..`last`); see PlanState.ps1's header for the design rationale.

This skill closes the active plan's completed unit (at ready-for-user-review): it moves the unit to the done file,
commits it where the plan's commit grant covers, advances the pointer, and always runs /reflect, which at this point
records findings rather than making changes.

`/wrap` never acts on more than the current unit. The other transitions and the larger scopes each have their own
verb, and a session that says "wrap" without one of these names means this skill: the close of one unit.

| Scope | Verb |
| --- | --- |
| a refined unit, approved for implementation | `/tock` — the user's go-ahead at the refine checkpoint |
| a session, with its unit still open | `/wrap-session` — checkpoints the step bodies, leaves the state alone |
| a step whose PR has merged | `/land-step` — moves it from pr-workflow's "In review" to the done file |
| the whole plan | `/end-plan` — runs `/wrap` on the last unit first, then deletes the plan file |

A branch has no verb of its own. In `branch-review` the agent `/wrap`s each step as it goes, and
the branch is reviewed afterwards, then closed by `/land-step` or `/end-plan`.

## 0. Read the state

```powershell
. "$home/prat/lib/agents/PlanState.ps1"
Get-PlanState -PlanFile <active plan>
```

Dispatch on `state`:

## `ready-for-refined-step-review` (or `ready-to-refine`) → misfire guard

The unit is at its refine checkpoint, which `/wrap` doesn't cross. Change nothing, and point the user at `/tock`,
which approves a refined unit.

## `ready-for-user-review` → close the unit

Before any commit or push the close calls for, read the repo's current git state: the user may already have
committed or pushed some of the unit during review.

Load `pr-workflow` to resolve the effective publication policy by combining each source repository's
policy with the user's per-repository policy. Its PR
tracking instructions replace the completed-unit destination below for work awaiting a PR merge.
Work covered by a direct-commit policy uses the done-file destination below.

`/ready-for-user-review` already ran the wrap list and any inline step requirements before recording this
state — don't re-run them here.

- **Move the completed unit.** Cut the unit's step(s) — `first` through `last` — from the active
  plan and prepend them to the start of the corresponding `*_done.md` file, condensed to final
  outcomes — what changed and why, not the task list or how conclusions were reached. Do not leave
  a copy in both files. If the done file doesn't exist yet, create it where the `plan-format`
  skill's "Companion files" section says it lives — not alongside the plan — and add the opening
  pointer line to the plan. The step's commit proposals (written by `/ready-for-user-review`) don't go to the done
  file: drop them, holding them in this session for the commit below.
  - **Match the done file's own heading convention**, not just the active plan's current one — it
    may keep a numbering sequence the active plan stopped maintaining (e.g. older steps numbered,
    newer ones named-only). Check the done file's existing entries and continue that sequence. If
    the active plan itself keeps a one-line index of completed steps, add this unit to it and trim
    the list to the 5 most recent entries — the full list is already in the done file, and every
    session that reads the plan pays for the rest. Keep the numbers on the survivors so they still
    match the done file. If a trimmed line carried an annotation the done file lacks ("later
    retired in favor of X"), move it into the done entry first.

- **Re-point what's left.** Grep the remaining steps for references to the moved unit ("see the X
  step", "previous step", "once X lands") and for claims it just settled — a later step may still
  warn about a cause the unit disproved, or rest on a measurement it invalidated. Update both in
  place; a reference to a step now in the done file should name it by its done-file number.

- **Grep the other active plans too**, for the moved step's name (and, when closing the whole plan,
  the plan's own filename). Distinguish provenance notes ("moved from X on DATE", "split out of X's
  Y step" — safe to leave, meaningful even once X is gone) from live pointers ("see X's step N for
  the full design" — redirect these to the done file, e.g. `<name>_done.md` step N, so the
  reference still resolves). A live pointer also decides what the done entry has to keep: condensing
  to final outcomes doesn't license dropping data another plan stands on. A file whose own header
  says it's a point-in-time snapshot regenerated periodically (not continuously maintained) doesn't
  need hand-patching — it self-corrects at the next regeneration.

- **If the plan is now complete:**
  - Consider the remaining content in the plan file (title, background, design section, etc.)
    It might have permanent design info that belongs in a document - move that if so.
  - Then, move all remaining content to the done file as a header block, then delete the plan
    file. Skip the pointer-advance step below — there is nothing to advance.


- Invoke `/reflect` — review lessons; the implementation `/reflect` already ran at ready-for-user-review.
  Here it records findings and makes no code changes: the user has just closed the unit on the work as they
  saw it, and an edit landing after that is one they never saw. A fix you are sure of belonged in the work itself. The same rule
  holds in a `branch-review` run, where this arm runs with nobody having reviewed a diff yet — see
  `plan-format`'s workflow section for why.

- **Advance the pointer.** Only once open questions (including any from the `/reflect`
  conversation) are resolved — never in the same turn as an open question:
  ```powershell
  Set-PlanState -PlanFile <active plan> -Advance
  ```
  Defaults to the next remaining step; if the user named a different step to do next, add
  `-ToStep 'Step N'`. The script sets `state` itself: `ready-to-implement` if the new pointer was
  already refined, else `ready-to-refine`.
  - **Closing the last remaining step lands at `ready-for-user-review`.** The step's body is cut to
    the done file before the advance, so the pointer names a step that is no longer in the file and
    nothing is left to point at. The advance returns cleanly (it does not throw) and leaves the plan
    at `ready-for-user-review` with the pointer on the closed step — that is a finished plan, and the
    whole branch is what the user reviews. Don't treat the missing heading as an error, and don't
    re-point or delete the frontmatter.

- **Commit**, last, so the unit's commits hold the pointer advance and whatever `/reflect` recorded. It waits with
  the advance on any open question. Load `working-with-git` first.
  - In a `branch-review` run there are no proposals: commit the step as one commit, authored by you, of everything
    uncommitted in the repos it touched, with a message per `working-with-git` (`plan-format`'s commit grant says
    why).
  - Otherwise, read the plan's commit grant (`CommitBranch`/`CommitRepos` from `Get-PlanState`). In each repo that
    has proposals and that the grant names, check the grant's branch is checked out there, then apply the proposals
    in order, each as a commit of exactly the files it lists. Use the harness's user-attested commit tool where it
    has one: the commit is the user's, attested by their `/wrap`, so apply the proposals as they stand, without
    judging them. Files this close itself wrote (the plan, its done file, anything `/reflect` recorded) join their
    repo's last commit. Anything else uncommitted is not the unit's, whoever made it: leave it, and name it in the
    report in one line. An older proposal that ends with "the rest" or names no files: list the files it would
    take, and leave out any the unit didn't touch. A proposal that splits one file's hunks between commits: for the
    earlier commit, write a scratch copy of the file as of that commit (HEAD's version plus that commit's hunks),
    where the commit tool's description says to, and hand it to the tool; the later commit takes the rest from the
    working tree.
    The grant decides, not whether this session can run git: a harness with unrestricted git must not commit a unit
    the user hasn't granted. A repo outside the grant, or with no grant at all, gets its proposals reported for the
    user to commit.

- **Report the result.** Name the new pointer and its resulting state, the commits made, and any proposals left for
  the user to commit. If
  the pointer came off the `refined` list (state now `ready-to-implement`), say so explicitly — the user should know
  the next step was pre-planned.

## `ready-to-implement` → misfire guard

The unit is mid-lifecycle — don't proceed. Point the user at `/ready-for-user-review` (implementation
finished this session) or `/wrap-session` (pausing mid-unit).

## No frontmatter block → point at `/tock`

If `Get-PlanState` reports `HasFrontmatter` false, the plan predates the state mechanism. Under the convention that
implementation goes through `/ready-for-user-review` first (which sets a state), a plan reaching `/wrap` with no
frontmatter is one where planning just finished: change nothing, and point the user at `/tock`. Exception: if this
session wrote implementation code for the unit, use the `ready-for-user-review` close instead.

## Unrecognized state → ask

`HasFrontmatter` is true but `state` is a value this skill doesn't handle. Ask the user which close
applies rather than guessing.
