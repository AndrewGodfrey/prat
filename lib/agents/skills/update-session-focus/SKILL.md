---
name: update-session-focus
description: Record the session's plan, plan step and workstream ID. Use when the current turn makes one evident that the previous turn didn't. A ticket or branch named as the work makes a workstream ID evident.
---

# Update session focus

`Set-SessionFocus` (on PATH) records what the session is about in its record: `-PlanFile <path>`,
`-WorkstreamId '<id>'`, or both, `-Step` for a plan step, and `-RelatedPlan` for another plan. It finds the session
from the harness's environment, and prints nothing on success (except `-ContinuedFrom`'s note, below).
Several sessions can share one workstream.

## When, and with what

- **The user or the project's workflow supplies an ID:** use it verbatim, with `-Replace`.
- **A plan is named or evident as this session's work** (e.g. "do the next step of plan X"): `-PlanFile`. That
  includes a plan named by a nickname ("our parser plan": find its file), one a search finds covering the work
  (its open step, or an item it lists), and one you create for this work. With several candidates and none
  obviously the one, name them in your reply and record none until the user picks. A plan doesn't imply a
  workstream ID.
- **A ticket is named as the work:** its ID, verbatim, is the workstream ID, even if the work turns out to overlap
  other tickets. The user renames the workstream if needed.
- **A branch is named as the work:** the branch name's last `/`-separated segment is the workstream ID.
- **The first ask continues an earlier session** (e.g. "session 8588fa14 hit its context limit; continue its
  work"): `-ContinuedFrom '<the id or prefix given>'`. It copies that session's plan and workstream ID, and records
  the link. If it reports that only the link was recorded, record the plan you find while reading that session with
  `-PlanFile`.
- **This session starts work on another step of its plan** (e.g. after `/wrap` moved the plan's pointer, the user
  asks for the next step): `-Step 'Step N'`, the step's heading or its `Step N` label. Steps accumulate: this adds
  one, never refuses. A launcher records the step a session was launched on.
- **Another plan relates to this session's work**: `-RelatedPlan <path>`. That includes a plan the session also does
  work for (the user brings in an item from plan Y, the session changes one of Y's items, or the user says the work
  also concerns Y), an existing plan a search finds about related work rather than this work, and one you create for
  later work. When the session already holds a plan, a second evident plan is related; it's no reason for
  `-Replace`. Related plans accumulate, never refused; a launcher lists the session under each of them too.

Otherwise, never create a workstream ID or infer one from the conversation; with none known, change nothing.

Recording a value the session already holds succeeds silently. Changing or clearing (`''`) a held value fails
without `-Replace`; pass `-Replace` only when the user names the plan or ID for this session, or corrects one. If it
fails, report that in your reply (a refusal names both values) and carry on with other work.

## Where a workstream ID shows

The plan always goes to the record. Where the workstream ID goes is fixed by the harness: in the session name
(below) if you have a `rename_session` tool (a GUI harness with no status line), otherwise `-WorkstreamId`, which
the status line shows. Do one, not both, and don't explain which: the user knows their harness. Don't confirm a success
either: the UI shows it.

## Session name

The workstream's first session is named the bare ID, e.g. `12345-startupPerf`. A later session sharing the
workstream becomes `<id>: <original session name>`, e.g. `12345-startupPerf: Allocation cleanup`. Treat this
session as the first unless the workflow that supplied the ID records another session for it. Keep a
session's form once set; don't rename the first session when a later one joins. The user authorizes
replacing an existing or user-chosen name this way; pass `force: true` if the tool needs it.

1. Read the current session name from the session tools. If you can't, report that; don't invent a title.
   Never edit the app's database.
2. For a later session, the original name is the current one, minus a leading `<id>: ` if that is an ID you
   set earlier in this session. Strip nothing else before a colon.
3. Compute the name with [Get-WorkstreamSessionName.ps1](Get-WorkstreamSessionName.ps1), passing the rename
   tool's declared length limit (`rename_session`: 40). Omit `-OriginalSessionName` for the first session:

   ```powershell
   & '<skill-directory>/Get-WorkstreamSessionName.ps1' -WorkstreamId '12345-startupPerf' -OriginalSessionName 'Allocation cleanup' -MaxLength 40
   ```

4. If that differs from the current name, rename. Report a refusal as is.
