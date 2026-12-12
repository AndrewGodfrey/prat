BeforeAll {
    . "$PSScriptRoot/Import-CompiledType.ps1"
    . "$PSScriptRoot/Get-ProcessCommandLine.ps1"
    # TestDrive: is a PowerShell provider path, which .NET file APIs and external tools reject.
    $script:testRoot = ((Get-Item "TestDrive:\").FullName -replace '\\', '/').TrimEnd('/')
}

Describe "Get-ProcessCommandLine" -Skip:(-not $IsWindows) {
    BeforeEach {
        Mock Get-CompiledTypeCacheDir { "$script:testRoot/compiledTypes" }
    }

    It "reads the command line of a process it starts, found by name" {
        $marker = "marker-$([guid]::NewGuid().ToString('N'))"
        $psi = [System.Diagnostics.ProcessStartInfo]::new('cmd.exe', "/c ping -n 30 127.0.0.1 >nul & rem $marker")
        $psi.CreateNoWindow  = $true
        $psi.UseShellExecute = $false
        $child = [System.Diagnostics.Process]::Start($psi)
        try {
            $found = @(Get-ProcessCommandLine -Name 'cmd' | Where-Object { $_.Id -eq $child.Id })

            $found.Count          | Should -Be 1
            $found[0].Name        | Should -Be 'cmd'
            $found[0].CommandLine | Should -Match $marker
        } finally {
            $child.Kill($true)
            $child.Dispose()
        }
    }

    It "is nothing for a name no process has, without recording an error" {
        $Error.Clear()

        @(Get-ProcessCommandLine -Name "no-such-process-$([guid]::NewGuid().ToString('N'))") | Should -HaveCount 0
        $Error.Count | Should -Be 0
    }

    It "is null for a process it can't open" {
        $null = Get-ProcessCommandLine -Name 'no-such-process'   # loads the reader's type
        $exited = [System.Diagnostics.Process]::Start([System.Diagnostics.ProcessStartInfo]@{ FileName = 'cmd.exe'; Arguments = '/c exit'; CreateNoWindow = $true; UseShellExecute = $false })
        $exited.WaitForExit()
        $exitedId = $exited.Id
        $exited.Dispose()   # its last handle: the process object goes, so its id opens nothing

        [PratProcessCommandLine]::Get($exitedId) | Should -Be $null
    }
}
