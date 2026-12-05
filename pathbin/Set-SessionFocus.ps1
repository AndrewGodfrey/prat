# Records what the current agent session is about: its plan, workstream id and the session it continues
# (lib/agents/sessionWorkstream.ps1).
# Usage: Set-SessionFocus -PlanFile 'myrepo/plans/myplan.md' [-WorkstreamId 'myproj-123'] [-Replace]
#        Set-SessionFocus -ContinuedFrom '<session id or unique prefix>'
#        Set-SessionFocus -Step 'Step 3'   (a plan step this session works on; added to the ones on record)
#        Set-SessionFocus -RelatedPlan 'myrepo/plans/other.md'   (another plan it also does work for; likewise added)
#        ('' clears a field; changing or clearing a held value needs -Replace)
[CmdletBinding()]
param(
    [string] $PlanFile,
    [AllowEmptyString()] [string] $WorkstreamId,
    [AllowEmptyString()] [string] $ContinuedFrom,
    [string] $Step,
    [string] $RelatedPlan,
    [switch] $Replace,
    [string] $SessionId,
    [string] $WorkstreamDir
)
. "$PSScriptRoot/../lib/agents/sessionWorkstream.ps1"
if (-not $WorkstreamDir) { $PSBoundParameters.Remove('WorkstreamDir') | Out-Null }
if (-not $SessionId) { $PSBoundParameters.Remove('SessionId') | Out-Null }
Set-SessionFocus @PSBoundParameters
