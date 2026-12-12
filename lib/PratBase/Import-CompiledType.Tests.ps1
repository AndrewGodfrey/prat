BeforeAll {
    . "$PSScriptRoot/Import-CompiledType.ps1"
    # TestDrive: is a PowerShell provider path, which .NET file APIs and external tools reject.
    $script:testRoot = ((Get-Item "TestDrive:\").FullName -replace '\\', '/').TrimEnd('/')

    # A type loaded into this process stays loaded, so each test compiles a type of its own name.
    function newTypeName { "CtTest$([guid]::NewGuid().ToString('N'))" }
    function newSource([string] $name, [int] $value = 7) { "public static class $name { public static int F() { return $value; } }" }
    function newCacheDir { "$script:testRoot/$([guid]::NewGuid().ToString('N'))" }
}

Describe "Import-CompiledType" {
    It "loads the type, from a dll compiled into the cache dir" {
        $name = newTypeName
        $dir  = newCacheDir

        Import-CompiledType -Name $name -Source (newSource $name 7) -CacheDir $dir

        ($name -as [type])::F() | Should -Be 7
        @(Get-ChildItem -LiteralPath $dir).Name | Should -BeLike "$name-*.dll"
    }

    It "defaults to the cache dir prat manages" {
        $name = newTypeName
        $dir  = newCacheDir
        Mock Get-CompiledTypeCacheDir { $dir }

        Import-CompiledType -Name $name -Source (newSource $name)

        @(Get-ChildItem -LiteralPath $dir).Name | Should -BeLike "$name-*.dll"
    }

    It "does nothing for a type already loaded" {
        $name = newTypeName
        $dir  = newCacheDir
        Import-CompiledType -Name $name -Source (newSource $name) -CacheDir $dir
        $other = newCacheDir

        Import-CompiledType -Name $name -Source 'not C#' -CacheDir $other

        Test-Path -LiteralPath $other | Should -BeFalse
    }

    It "recompiles a damaged dll, as a power loss after the rename can leave" {
        $name = newTypeName
        $dir  = newCacheDir
        $dll  = Get-CompiledTypeAssembly -Name $name -Source (newSource $name 5) -CacheDir $dir
        [System.IO.File]::WriteAllBytes($dll, [byte[]]::new(0))

        Import-CompiledType -Name $name -Source (newSource $name 5) -CacheDir $dir

        ($name -as [type])::F()              | Should -Be 5
        (Get-Item -LiteralPath $dll).Length  | Should -BeGreaterThan 0
    }

    It "recompiles a dll that goes between the lookup and the load, as the cache's cleaner can do" {
        $name = newTypeName
        $dir  = newCacheDir
        $real = Get-CompiledTypeAssembly -Name $name -Source (newSource $name 6) -CacheDir $dir
        $script:lookups = 0
        Mock Get-CompiledTypeAssembly {
            $script:lookups++
            if ($script:lookups -eq 1) { Remove-Item -LiteralPath $real; return $real }
            Add-Type -TypeDefinition $Source -OutputAssembly $real -OutputType Library
            return $real
        }

        Import-CompiledType -Name $name -Source (newSource $name 6) -CacheDir $dir

        ($name -as [type])::F() | Should -Be 6
        $script:lookups         | Should -Be 2
    }

    It "lets other load failures through, without recompiling" {
        $name = newTypeName
        $dir  = newCacheDir
        $null = New-Item -ItemType Directory "$dir/not-a-file.dll" -Force
        Mock Get-CompiledTypeAssembly { "$dir/not-a-file.dll" }

        { Import-CompiledType -Name $name -Source (newSource $name) -CacheDir $dir } | Should -Throw

        Should -Invoke Get-CompiledTypeAssembly -Times 1 -Exactly
    }
}

Describe "Get-CompiledTypeAssembly" {
    It "compiles once: a later call reuses the dll" {
        $name = newTypeName
        $dir  = newCacheDir
        $first = Get-CompiledTypeAssembly -Name $name -Source (newSource $name) -CacheDir $dir
        (Get-Item -LiteralPath $first).LastWriteTime = Get-Date '2026-01-01'

        $second = Get-CompiledTypeAssembly -Name $name -Source (newSource $name) -CacheDir $dir

        $second                                      | Should -Be $first
        (Get-Item -LiteralPath $second).LastWriteTime | Should -Be (Get-Date '2026-01-01')
    }

    It "compiles a changed source to a dll of its own" {
        $name = newTypeName
        $dir  = newCacheDir

        $a = Get-CompiledTypeAssembly -Name $name -Source (newSource $name 1) -CacheDir $dir
        $b = Get-CompiledTypeAssembly -Name $name -Source (newSource $name 2) -CacheDir $dir

        $b | Should -Not -Be $a
        @(Get-ChildItem -LiteralPath $dir).Count | Should -Be 2
    }

    It "names the dll by a hash over the source and the pwsh version" {
        $base = getCompiledTypeHash 'src' '7.6.0'

        getCompiledTypeHash 'src' '7.6.0'   | Should -Be $base
        getCompiledTypeHash 'src2' '7.6.0'  | Should -Not -Be $base
        getCompiledTypeHash 'src' '7.6.1'   | Should -Not -Be $base
    }

    It "uses the dll a concurrent compile renamed into place first, and leaves no temp file" {
        $name = newTypeName
        $dir  = newCacheDir
        $final = "$dir/$name-$(getCompiledTypeHash (newSource $name) $PSVersionTable.PSVersion).dll"
        # The other process's rename lands between this one's existence check and its own rename.
        Mock Add-Type { Set-Content -LiteralPath $OutputAssembly 'loser'; Set-Content -LiteralPath $final 'winner' }

        $path = Get-CompiledTypeAssembly -Name $name -Source (newSource $name) -CacheDir $dir

        $path                                      | Should -Be $final
        Get-Content -LiteralPath $final            | Should -Be 'winner'
        @(Get-ChildItem -LiteralPath $dir).Count   | Should -Be 1
    }
}
