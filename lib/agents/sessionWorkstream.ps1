# Each agent session's workstream id, for agent-statusline.ps1 to show. A session gets one when its
# agent runs pathbin/Set-SessionFocus.ps1: the CLI harnesses give an agent no way to change its
# own session name. Several sessions can share one workstream id. The id is a field of the session's
# record, which sessionRecord/sessionRecord.py owns.
. "$PSScriptRoot/agentHarnesses.ps1"

$script:sessionWorkstreamMaxLength = 40

# Where every session's record lives, as an absolute path.
function Get-SessionWorkstreamDir {
    [IO.Path]::GetFullPath("$PSScriptRoot/../../auto/sessionWorkstreams")
}

# Where records lived before this library moved into prat: each other layer's auto/sessionWorkstreams. They're
# read when the record dir has none for the session; sessionRecord.py's LEGACY_DIRS says until when.
function Get-SessionRecordLegacyDirs {
    @(Get-CodebaseLayers | Where-Object Name -ne 'prat' | ForEach-Object { "$($_.Path)/auto/sessionWorkstreams" })
}

function Test-AgentSessionId([string] $SessionId) {
    $SessionId -match '^[A-Za-z0-9_-]+$'
}

# Records what the session is about: the plan it works on, its workstream id, the session it continues (an id
# or a unique prefix, whose plan and workstream id it copies), or any of them ('' clears one), a plan step it
# works on, and another plan it also does work for (each added to the ones on record). Changing or clearing a value the record already holds needs -Replace
# (sessionRecord.py's `focus`). Outputs the CLI's note when a continued session had nothing to copy.
function Set-SessionFocus {
    [CmdletBinding()]
    param(
        [string] $PlanFile,
        [AllowEmptyString()] [string] $WorkstreamId,
        [AllowEmptyString()] [string] $ContinuedFrom,
        [string] $Step,
        [string] $RelatedPlan,
        [switch] $Replace,
        [string] $SessionId = (Get-CurrentAgentSessionId),
        [string] $WorkstreamDir = (Get-SessionWorkstreamDir)
    )
    if (-not $SessionId) { throw "No session id: pass -SessionId, or run inside an agent session." }

    # `--opt=value`, so that an empty value (which clears it) survives native-argument passing.
    $fieldArgs = @()
    if ($PSBoundParameters.ContainsKey('PlanFile')) {
        if ($PlanFile) { $PlanFile = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($PlanFile) }
        $fieldArgs += "--plan-file=$PlanFile"
    }
    if ($PSBoundParameters.ContainsKey('WorkstreamId')) { $fieldArgs += "--workstream-id=$WorkstreamId" }
    if ($PSBoundParameters.ContainsKey('ContinuedFrom')) { $fieldArgs += "--continued-from=$ContinuedFrom" }
    if ($Step) { $fieldArgs += "--step=$Step" }
    if ($RelatedPlan) { $fieldArgs += "--related-plan=$($PSCmdlet.GetUnresolvedProviderPathFromPSPath($RelatedPlan))" }
    if ($Replace) { $fieldArgs += '--replace' }
    invokeSessionRecordCli 'focus' $SessionId $PSCmdlet.GetUnresolvedProviderPathFromPSPath($WorkstreamDir) $fieldArgs
}

