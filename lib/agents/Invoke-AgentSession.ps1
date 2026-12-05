# PositionalBinding=$false plus the ValueFromRemainingArguments catch-all: passthrough tokens (a
# prompt, `--model haiku`, `--resume <sid>`) reach $PassThroughArgs whatever order they arrive in, so
# a parameter added here can never capture one positionally.
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]      $Harness,
    [scriptblock] $LaunchHook,
    [hashtable]   $Context,
    # The commit grant this launch was given: both or neither, as pl resolved them from the plan's
    # frontmatter. Generic names — the translation into a harness's own CLI happens below.
    [string]      $CommitBranch,
    [string[]]    $CommitRepo,
    # The plan this launch works on (pl passes it); recorded in the session's record, where readers find it.
    [string]      $PlanFile,
    # The session this launch continues (pl's continue action), recorded as the new session's predecessor.
    [string]      $ContinuedFrom,
    [Parameter(ValueFromRemainingArguments = $true)] [string[]] $PassThroughArgs
)

# A bare launch reaches this with no passthrough, so $PassThroughArgs is $null; a null right
# operand to + is appended as a scalar, turning the hook's args into @($null). Normalize to an
# empty array so every downstream + is safe. (An empty string that is a *value* — e.g. `--set-foo ''`
# — is a real element, not $null, so it passes through untouched.)
if ($null -eq $PassThroughArgs) { $PassThroughArgs = @() }

. "$PSScriptRoot/agentHarnesses.ps1"
. "$PSScriptRoot/sessionWorkstream.ps1"

# The resume's session ref, rewritten to the full id when it's a prefix the harness's `resolveSessionId` adapter
# resolves: the record is keyed by the full id, and pl's live scan matches only a full one on the command line.
# A ref it can't resolve (none or several match) passes through, for the harness to report. `--session-id`
# names a new session, so it's never resolved.
function resolveResumeArgs([string[]] $launchArgs, $descriptor) {
    $resolved = @($launchArgs)
    if (-not ($descriptor -and $descriptor.resolveSessionId)) { return ,$resolved }
    for ($i = 0; $i -lt $resolved.Count; $i++) {
        if (($resolved[$i] -eq '--resume') -and (($i + 1) -lt $resolved.Count)) { $at = $i + 1; $ref = $resolved[$at]; $form = '{0}' }
        elseif ($resolved[$i] -match '^--resume=(.+)$')                       { $at = $i;     $ref = $Matches[1];     $form = '--resume={0}' }
        else { continue }
        if (Test-AgentSessionId $ref) {
            # A failing adapter leaves the ref as given rather than blocking the launch.
            try { $full = & $descriptor.resolveSessionId $ref } catch { Write-Warning "Couldn't resolve session '$ref': $_"; $full = $null }
            if ($full -and $full -ne $ref) { $resolved[$at] = $form -f $full }
        }
        break
    }
    return ,$resolved
}

# The session id the launcher put on the harness's command line: pl's `--session-id <id>` on a fresh launch
# (not copilot's: pl can't choose its id), `--resume <id>`, or copilot's `--resume=<id>`. $null for none.
function getLaunchSessionId([string[]] $launchArgs) {
    for ($i = 0; $i -lt $launchArgs.Count; $i++) {
        $sid = if (($launchArgs[$i] -in @('--session-id', '--resume')) -and (($i + 1) -lt $launchArgs.Count)) { $launchArgs[$i + 1] }
               elseif ($launchArgs[$i] -match '^--resume=(.+)$') { $Matches[1] }
        if ($sid) { return (Test-AgentSessionId $sid) ? $sid : $null }
    }
    return $null
}

# Any harness a layer describes, selected or not (e.g. `cl -Pi` where pi isn't selected). copilot keeps
# its own switch case below; every other harness is handled generically, from its descriptor, in `default`.
function getHarnessDescriptor([string] $harness) {
    return @(Get-AgentHarnessDescriptors -All | Where-Object { $_.name -eq $harness }) | Select-Object -First 1
}

# What a harness with no commit tool is told instead of flags. Says when to commit as well as what is
# granted: one commit per step is what makes the branch reviewable a step at a time, and a model
# handed the rights has no way to infer that.
function getCommitGrantProse([string] $branch, [string[]] $repoPaths) {
    $repos = @($repoPaths) -join ', '
    return @(
        '# Git commits'
        ''
        "This session may commit on branch $branch, in $repos. For those repos the index (staging area) is yours " +
        'for this session, in place of the standing rule that it belongs to the user, and committing needs no ' +
        'permission. Commit at each wrap boundary, after the wrap checks pass: one commit per step, so the branch ' +
        'reads back one step at a time. Everything else about git state is unchanged: no push, no amend, no ' +
        'rebase, no branch switch, and no other repo.'
    ) -join "`n"
}

