---
name: plan-format
description: Use when creating or restructuring a working-coordination plan file — an
  iterative-work plan shared by user + agent, with no audience beyond them.
---

For published plans (design docs, roadmaps, deliverable plans), don't apply this format;
ask the user about structure instead.

A working-coordination plan file should be action-focused — easy to update, easy to resume from.
The format here is for plans the user and agent iterate on together and discard after the work
is done; it's not appropriate for plans intended for a wider audience.

## Before creating: search for overlapping plans

Load `pr-workflow` to resolve the effective publication policy by combining each source repository's
policy with the user's per-repository policy before choosing the plan structure.
Apply its "In review" section only to work requiring pull requests.

Search the plans directory the new file is going into — all subdirectories except `done/` — for the
new plan's key terms. Note real overlaps in the new plan as a short "Related plans" list. If the new
plan supersedes an existing one, fold its still-live content in and retire it now, rather than
leaving two plans covering one topic.

Also grep `done/` for the same terms — a prior decision recorded there can constrain or contradict
the new plan's design. Cite such records in "Related plans"; never fold or retire them.

## Structure

**Frontmatter** — the plan's lifecycle state, owned by the state script:

```
---
current-unit:
  first: "Step 2: <brief label>"
  state: ready-to-implement
workflow: tick-tock              # the user's to declare; omitting it means this value
---
```

`current-unit` points at a contiguous run of one or more steps. A single-step unit writes down only
`first`; a batched multi-step unit adds `last` (see PlanState.ps1's header for the design
rationale). A `refined` list may also appear — steps beyond the pointer already
planned to implementable detail. Read these keys freely; never hand-edit `state`/`refined` —
write only via `. "$home/prat/lib/agents/PlanState.ps1"; Set-PlanState ...`. When you finish
refining a step, set `ready-for-refined-step-review`, in every mode. Whether you may then advance to
`ready-to-implement` yourself is what `workflow` decides: in `tick-tock` only the user may, through
`/tock`, which records their approval of the refined step — so a new or reworked unit stays at
`ready-for-refined-step-review` however settled its design felt in conversation. That approval
covers the step's intent; the agent owns the fidelity of its details to what the user asked for.
`last` is set by
manual frontmatter edit when declaring a multi-step unit, and is written down only when it differs
from `first` — see PlanState.ps1's header. Once declared, re-point such a unit with `-First` and
`-Last` together; `-First` alone is refused there, and moves both ends of a single-step unit.

`workflow` is declared by hand beside `current-unit`; `Set-PlanState` carries it but never writes
it. It names which of three ways of working the plan runs in, and they differ only in who may
advance the state:

- `tick-tock` — the user reviews the refined step and the work. The tick is the refine plus the user's
  review of it; the tock is the implementation plus the user's review of that. Absent or unrecognized
  values mean this one, since loosening what a session may do needs a value we recognize.
- `step-review` — the agent refines and implements; the user reviews the work.
- `branch-review` — the agent refines, implements and commits a run of steps; the user reviews the
  branch.

The value is a mode name, not a loadable skill — do not `load_skill` it; each mode's behavior
lives in the skills for the states it passes through.

The same split governs the closing checkpoint (`ready-for-user-review`, where `/wrap` moves the unit
to `_done.md` and advances the pointer): in `tick-tock` and `step-review` only the user invokes
`/wrap`, recording their review of the work; in `branch-review` the agent invokes it itself, at the
close of every step, since the user isn't there to. That closing `/wrap` still runs `/reflect` with no
code changes even in `branch-review`, where nobody has reviewed a diff yet — the review happens across
the whole branch afterward instead, so a fix landing here would still reach the user unreviewed.

`commit-grant` is also declared by hand beside `workflow` (`Set-PlanState` carries it), as a block:

```
commit-grant:
  branch: main
  repos: [myrepo, otherrepo]
```

