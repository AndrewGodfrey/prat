# .SYNOPSIS
# Runs dotnet test with output filtering, log capture, and a colored summary line.
#
# Parallels Invoke-PesterWithSummary for .NET test projects.
#
# .PARAMETER TestArgs
# Arguments to pass to `dotnet test` (project path, filters, etc.).
#
# .PARAMETER OutputDir
# Direct parent of the `last/` run directory. Defaults to `<RepoRoot>/auto/testRuns`.
# Callers that want project-namespaced runs (e.g. multiple projects under one repo root)
# should append their own namespace: `"$auto/testRuns/myproject"`.
#
# .PARAMETER WorkingDir
# Directory to run dotnet from. Affects global.json SDK selection (resolved from CWD upward).
# Defaults to current directory. Pass the project root when using strict version pinning.
#
# .PARAMETER RepoRoot
# Repository root. Defaults to git toplevel.
#
# .PARAMETER CoverageCollector
# Coverage tool to use. Default is `coverlet` (XPlat Code Coverage data collector — requires
# coverlet.collector NuGet package in the test project). Use `dotnet-coverage` to match CI
# pipelines that use `dotnet-coverage collect` (requires the dotnet-coverage global tool).
# Use `vs-code-coverage` for the VS "Code Coverage" data collector, which ships with the
# Microsoft.NET.Test.Sdk package — no global tool needed. It instruments statically, because
# dynamic instrumentation needs profiler DLLs that a test project's output doesn't always contain.
# It supplies its own --settings, so callers can't pass one too.
#
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string[]] $TestArgs,

    [string] $OutputDir,
    [string] $RepoRoot,
    [string] $WorkingDir,
    [switch] $NoCoverage,
    [switch] $NoBuild,
    [ValidateSet("coverlet", "dotnet-coverage", "vs-code-coverage")] [string] $CoverageCollector = "coverlet",
    [string] $WorkspaceFile,
    [switch] $UseAlternateCollector,
    [switch] $PassThru
)

$startTime = [DateTimeOffset]::UtcNow

if ($UseAlternateCollector) { $CoverageCollector = "dotnet-coverage" }

if (-not $RepoRoot) {
    $RepoRoot = (git rev-parse --show-toplevel 2>$null)
    if ($LASTEXITCODE -ne 0) { throw "Not in a git repository" }
}
$RepoRoot = $RepoRoot -replace '\\', '/'

# Use -tl:off so we get parseable line-by-line output instead of terminal logger's progress UI.
# Use -v:quiet to suppress per-project "succeeded" lines during build.
# The test runner's own output (pass/fail) still comes through.
# -v:quiet also drops the console logger's per-test output, so a failing test's error message and
# stack trace never print (xUnit still names the test in its own "[FAIL]" line). An explicit
# minimal console logger brings that detail back, ahead of $TestArgs so a caller's trailing "--"
# runsettings block can't swallow it. A caller's own console logger wins: the last --logger spec
# for a given logger is the one vstest uses, so ours would override the verbosity they asked for.
$callerSetConsoleLogger = ($TestArgs -join ' ') -match '(^|\s)(--logger|-l)[:= ]"?console\b'
$consoleLogger  = if ($callerSetConsoleLogger) { @() } else { @("--logger", "console;verbosity=minimal") }
$dotnetTestArgs = @("-tl:off", "-v:quiet") + $consoleLogger + $TestArgs
if ($NoBuild) { $dotnetTestArgs += "--no-build" }

# Parse dotnet test summary line. Handles both terminal logger and classic formats:
#   "Test summary: total: 197, failed: 0, succeeded: 197, skipped: 0, duration: 1.7s"
#   "Passed!  - Failed:     0, Passed:   197, Skipped:     0, Total:   197, Duration: 628 ms"
function parseTestResult($line) {
    if ($line -match 'Failed:\s*(\d+).*Passed:\s*(\d+).*Skipped:\s*(\d+).*Total:\s*(\d+).*Duration:\s*(.+)') {
        return @{
            Failed   = [int]$Matches[1]
            Passed   = [int]$Matches[2]
            Skipped  = [int]$Matches[3]
            Total    = [int]$Matches[4]
            Duration = $Matches[5].Trim()
        }
    }
    if ($line -match 'total:\s*(\d+).*failed:\s*(\d+).*succeeded:\s*(\d+).*skipped:\s*(\d+).*duration:\s*(.+)') {
        return @{
            Total    = [int]$Matches[1]
            Failed   = [int]$Matches[2]
            Passed   = [int]$Matches[3]
            Skipped  = [int]$Matches[4]
            Duration = $Matches[5].Trim()
        }
    }
    return $null
}

