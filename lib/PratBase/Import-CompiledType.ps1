# Loads C# source as a type through a cache of compiled dlls, so only the first use of a given source pays the
# compile (Add-Type -TypeDefinition: 100-300 ms, measured 2026-12).

# Loads type $Name from $Source, compiling it into $CacheDir the first time. Does nothing when $Name is already
# loaded: a type can't be unloaded or replaced within a process. The dll is loaded from its bytes, which leaves the
# file unlocked (so the cache's cleaner and test cleanup can delete it) and, in a fresh process, takes ~3 ms against
# ~30 ms for Add-Type -Path (measured 2026-12).
function Import-CompiledType {
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [string] $Source,
        [string] $CacheDir = (Get-CompiledTypeCacheDir)
    )
    if ($Name -as [type]) { return }
    $dll = Get-CompiledTypeAssembly -Name $Name -Source $Source -CacheDir $CacheDir
    try {
        $null = [System.Reflection.Assembly]::Load([System.IO.File]::ReadAllBytes($dll))
        return
    } catch {
        # A damaged dll (a power loss after the rename can leave one empty or partial) or one the cleaner removed
        # since the lookup: compile it again, once. Any other failure, and a second one, propagate to the caller.
        # pwsh wraps a .NET method's exception in a MethodInvocationException.
        $cause = $_.Exception.InnerException
        if ($cause -isnot [System.BadImageFormatException] -and $cause -isnot [System.IO.FileNotFoundException]) { throw }
    }
    Remove-Item -LiteralPath $dll -ErrorAction Ignore
    $dll = Get-CompiledTypeAssembly -Name $Name -Source $Source -CacheDir $CacheDir
    $null = [System.Reflection.Assembly]::Load([System.IO.File]::ReadAllBytes($dll))
}

# The dll holding $Source compiled, named <Name>-<hash>.dll by getCompiledTypeHash, compiled if it isn't there yet.
# The compile goes to a temp name, then is renamed into place, so a concurrent process loads either an existing dll
# or a complete one. When another process's rename lands first, this one's compile is discarded and the winner used.
function Get-CompiledTypeAssembly {
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [string] $Source,
        [string] $CacheDir = (Get-CompiledTypeCacheDir)
    )
    $dll = "$CacheDir/$Name-$(getCompiledTypeHash $Source $PSVersionTable.PSVersion).dll"
    if (Test-Path -LiteralPath $dll) { return $dll }
    $null = New-Item -ItemType Directory -Path $CacheDir -Force
    $temp = "$CacheDir/$Name-$([guid]::NewGuid().ToString('N')).tmp.dll"
    try {
        Add-Type -TypeDefinition $Source -OutputAssembly $temp -OutputType Library
        try { [System.IO.File]::Move($temp, $dll) }
        catch [System.IO.IOException] { if (-not (Test-Path -LiteralPath $dll)) { throw } }
    } finally {
        Remove-Item -LiteralPath $temp -ErrorAction Ignore
    }
    return $dll
}

# The cache key: the source and the pwsh version, whose .NET runtime the dll was compiled against.
function getCompiledTypeHash([string] $source, [string] $psVersion) {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes("$psVersion`n$source")
    return [System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($bytes)).Substring(0, 16).ToLowerInvariant()
}

# Registered as a managed directory (Get-ManagedDirectories_prat.ps1): a dll the cleaner removes is compiled again on
# its next use.
function Get-CompiledTypeCacheDir { "$home/prat/auto/compiledTypes" }