# Sets the fields given, leaving the record's others alone; -Step adds to the steps on record, and -HandedOff
# marks the session as having handed its work on to a later one (the wrap-session skill). Invoke-AgentSession.ps1
# seeds a session's record with it at launch, -LaunchCwd included (stored as its real path).
function Set-SessionRecord {
    [CmdletBinding()]
    param(
        [string] $PlanFile,
        [string] $Harness,
        [string] $LaunchCwd,
        [string] $Step,
        [switch] $HandedOff,
        [string] $SessionId = (Get-CurrentAgentSessionId),
        [string] $WorkstreamDir = (Get-SessionWorkstreamDir)
    )
    if (-not $SessionId) { throw "No session id: pass -SessionId, or run inside an agent session." }

    $fieldArgs = @()
    if ($PlanFile)  { $fieldArgs += "--plan-file=$PlanFile" }
    if ($Harness)   { $fieldArgs += "--harness=$Harness" }
    if ($LaunchCwd) { $fieldArgs += "--launch-cwd=$($PSCmdlet.GetUnresolvedProviderPathFromPSPath($LaunchCwd))" }
    if ($Step)      { $fieldArgs += "--step=$Step" }
    if ($HandedOff) { $fieldArgs += '--handed-off' }
    invokeSessionRecordCli 'set' $SessionId $PSCmdlet.GetUnresolvedProviderPathFromPSPath($WorkstreamDir) $fieldArgs
}

# Sets the lifecycle state of the sessions each -Target names: a session id or a unique prefix of one with a record,
# or a plan file (relative to $PWD), naming every session whose record has it as its plan. Defaults to the current
# agent session. Outputs a line per session changed. A target that names nothing throws, and nothing is written.
function Set-SessionLifecycle {
    [CmdletBinding()]
    param(
        # One of sessionRecord.py's LIFECYCLE_STATES, which its CLI checks.
        [Parameter(Mandatory)] [string] $State,
        [string[]] $Target = @(Get-CurrentAgentSessionId),
        [string] $WorkstreamDir = (Get-SessionWorkstreamDir)
    )
    $targets = @($Target | Where-Object { $_ })
    if (-not $targets) { throw "No session id: pass -Target, or run inside an agent session." }
    $targets = @($targets | ForEach-Object {
        if (Test-Path -LiteralPath $_ -PathType Leaf) { $PSCmdlet.GetUnresolvedProviderPathFromPSPath($_) } else { $_ }
    })
    invokeSessionRecordCli 'lifecycle' (@($State) + $targets) $PSCmdlet.GetUnresolvedProviderPathFromPSPath($WorkstreamDir) @()
}

