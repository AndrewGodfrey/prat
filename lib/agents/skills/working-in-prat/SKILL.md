---
name: working-in-prat
description: Use when doing any work in the prat codebase or in repos layered on top of prat
  (e.g. `de`, `prefs`) — reading, modifying, debugging, understanding code, or analyzing deploy
  scripts that use prat's package or installer system.
---

## Choosing pwsh or Python for new code

Choose by where the code runs and who calls it, not by what the repo mostly holds.

- **pwsh**, for code that runs inside the user's shell or prat's pwsh machinery: profile functions and aliases,
  deploy stages and installers, registry entries holding scriptblocks. An in-process call passes objects and starts
  no process.
- **Python**, as a library with a CLI for pwsh callers (like `lib/agents/sessionRecord`), when any of these holds:
  - A Python caller is plausible: an agent harness or tool server written in Python, which would otherwise keep a
    hand-made copy of the logic.
  - It reads or writes a format that Python's standard library handles and pwsh's doesn't: TOML (`tomllib`;
    `json.dumps` of a string is a valid TOML string) or INI (`configparser`).
  - It runs as its own process, where startup matters: `python -c pass` takes 36–52 ms, `pwsh -NoProfile`
    144–172 ms, and a profiled pwsh 398–456 ms (measured 2026-11-30).

Decide this before writing the tests, since they're written in that language too.

## Installers framework conventions

When writing `install` scriptblocks in `$pratPackages`, add `$stage.SetSubstage("description")`
before each long-running operation (network downloads, elevated installs, etc.) to give the user
progress visibility.

`installerVersion` (like any bare `GetIsStepComplete`/`SetStepComplete` marker) is a monotonic
version number, not an arbitrary label — `Test-InstalledItemVersion` casts both sides to
`[System.Version]` and throws if a machine's recorded value is ever higher than the code's declared
value. Keep it independent of any version the package itself pins (e.g. a pinned upstream release):
bump `installerVersion` for a change to the install *logic*, even without a pinned-version bump, or
a real fix silently won't reach a machine that already recorded the old value complete. To force a
re-run without a version bump, use `rppr` (below) rather than hand-editing/deleting instDb files.

An interactive alias is installed by `d`, with `Install-InteractiveAlias` in the layer's
`deployLayer_*.ps1`, not defined in a profile script. That puts every layer's aliases in one generated
list, lets a higher layer take one out with `Remove-InteractiveAlias`, and defines it in the shell that
ran `d` without a restart.

Also, for architecture overview, dev loop commands, and codebase structure: read @`$HOME/prat/README.md`

## Deploy stages

### Forcing a deploy stage to re-run

Some deploy stages track state in instDb files. For those, to force a re-run:
`rppr <stepId> && d`. The step ID is the file path within the instDb directory (without the version suffix).
- For stages using `GetIsStepComplete` directly, the step ID is the string before the `:` — e.g. `rppr agentDeploy`.
- For `Install-PratPackage`, the step ID is `pkg/{packageId}` — e.g. `rppr "pkg/python"`.
  This differs from the stage name passed to `StartStage` (`Install-PratPackage(python)`).

### Removing a deploy stage

When removing code that previously deployed an artifact, add a migration step that cleans up
existing deployments on other machines. The local machine isn't the only consumer of `d`.

Migration step pattern: call `$stage.NoteMigrationStep((Get-Date "YYYY-MM-DD"))` (today's date),
then use idempotent checks (e.g. `if (Test-Path ...)`) before making changes. The framework warns
after 30 days — signal to remove the step.

To remove a scheduled task, the step's change is `Uninstall-ScheduledTask $stage <taskId> <displayName>` (same
arguments as its `Install-*ScheduledTask` call). It's idempotent, and it also removes the task's recorded result,
which would otherwise alert as stale at every shell start.

## Repo registry merge semantics

`Get-PratRepoIndex` (`lib/PratBase/pratRepos.ps1`) merges same-id repo entries across
`codebaseProfile_*.ps1` files by whole-node replacement (last file processed wins), not per-field —
unlike shortcuts, which have explicit first-file-wins protection. A repo's own file is always
processed last for its own id, so a field a public repo (e.g. prat, prefs) declares on its own
entry can never be overridden by a downstream clone. Before adding a field to a repo's own entry,
check whether that repo is public/multi-clone — if so, have consumers hand-list it instead of
relying on the registry.

## Layered config: finding all contributors

Layer fragments are discovered by *filename* (`Resolve-PratLibFile 'lib/inst/Get-X.ps1' -ListAll`
returns every layer's `Get-X_<layer>.ps1`), and a fragment's content needn't mention its own name —
so content-grepping for the base name can miss contributors entirely. To enumerate them, glob for
the filename pattern across the layer repos, or read the generated artifact (e.g.
`~/.claude/settings.json`), which shows every fragment's contribution merged.
