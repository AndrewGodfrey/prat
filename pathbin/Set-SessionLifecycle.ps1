# Sets the lifecycle state (open/paused/temp/archived) of sessions (lib/agents/sessionWorkstream.ps1).
# Usage: Set-SessionLifecycle -State paused                                    (the current agent session)
#        Set-SessionLifecycle -State archived -Target '<session id or unique prefix>', 'myrepo/plans/myplan.md'
#        (a plan names every session whose record has it as its plan)
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $State,
    [string[]] $Target,
    [string] $WorkstreamDir
)
. "$PSScriptRoot/../lib/agents/sessionWorkstream.ps1"
if (-not $WorkstreamDir) { $PSBoundParameters.Remove('WorkstreamDir') | Out-Null }
if (-not $Target) { $PSBoundParameters.Remove('Target') | Out-Null }
Set-SessionLifecycle @PSBoundParameters