It means, in any workflow, that the closing `/wrap` commits the unit in those repos, on that branch:
everything uncommitted there, split as the step's commit proposals say. In return the user keeps those
repos' staged and unstaged changes clean for it, stashing unrelated work (e.g. a parallel session's)
first. The commits are the user's, attested by their `/wrap`. A harness may enforce the grant (limit
commits to those repos and that branch) or not. A grant is needed only for `/wrap` to commit in
`tick-tock` and `step-review`; with none, `/wrap` reports the proposals for the user to commit.
`branch-review` commits with or without a grant, and differently: nobody is there to attest a commit, so
the agent authors one commit per step, made at that step's `/wrap` close after its checks pass, so the
branch reads back one step at a time. There, the index in the repos it commits to is the agent's for the
run.

There is no `## Next step:` heading in this format; the frontmatter pointer replaces it.
(Older plans may still have the heading, or the older single-pointer `current-step` shape — treat
either as the pointer, migrate it into `current-unit` frontmatter via the script, and delete any
leftover heading.)

**Opening lines** — pointers to companion files (if they exist):
```
See `fooPlan_background.md` for settled design: <one-line summary>. Audience: planning sessions —
the refined steps are self-contained without it.
See `fooPlan_done.md` for completed steps and design rationale.
```

**Wrap list** — small checklist of things to verify before marking a step done (e.g. "check
changes don't reference private files"). Stays near the top so it's visible when finishing work.

**Steps** — the action items. A step is planned in one refine pass and implemented in one session
— if it doesn't fit that, split it. `/wrap` closes a **unit**: by default one step, or a
user-declared contiguous run of several when batching (see "Frontmatter" above). Headings must
start with `Step` (e.g. `### Step 2: <brief label>`); the state script locates steps by matching
`^##+ Step`. Label each sub-item `[AGENT]` or `[USER]`. Mark a completed item by prefixing it
`[ ✓ Done ]` rather than deleting it, until the step is fully done — a prefix, not strikethrough,
because `~~` doesn't span the line breaks a multi-line item has. Then move the whole
step (or, for a multi-step unit, all its steps) to `_done.md`. Renumbering steps silently re-points
`current-unit` and `refined` at different work — the state script keys a step on `Step N` and
ignores the title — so re-write both through `Set-PlanState -First` (plus `-Last` for a batched
unit) and `-Refined` after a renumber.

A run spent working the steps out — restructuring what's left, splitting one, changing direction —
has no `/tock` or `/wrap`: those approve moving on from a unit's refine checkpoint and its close, and such a
run may have refined nothing.
It writes the pointer and `refined` through `Set-PlanState` as it goes, and ends when the shape is
right. A request to "discuss" a plan asks for this kind of run: talk it through, take session notes as
needed, and edit the plan file as decisions land. Executing the plan's steps is out of scope.

## Companion files

**`_background.md`** — settled design. Create it as soon as any settled design content exists — the main file tracks step status,
background lives here. Audience is planning sessions; implementation sessions
shouldn't need it, because the refine pass makes a step self-contained — an implementation
session reaching for the background signals an under-specified step. (Older plans may have a
`_ref.md` companion instead — same role; leave the name as is.)

**`_done.md`** — completed steps, preserved for context and rationale. Move a step here once all its items
are struck through. This file lives in `plans/done/YYYY-Qn/` (year and quarter when the done file was
created) from the moment it's created — even while the plan is still active. It never sits alongside
the plan file.

**Not-doing records.** A step dropped on evidence, to stay off the work radar until something
prompts it again, leaves the plan entirely. Its record goes to the component's design doc, under
its open or deferred items: the decision and its evidence (dated), what would prompt a revisit,
and any detail that wouldn't be easy to regenerate (a hazard found, an open question, how to
measure). The `_done.md` gets a `## Not doing: <step> (date)` entry pointing there, so a later
search of the plans finds it. To find the design doc: the component directory's `AGENTS.md` names
it, else look in a `docs/` beside the component, then the user's default docs location. If there
is none, the `_done.md` entry holds the whole record.

Keep the main file to steps and status only — any settled design content, however short, belongs
in `_background.md`. Content that changes alongside the action steps stays in the main file.

If splitting an existing plan file to create a `_background.md`, load `working-with-git` first and
follow the rename pattern: `git mv` the original to the new name, commit as a pure rename, then
write new content in a second change.

## After creating the plan structure

Invoke `start-plan`.