# Outputs what the CLI prints on success: nothing, or a note for the user. $positional is the verb's session id, or
# `lifecycle`'s state and targets.
function invokeSessionRecordCli([string] $verb, [string[]] $positional, [string] $dir, [string[]] $fieldArgs) {
    $legacyArgs = @(Get-SessionRecordLegacyDirs | ForEach-Object { "--legacy-dir=$_" })
    $out = python "$PSScriptRoot/sessionRecord/sessionRecord.py" $verb @positional @fieldArgs --dir $dir @legacyArgs 2>&1
    if ($LASTEXITCODE -ne 0) { throw "sessionRecord.py $verb failed: $($out -join "`n")" }
    $out
}

# Reads the record directly. A sessionRecord.py call would add ~50 ms to each statusline refresh, which
# already takes ~700 ms, mostly the profiled pwsh start (measured 2026-11-30). Returns '' rather than
# throwing: a statusline shows what it can.
function Read-SessionWorkstreamId([string] $SessionId, [string] $WorkstreamDir = (Get-SessionWorkstreamDir)) {
    if (-not (Test-AgentSessionId $SessionId)) { return '' }
    $file = findSessionRecordFile $SessionId $WorkstreamDir
    if (-not $file) { return '' }
    if ($file.EndsWith('.json')) {
        $text = (readSessionRecordJson $file)?['workstreamId']
        if ($text -isnot [string]) { return '' }
    } else {
        # The legacy form, the id alone. sessionRecord.py's _from_txt says when it can go.
        $text = Get-Content -LiteralPath $file -Raw -ErrorAction SilentlyContinue
    }
    if (-not $text) { return '' }
    $line = ($text -split '\r?\n')[0] -replace '[\x00-\x1f\x7f]', ''
    if ($line.Length -gt $script:sessionWorkstreamMaxLength) {
        $line = $line.Substring(0, $script:sessionWorkstreamMaxLength - 3) + '...'
    }
    $line
}

# The session's active plan: the one its record names (cl records the plan pl launched it with), else nothing.
# Reads the record directly, for the statusline's sake (see Read-SessionWorkstreamId); sessionRecord.py's
# plan_file is the Python equivalent.
function Get-SessionPlanFile {
    [CmdletBinding()]
    param(
        [string] $SessionId = (Get-CurrentAgentSessionId),
        [string] $WorkstreamDir = (Get-SessionWorkstreamDir)
    )
    if (-not (Test-AgentSessionId $SessionId)) { return }
    $file = findSessionRecordFile $SessionId $WorkstreamDir
    if (-not $file -or -not $file.EndsWith('.json')) { return }
    $planFile = (readSessionRecordJson $file)?['planFile']
    if ($planFile -is [string] -and $planFile) { $planFile }
}

# The session's record as a hashtable (a legacy .txt as its workstream id); $null when it has none or it's
# unreadable. Reads the file directly, as Get-SessionPlanFile does: pl reads one per session row it shows.
function Get-SessionRecord {
    [CmdletBinding()]
    param(
        [string] $SessionId = (Get-CurrentAgentSessionId),
        [string] $WorkstreamDir = (Get-SessionWorkstreamDir)
    )
    if (-not (Test-AgentSessionId $SessionId)) { return $null }
    $file = findSessionRecordFile $SessionId $WorkstreamDir
    if (-not $file) { return $null }
    if ($file.EndsWith('.json')) { return readSessionRecordJson $file }
    $text = Get-Content -LiteralPath $file -Raw -ErrorAction SilentlyContinue
    @{ workstreamId = "$(($text -split '\r?\n')[0])" }
}

# Every session's record, as a hashtable of session id → record: each .json in the record dir and the legacy dirs,
# the record dir's winning (findSessionRecordFile's order). A legacy .txt is skipped, since it holds only a workstream
# id, as is an unreadable record. pl reads them all to find the sessions whose record names a plan: 400 records
# read in ~50 ms, against ~66 ms through one sessionRecord.py call (measured 2026-12-04).
function Get-SessionRecords {
    [CmdletBinding()]
    param([string] $WorkstreamDir = (Get-SessionWorkstreamDir))
    $records = @{}
    foreach ($d in @($PSCmdlet.GetUnresolvedProviderPathFromPSPath($WorkstreamDir)) + @(Get-SessionRecordLegacyDirs)) {
        if (-not [IO.Directory]::Exists($d)) { continue }
        foreach ($file in [IO.Directory]::EnumerateFiles($d, '*.json')) {
            $sid = [IO.Path]::GetFileNameWithoutExtension($file)
            # Inline rather than through Test-AgentSessionId and readSessionRecordJson (whose Get-Content takes a PS
            # path): those cost ~120 ms more at 400 records.
            if ($records.ContainsKey($sid) -or $sid -notmatch '^[A-Za-z0-9_-]+$') { continue }
            try { $record = [IO.File]::ReadAllText($file) | ConvertFrom-Json -AsHashtable -ErrorAction Stop } catch { continue }
            if ($record -is [hashtable]) { $records[$sid] = $record }
        }
    }
    $records
}

# The file holding the session's record, looked for in sessionRecord.py's order: the record dir, then the legacy
# dirs; in each, the .json, then the legacy .txt. $null when it has none.
function findSessionRecordFile([string] $sessionId, [string] $dir) {
    foreach ($d in @($dir) + @(Get-SessionRecordLegacyDirs)) {
        foreach ($ext in '.json', '.txt') {
            $file = Join-Path $d "$sessionId$ext"
            if (Test-Path -LiteralPath $file) { return $file }
        }
    }
    $null
}

# A .json record as a hashtable; $null when it's unreadable or not an object.
function readSessionRecordJson([string] $jsonFile) {
    try {
        $record = Get-Content -LiteralPath $jsonFile -Raw -ErrorAction Stop | ConvertFrom-Json -AsHashtable -ErrorAction Stop
    } catch { return $null }
    if ($record -is [hashtable]) { $record } else { $null }
}
