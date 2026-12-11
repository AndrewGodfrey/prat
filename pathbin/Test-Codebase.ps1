# .SYNOPSIS
# Tests a codebase
# (i.e. Runs unit tests)
#
# Recommended alias: t
#
# .NOTES
# What this does depends on the codebase, but it never quietly does nothing: a project with no runnable
# tests is an error, since a silent run reads like a pass (Invoke-CodebaseCommand.ps1).
# The purpose of this is to provide a consistent dev inner loop. I alias 't' to run this directly, or 'x' to run it as part of a larger loop.
#
# Coverage output: when coverage is enabled (the default), writes cobertura XML to
# auto/testRuns/last/coverage.xml.

[CmdletBinding()]
param(
    [Parameter(Position=0)]
    [string] $Focus,
    [switch] $NoCoverage,
    [switch] $NoBuild,
    [switch] $IncludeIntegrationTests,
    [switch] $Integration,
    $OutputDir = $null,
    [switch] $UseAlternateCollector,
    [switch] $PassThru
)

# Make this runnable from a harness that launches `pwsh -NoProfile` (e.g. an agent tool),
# where the prat profile — and functions like Get-PratProject / Expand-TildePath — aren't loaded.
. "$PSScriptRoot\..\lib\profile\Initialize-PratScriptEnvironment.ps1"

if (!$Focus) { $Focus = (Get-Location).Path }
else {
    $Focus = Expand-TildePath $Focus
    if (-not [System.IO.Path]::IsPathRooted($Focus)) {
        $Focus = [System.IO.Path]::GetFullPath($Focus, (Get-Location).Path)
    }
}
$PSBoundParameters['Focus'] = $Focus

$project = Get-PratProject -Location $Focus

# Only Pester runs .ps1 tests. A project declaring no `test` of its own dispatches by marker
# detection (pytest/dotnet), which would accept the path, collect nothing, and report a green
# "Passed: 0, Failed: 0". Walk up to the nearest ancestor that declares a `test` — its dispatcher
# is the one that runs Pester.
if ($project -and -not $project.test -and $Focus -match '\.ps1$') {
    $ancestor = $project
    while ($ancestor -and -not $ancestor.test) {
        $parentDir = Split-Path $ancestor.root -Parent
        if (-not $parentDir) { break }
        $next = Get-PratProject -Location $parentDir
        if (-not $next -or $next.root -eq $ancestor.root) { break }
        $ancestor = $next
    }
    if ($ancestor.test) { $project = $ancestor }
}

if ($project) { $PSBoundParameters['RepoRoot'] = $project.root }
else {
    Write-Warning "No registered project found for path '$Focus'"
    # Forward $Focus as RepoRoot anyway, so Invoke-CodebaseCommand.ps1's "Unknown project" check
    # runs against the path the caller actually asked about, not $PWD.
    $PSBoundParameters['RepoRoot'] = $Focus
}

&$PSScriptRoot\..\lib\Invoke-CodebaseCommand.ps1 "test" -CommandParameters:$PSBoundParameters