$harnessDescriptor = getHarnessDescriptor $Harness
$PassThroughArgs   = resolveResumeArgs $PassThroughArgs $harnessDescriptor

# A launch that names no session (a bare `cl`; pl names one, except for copilot) gets an id here, for a harness
# that takes `--session-id`, so its record is seeded below like a pl launch's, and pl's live scan finds it on the
# command line.
if ($harnessDescriptor -and $harnessDescriptor.acceptsSessionId -and
        -not ($PassThroughArgs | Where-Object { $_ -in @('--session-id', '--resume') -or $_ -like '--resume=*' })) {
    $PassThroughArgs = @('--session-id', [guid]::NewGuid().ToString()) + @($PassThroughArgs)
}

$resumeSid = $null
for ($i = 0; $i -lt $PassThroughArgs.Count - 1; $i++) {
    if ($PassThroughArgs[$i] -eq '--resume') { $resumeSid = $PassThroughArgs[$i + 1]; break }
}

# Copilot's --add-dir also trusts the target repo's .github skills and agents, bypassing the role's
# curated repoSkills/repoAgents lists. Its launch hook must grant target-repo file access separately.
$ctxArgs = @()
if ($Context.targetRepo -and $harnessDescriptor -and $harnessDescriptor.supportsAddDir) {
    $ctxArgs = @('--add-dir', $Context.targetRepo)
}

# The grant reaches the harness one of two ways. A descriptor declaring `commitGrantArgs` renders its
# own flags, and having taken the grant that way it writes its own account of it for the model; every
# other harness is told in prose, appended to the context message both delivery paths below already
# carry.
$contextMessage = $Context.contextMessage
$grantArgs      = @()
if ($CommitBranch -or $CommitRepo) {
    if (-not ($CommitBranch -and $CommitRepo)) {
        throw "A commit grant needs both -CommitBranch and -CommitRepo (got branch '$CommitBranch' and $(@($CommitRepo).Count) repo(s))."
    }
    if ($harnessDescriptor -and $harnessDescriptor.commitGrantArgs) {
        $grantArgs = @(& $harnessDescriptor.commitGrantArgs $CommitBranch $CommitRepo)
    } elseif (($Harness -eq 'copilot') -or ($harnessDescriptor -and $harnessDescriptor.contextArgStyle -eq 'append-system-prompt')) {
        $contextMessage = (@($contextMessage, (getCommitGrantProse $CommitBranch $CommitRepo)) | Where-Object { $_ }) -join "`n`n"
    } else {
        Write-Warning "$Harness can take no commit grant, so this session has none: it renders no grant flags of its own, and has no way of being told in prose."
    }
}

# Re-evaluate the current role's repo-skill junctions on every launch, so newly-added (or removed)
# repo skills, and branch switches that swap the junction targets, are picked up without a redeploy.
# A sync failure shouldn't block the session — warn and continue with whatever skills are present.
if ($Context.repoSkills) {
    try {
        $skillsDir = Join-Path $Context.roleDir '.claude/skills'
        Sync-RepoSkillJunctions -RepoSkills $Context.repoSkills -SkillsDir $skillsDir -ResolveRepoRoot { param($id) Get-PratRepoRoot $id }
    } catch {
        Write-Warning "Sync-RepoSkillJunctions failed: $_"
    }
}

# Copy the target repos' custom agents into <roleDir>/subagents, and expose that to both
# Claude Code and Copilot via junctions at <roleDir>/.claude/agents and <roleDir>/.github/agents.
# Also syncs repo instructions into <roleDir>/subinstructions with a .github/instructions junction.
# Always called (not gated on repoAgents) so that removing a role's repoAgents config also cleans
# up any subagents/ and harness junctions synced by an earlier run.
try {
    $syncArgs = @{ RoleDir = $Context.roleDir; ResolveRepoRoot = { param($id) Get-PratRepoRoot $id } }
    $syncArgs.RepoAgents = $Context.repoAgents
    if ($Context.repoInstructions) { $syncArgs.RepoInstructions = $Context.repoInstructions }
    Sync-RoleAgents @syncArgs
} catch {
    Write-Warning "Sync-RoleAgents failed: $_"
}

