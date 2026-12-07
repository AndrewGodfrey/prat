---
name: tock
description: Approve the active plan's refined unit, moving it to ready-to-implement. The user's go-ahead from a
  `tick-tock` plan's refine checkpoint into its implementation. User-invocable only — do not trigger autonomously.
---

The "active plan" is the plan file most relevant to this session: infer it from context, or ask if unclear. A "unit"
is the plan's current-unit pointer, a contiguous run of one or more steps (`first`..`last`); see PlanState.ps1's
header for the design rationale.

In a `tick-tock` plan (see `plan-format`), the tick is the refine plus the user's review of it, and the tock is the
implementation plus the user's review of that. `/tock` is the user's go-ahead from the first into the second.
Closing a reviewed unit is `/wrap`'s job.

## 0. Read the state

```powershell
. "$home/prat/lib/agents/PlanState.ps1"
Get-PlanState -PlanFile <active plan>
```

Dispatch on `state`:

## `ready-for-refined-step-review` (or `ready-to-refine`) → advance to ready-to-implement

Invoking `/tock` here is itself the user's approval of the refined unit: this skill doesn't ask, it acts.
`ready-to-refine` lands in this arm too: a unit refined by hand or in conversation reaches `/tock` without the refine
pass that would have set the other state.

Before writing anything, sanity-check that the pointed-at unit (`first`..`last`) is implementable. If it's still terse
bullets or has open design questions, say so and stop rather than advance.

Otherwise:
1. 
```powershell
Set-PlanState -PlanFile <active plan> -State ready-to-implement
```

2. Invoke `/reflect`: planning lessons.

3. Mark this session as handed off, so a launcher stops offering it as the one to resume:
   `Set-SessionRecord -HandedOff` (on PATH; prints nothing on success). If it fails, report that and carry on.

4. Stop. Tell the user to exit this session: the implementation starts in a fresh one, which a launcher
   may start once this one exits.

## No frontmatter block → treat as ready-to-refine

If `Get-PlanState` reports `HasFrontmatter` false, the plan predates the state mechanism, and planning just finished.
Run the arm above; `Set-PlanState` initializes the frontmatter. Exception: if this session wrote implementation code
for the unit, the plan is past its refine checkpoint, so change nothing and point at `/ready-for-user-review`.

## Any other state → misfire guard

Change nothing. Say which verb applies instead: at `ready-for-user-review`, `/wrap` closes the unit; at
`ready-to-implement`, the unit is already approved, so `/ready-for-user-review` (implementation finished this session)
or `/wrap-session` (pausing mid-unit).
