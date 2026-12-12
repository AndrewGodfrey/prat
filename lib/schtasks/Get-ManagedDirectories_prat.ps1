# See daily_cleanManagedDirectories.ps1
param(
    [switch] $AddRecommendedDirectories = $false,
    [string] $UserName = $env:USERNAME,
    # How long to keep per-session data. A higher layer can override it.
    [int] $SessionRetentionDays = 30
)

@{ path = "$home\prat\auto\log"; days = 14 }

. "$PSScriptRoot/../agents/sessionWorkstream.ps1"
@{ path = Get-SessionWorkstreamDir; days = $SessionRetentionDays }

. "$PSScriptRoot/../PratBase/Import-CompiledType.ps1"
@{ path = Get-CompiledTypeCacheDir; days = 30 }

# Some more recommendations, you can opt in to this when you override this script.
if ($AddRecommendedDirectories) {
    # Symbol caches - they get put in various places. Once, I found all 5 of these on the same machine!
    @('x:\symbols', 'x:\symcache', 'c:\symbols', 'c:\symcache', 'c:\debuggers\sym') | 
        Foreach-Object { @{ path = $_; days = 180} }

    @{ path = "$env:userprofile\Downloads\"; days = 14 }
    @{ path = "C:\tmp"; days = 60 }
    @{ path = $env:temp; days = 60 }

    $agentTemp = "C:\Users\${UserName}_agent\AppData\Local\Temp"
    if (Test-Path $agentTemp) {
        @{ path = $agentTemp; days = 14 }
    }
}