# The step the plan's pointer names, recorded as one the session works on. Read here rather than passed in by pl:
# it's the same instant, and a session resumed onto the pointer is now working on that step too. PlanState.ps1 loads
# only for a launch with a plan: it adds ~35 ms, and the first read ~50 ms (measured 2026-12-03).
$launchStep = $null
if ($PlanFile) {
    . "$PSScriptRoot/PlanState.ps1"
    try { $launchStep = (Get-PlanState -PlanFile $PlanFile).First } catch { Write-Warning "Couldn't read the plan's next step: $_" }
}

# Where cl was launched from, before the push into the role dir below: it picks the role and target repo
# (Get-AgentRoleContext.ps1), so a resume (pl's, from the record) launches from here again.
$launchCwd = $PWD.Path

# Seed the session's record before the hook, so the statusline's first render finds it. planFile only when one was
# given: a bare resume mustn't clear the plan the record holds. A seeding failure shouldn't block the session.
$launchSessionId = getLaunchSessionId $PassThroughArgs
if ($launchSessionId) {
    try {
        Set-SessionRecord -SessionId $launchSessionId -Harness $Harness -PlanFile $PlanFile -LaunchCwd $launchCwd -Step $launchStep
        if ($ContinuedFrom) {
            # The launch's plan goes in explicitly, so a predecessor on record with another plan can't make
            # focus refuse the whole write. Its note (the predecessor had nothing to copy) is for an agent.
            $focusArgs = @{ SessionId = $launchSessionId; ContinuedFrom = $ContinuedFrom }
            if ($PlanFile) { $focusArgs.PlanFile = $PlanFile }
            $null = Set-SessionFocus @focusArgs
        }
    } catch {
        Write-Warning "Couldn't seed the session record: $_"
    }
} elseif ($Harness -eq 'copilot' -and $PlanFile) {
    # A fresh copilot launch: its session id exists only once it runs, so the session seeds its own record.
    $quotedPlan     = $PlanFile -replace "'", "''"
    $quotedCwd      = $launchCwd -replace "'", "''"
    $stepArg        = if ($launchStep) { " -Step '$($launchStep -replace "'", "''")'" } else { '' }
    $contextMessage = (@($contextMessage, (@(
        '# Session plan'
        ''
        "Before anything else, run ``Set-SessionRecord -PlanFile '$quotedPlan' -Harness copilot -LaunchCwd '$quotedCwd'$stepArg`` (on PATH) once, to " +
        'record this session''s plan. It prints nothing on success. If it fails, report that and carry on.'
    ) -join "`n")) | Where-Object { $_ }) -join "`n`n"
}

Push-Location $Context.roleDir
$envToken = @{}
try {
    $envToken = Set-EnvTemp @{
        # Read by agent-statusline.ps1, so it can show where 'cl' was launched from rather than the role
        # dir it pushes into above (Claude Code reports cwd as its process cwd, which is the role dir).
        CL_LAUNCH_CWD = $launchCwd
    }
    switch ($Harness) {
        'copilot' {
            $ctxDir = $null
            if ($contextMessage) {
                $ctxDir = Join-Path $env:TEMP "copilot-ctx-$([guid]::NewGuid().ToString('N'))"
                New-Item -ItemType Directory -Path $ctxDir -Force | Out-Null
                $contextMessage | Set-Content (Join-Path $ctxDir 'session-context.instructions.md') -Encoding utf8
                $env:COPILOT_CUSTOM_INSTRUCTIONS_DIRS = $ctxDir
            }
            try {
                & $LaunchHook $resumeSid ($ctxArgs + $PassThroughArgs)
            } finally {
                if ($ctxDir) {
                    Remove-Item Env:\COPILOT_CUSTOM_INSTRUCTIONS_DIRS -ErrorAction SilentlyContinue
                    Remove-Item $ctxDir -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
        default {
            if (-not $harnessDescriptor) { throw "Unknown harness: $Harness" }
            $defaultArgs = $ctxArgs
            if ($harnessDescriptor.contextArgStyle -eq 'append-system-prompt' -and $contextMessage) {
                $defaultArgs = $defaultArgs + @('--append-system-prompt', $contextMessage)
            }
            if ($harnessDescriptor.additionalArgs) {
                $defaultArgs = $defaultArgs + @($harnessDescriptor.additionalArgs)
            }
            & $LaunchHook $resumeSid ($defaultArgs + $grantArgs + $PassThroughArgs)
        }
    }
} finally {
    Pop-Location
    Restore-Env $envToken
}