# The failing test a line names, or $null if it names none (such a line counts on its own).
# Two shapes name the same test: the framework's own diagnostic during the run
# ("[xUnit.net 00:00:00.11]     Ns.Cls.Test [FAIL]") and the console logger's detail header
# afterwards ("  Failed Ns.Cls.Test [1 ms]").
function failingTestName($line) {
    if ($line -match '^\s*Failed\s+(\S+)') { return $Matches[1] }
    if ($line -match '(\S+)\s+\[FAIL\]')   { return $Matches[1] }
    return $null
}

if (-not $NoCoverage -and $CoverageCollector -eq "dotnet-coverage") {
    if (-not (Get-Command dotnet-coverage -ErrorAction SilentlyContinue)) {
        throw "dotnet-coverage not found. Install it with: dotnet tool install --global dotnet-coverage"
    }
}

$runState = @{
    result       = $null
    failuresSeen = 0
    failureNames = [System.Collections.Generic.HashSet[string]]::new()
    inFailure    = $false
    buildDone    = $false
    exitCode     = 0
}

$coverageCollectorLocal = $CoverageCollector  # capture for closures

$testCommand = if (-not $NoCoverage -and $coverageCollectorLocal -eq "dotnet-coverage") {
    {
        $savedEncoding = [Console]::OutputEncoding
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        if ($WorkingDir) { Push-Location $WorkingDir }
        try {
            $dtArgsString = $dotnetTestArgs -join ' '
            dotnet-coverage collect "dotnet test $dtArgsString" -f cobertura -o "$($runState.runDir)/coverage.xml" 2>&1
        } finally {
            $runState.exitCode = $LASTEXITCODE
            if ($WorkingDir) { Pop-Location }
            [Console]::OutputEncoding = $savedEncoding
        }
    }
} else {
    {
        $savedEncoding = [Console]::OutputEncoding
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        if ($WorkingDir) { Push-Location $WorkingDir }
        try {
            $coverageArgs = if ($NoCoverage) {
                @()
            } elseif ($coverageCollectorLocal -eq "vs-code-coverage") {
                $settingsFile = "$($runState.runDir)/coverage.runsettings"
                Set-Content $settingsFile ('<RunSettings><DataCollectionRunSettings><DataCollectors><DataCollector friendlyName="Code Coverage"><Configuration>' +
                    '<Format>cobertura</Format><CodeCoverage><EnableStaticManagedInstrumentation>True</EnableStaticManagedInstrumentation>' +
                    '<EnableDynamicManagedInstrumentation>False</EnableDynamicManagedInstrumentation></CodeCoverage>' +
                    '</Configuration></DataCollector></DataCollectors></DataCollectionRunSettings></RunSettings>')
                @("--collect", "Code Coverage", "--settings", $settingsFile, "--results-directory", "$($runState.runDir)/testresults")
            } else {
                @("--collect", "XPlat Code Coverage", "--results-directory", "$($runState.runDir)/testresults")
            }
            dotnet test @dotnetTestArgs @coverageArgs 2>&1
        } finally {
            $runState.exitCode = $LASTEXITCODE
            if ($WorkingDir) { Pop-Location }
            [Console]::OutputEncoding = $savedEncoding
        }
    }
}

