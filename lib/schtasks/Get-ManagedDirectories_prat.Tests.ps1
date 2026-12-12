BeforeAll {
    $scriptToTest = $PSCommandPath.Replace('.Tests.ps1', '.ps1')
    . "$PSScriptRoot/../agents/sessionWorkstream.ps1"
    function sessionRecordEntries($result) { @($result | Where-Object { $_.path -eq (Get-SessionWorkstreamDir) }) }
}

Describe "Get-ManagedDirectories_prat" {
    It "always includes prat's own auto/log at 14 days" {
        $result = @(& $scriptToTest)

        $log = @($result | Where-Object { $_.path -like "*prat\auto\log" })
        $log | Should -HaveCount 1
        $log[0].days | Should -Be 14
    }

    It "sweeps the session records at 30 days by default" {
        $entries = @(sessionRecordEntries (& $scriptToTest))

        $entries | Should -HaveCount 1
        $entries[0].days | Should -Be 30
    }

    It "sweeps the session records at -SessionRetentionDays" {
        $entries = @(sessionRecordEntries (& $scriptToTest -SessionRetentionDays 77))

        $entries[0].days | Should -Be 77
    }

    It "sweeps the compiled-type cache at 30 days" {
        . "$PSScriptRoot/../PratBase/Import-CompiledType.ps1"

        $entries = @(& $scriptToTest | Where-Object { $_.path -eq (Get-CompiledTypeCacheDir) })

        $entries | Should -HaveCount 1
        $entries[0].days | Should -Be 30
    }

    It "adds nothing else without -AddRecommendedDirectories" {
        $result = @(& $scriptToTest -UserName 'someone')

        $result | Should -HaveCount 3
    }

    It "adds the recommended entries under -AddRecommendedDirectories, for a UserName whose agent-temp dir doesn't exist" {
        $result = @(& $scriptToTest -AddRecommendedDirectories -UserName 'no-such-user-xyz')

        # 3 (auto/log, session records, compiled types) + 5 (symbol caches) + Downloads + C:\tmp + $env:temp = 11;
        # no agent-temp entry
        $result | Should -HaveCount 11
        ($result | Where-Object { $_.path -like '*Downloads*' }) | Should -HaveCount 1
        ($result | Where-Object { $_.path -eq 'C:\tmp' }) | Should -HaveCount 1
        ($result | Where-Object { $_.path -eq $env:temp }) | Should -HaveCount 1
    }

    It "adds a 14-day entry for <UserName>_agent's temp dir when that directory exists" {
        Mock Test-Path { $true } -ParameterFilter { $Path -eq "C:\Users\someone_agent\AppData\Local\Temp" }

        $result = @(& $scriptToTest -AddRecommendedDirectories -UserName 'someone')

        $agentEntry = $result | Where-Object { $_.path -eq "C:\Users\someone_agent\AppData\Local\Temp" }
        $agentEntry | Should -HaveCount 1
        $agentEntry.days | Should -Be 14
    }

    It "defaults UserName to the current user, so it's self-sufficient when called standalone" {
        Mock Test-Path { $true } -ParameterFilter { $Path -eq "C:\Users\${env:USERNAME}_agent\AppData\Local\Temp" }

        $result = @(& $scriptToTest -AddRecommendedDirectories)

        ($result | Where-Object { $_.path -eq "C:\Users\${env:USERNAME}_agent\AppData\Local\Temp" }) | Should -HaveCount 1
    }
}