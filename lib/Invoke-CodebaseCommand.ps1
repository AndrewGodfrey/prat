[CmdletBinding()]
param(
    [Parameter(Position=0, Mandatory)]
    [ValidateSet("build", "test", "deploy", "prebuild")] [string] $CommandName,
    [hashtable] $CommandParameters = @{}
)

# 'test' is the one command not simply $Project[$CommandName] — it always goes through
# Resolve-ProjectTestScript, which falls back to marker-based auto-detection when the project
# declares no `test` of its own.
function Resolve-EffectiveCommand($CommandName, $Project) {
    if ($CommandName -eq "test") { return Resolve-ProjectTestScript $Project }
    $Project[$CommandName]
}

if ($MyInvocation.InvocationName -ne '.') {
    $location = if ($CommandParameters['RepoRoot']) {
        $resolved = (Resolve-Path $CommandParameters['RepoRoot']).Path
        $CommandParameters['RepoRoot'] = $resolved
        $resolved
    } else { Get-Location }
    $project = Get-PratProject $location
    if ($null -eq $project) {
        $junctionMatch = Find-JunctionIslandMismatch $location
        if ($null -ne $junctionMatch) {
            throw "Unknown project - can't $CommandName. '$location' matches project '$($junctionMatch.id)' " +
                  "(root: $($junctionMatch.root)) only after resolving NTFS junctions - this is a junction-island " +
                  "mismatch, not an unregistered project. Pass a path in the same junction island the project " +
                  "registry was built from (e.g. a sandbox account's own '~/...', not a real path reached through " +
                  "an env var pointing outside the island)."
        }
        throw "Unknown project - can't $CommandName"
    }

    $command = Resolve-EffectiveCommand $CommandName $project
    if ($null -eq $command) {
        # A project with nothing to build or deploy is ordinary, so those stay a quiet NOP. A test
        # run that quietly does nothing is not: it prints no summary, and reads exactly like a pass.
        if ($CommandName -eq "test") {
            throw "Project '$($project.id)' has no tests to run: it declares no 'test' command, and no " +
                  "framework marker was found in its root ($($project.root)). A pytest marker " +
                  "(pyproject.toml, conftest.py or test_*.py) has to sit in the project root itself; one in a " +
                  "subdirectory is not detected. Either declare a 'test' command for the project, or register " +
                  "the subdirectory holding the marker as its own project."
        }
        Write-Verbose "$($CommandName): NOP"
        return
    }

    if ($CommandName -ne "prebuild") {
        $envDelta = $project.cachedEnvDelta
        if (($null -ne $envDelta) -and (-not (Split-Path $envDelta -IsAbsolute))) {
            $envDelta = Join-Path $project.root $envDelta
        }
    } else {
        # In the case of prebuild, cachedEnvDelta is not needed.
        # But also: Prebuild often would malfunction if cachedEnvDelta is applied, since it
        # needs the unapplied state to accurately calculate/update cachedEnvDelta.
        #
        # TODO: Add detection for when prebuild is called with any envdelta applied.
        #       Maybe Invoke-CommandWithEnvDelta could reserve some env-var name, and use it to maintain a 'nesting' counter.
        $envDelta = $null
    }

    Write-Debug "calling $CommandName script for $($project.id), with switches: ($(ConvertTo-Expression $CommandParameters))"

    $wrapperScriptBlock = {
        param([hashtable]$CommandParameters = @{})
        & $command $project -CommandParameters:$CommandParameters
    }
    Invoke-CommandWithCachedEnvDelta $wrapperScriptBlock $envDelta -CommandParameters $CommandParameters
}