& "$PSScriptRoot/Invoke-TestWithSummary.ps1" `
    -StartTime     $startTime `
    -RepoRoot      $RepoRoot `
    -OutputDir     $OutputDir `
    -InitialState  $runState `
    -LogHeader     @("RepoRoot: $RepoRoot", "TestArgs: $TestArgs", "") `
    -PassThru:$PassThru `
    -TestCommand   $testCommand `
    -ProcessLine {
        param($line, $state)

        $state.logWriter.WriteLine($line.line)

        # Parse test result summary
        $parsed = parseTestResult $line.line
        if ($parsed) {
            $state.result = $parsed
            return $null  # we'll render our own summary
        }

        # Show warnings regardless of build phase
        if ($line.line -match '^\s*warning') {
            return Format-AnsiText $line.line 93
        }

        # Suppress build output (restore, compile, publish lines)
        if (-not $state.buildDone) {
            if ($line.line -match 'Starting test execution|Test run for') {
                $state.buildDone = $true
            }
            return $null
        }

        # Show failure lines (red), up to threshold. The threshold budgets failing *tests*, each of
        # which names itself on two lines (see failingTestName) — spending a unit on both would halve
        # the budget and drive Write-TestRunResult's suppressed count (Failed - FailuresSeen) negative,
        # hiding the fact that anything was suppressed.
        if ($line.line -match '^\s*Failed|\[FAIL\]') {
            $failedTest   = failingTestName $line.line
            $alreadyShown = $failedTest -and $state.failureNames.Contains($failedTest)
            if ($alreadyShown -or $state.failuresSeen -lt $state.failureThreshold) {
                if (-not $alreadyShown) {
                    $state.failuresSeen++
                    if ($failedTest) { $state.failureNames.Add($failedTest) | Out-Null }
                }
                $state.inFailure = $true
                return Format-AnsiText $line.line 91
            }
            $state.inFailure = $false
            return $null
        }

        # Continuation of a failure (stack trace, etc.)
        if ($state.inFailure) {
            if ($line.line -match '^\s*Passed|^\s*$' -or $line.line -match 'Test Run') {
                $state.inFailure = $false
            } else {
                return Format-AnsiText $line.line 91
            }
        }

        return $null
    } `
    -RenderResult { } `
    -GetCoverageFile {
        param($runDir)
        if ($NoCoverage) { return $null }

        if ($coverageCollectorLocal -eq "dotnet-coverage") {
            $dest = "$runDir/coverage.xml"
            if (Test-Path $dest) { return $dest }
            return $null
        } else {
            # coverlet names its file coverage.cobertura.xml; the VS collector uses <machine>_<timestamp>.cobertura.xml.
            $coverageFile = Get-ChildItem "$runDir/testresults" -Filter "*.cobertura.xml" -Recurse -ErrorAction SilentlyContinue |
                            Select-Object -First 1
            if ($coverageFile) {
                $dest = "$runDir/coverage.xml"
                Copy-Item $coverageFile.FullName $dest
                $pathPrefixes = if ($WorkspaceFile) { Get-PathPrefixesFromWorkspace -WorkspaceFile $WorkspaceFile } else { @() }
                Convert-CoberturaXmlFile -Path $dest -PathPrefixes $pathPrefixes
                return $dest
            }
            $hint = if ($coverageCollectorLocal -eq "coverlet") { " Is coverlet.collector installed in the test project?" } else { "" }
            Write-Warning "Coverage was requested but no coverage file was produced.$hint"
            return $null
        }
    } `
    -GetTestResult {
        param($state)
        $failedTool = if ($coverageCollectorLocal -eq "dotnet-coverage") { "dotnet-coverage" } else { "dotnet test" }
        # A run that discovered nothing (e.g. a --filter matching no test) exits 0, so the counts
        # are the only signal that nothing executed — and measured against a real project it prints
        # no result summary at all, leaving no counts either. Both shapes are failures to run.
        $fatalError = if ($null -eq $state.result) {
            if ($state.exitCode -ne 0) { "$failedTool exit code: $($state.exitCode)" }
            else { "no tests discovered — $failedTool produced no result summary" }
        } elseif ($state.result.Total -eq 0) {
            "no tests discovered — $failedTool reported 0 tests"
        } else { $null }
        @{
            Passed     = if ($null -ne $state.result) { $state.result.Passed } else { $null }
            Failed     = if ($null -ne $state.result) { $state.result.Failed } else { $null }
            FatalError = $fatalError
        }
    }

if ($runState.exitCode -ne 0) { exit $runState.exitCode }
