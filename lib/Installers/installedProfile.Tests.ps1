BeforeAll {
    $script:profileScript = Join-Path $PSScriptRoot 'installedProfile.ps1'
    $script:realHome      = $HOME
}

AfterAll {
    $HOME | Should -Be $script:realHome -Because 'a test that swaps HOME must restore it: it is AllScope, so the swap is process-wide'
}

Describe 'Installed profile on a machine without the development environment' {
    BeforeEach {
        $script:previousProfileRun = $env:__prat_installedProfileRun
        $env:__prat_installedProfileRun = $null
    }

    AfterEach {
        $env:__prat_installedProfileRun = $script:previousProfileRun
        # HOME is AllScope, so the tests' Set-Variable inside `& { }` replaced it for every later test in this process.
        Set-Variable HOME -Value $script:realHome -Force
    }

    It 'prints one notice without errors and returns control to the caller' {
        $fixtureHome = (New-Item 'TestDrive:\missingPrat' -ItemType Directory).FullName

        $result = & {
            Set-Variable HOME -Value $fixtureHome -Force
            . $profileScript
            'caller continued'
        } *>&1

        @($result | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] }) | Should -HaveCount 0
        @($result | Where-Object { "$_" -match 'Prat is not installed' }) | Should -HaveCount 1
        $result[-1] | Should -Be 'caller continued'
        $env:__prat_installedProfileRun | Should -BeNullOrEmpty
    }

    It 'still initializes tracing and dot-sources the profile when Prat is installed' {
        $fixtureHome = (New-Item 'TestDrive:\installedPrat' -ItemType Directory).FullName
        $profileDir = New-Item "$fixtureHome\prat\lib\profile" -ItemType Directory -Force
        Set-Content "$profileDir\initProfileTracing.ps1" @'
function pratProfile_trace($operation, $name) {
    "$operation $name"
}
'@
        Set-Content "$profileDir\profilePicker.ps1" '$loadedProfile = "profile loaded"'

        $result = & {
            Set-Variable HOME -Value $fixtureHome -Force
            . $profileScript
            $loadedProfile
        }

        $result | Should -HaveCount 3
        $result[0] | Should -Be 'start profile.ps1'
        $result[1] | Should -Be 'end profile.ps1'
        $result[2] | Should -Be 'profile loaded'
        $env:__prat_installedProfileRun | Should -Be 'True'
    }

    It 'does not hide errors in an existing but incomplete installation' {
        $fixtureHome = (New-Item 'TestDrive:\incompletePrat\prat' -ItemType Directory -Force).Parent.FullName

        {
            & {
                Set-Variable HOME -Value $fixtureHome -Force
                $ErrorActionPreference = 'Stop'
                . $profileScript
            }
        } | Should -Throw '*initProfileTracing.ps1*'
    }
}
