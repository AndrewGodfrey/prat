# Each process named $Name (as Get-Process -Name takes it: no '.exe'), as its Id, Name and CommandLine. CommandLine is
# $null for a process this user can't open or query, as Win32_Process gives. On Windows it's read natively: a
# PROCESS_QUERY_LIMITED_INFORMATION handle and NtQueryInformationProcess's ProcessCommandLineInformation, ~3 ms a
# process warm against CIM's 50-100 ms a query (measured 2026-12). Process.CommandLine is no shortcut there: pwsh
# runs a CIM query per process for it. Elsewhere, pwsh reads it from /proc.
function Get-ProcessCommandLine {
    param([Parameter(Mandatory)] [string[]] $Name)
    $processes = @(Get-Process -Name $Name -ErrorAction Ignore)
    if (-not $processes.Count) { return }
    if ($IsWindows) { Import-CompiledType -Name PratProcessCommandLine -Source $script:processCommandLineSource }
    foreach ($p in $processes) {
        $commandLine = if ($IsWindows) { [PratProcessCommandLine]::Get($p.Id) } else { $p.CommandLine }
        [pscustomobject]@{ Id = $p.Id; Name = $p.ProcessName; CommandLine = $commandLine }
        $p.Dispose()
    }
}

$script:processCommandLineSource = @'
using System;
using System.Runtime.InteropServices;

public static class PratProcessCommandLine {
    const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;
    const int ProcessCommandLineInformation = 60;

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr OpenProcess(uint access, bool inheritHandle, int processId);

    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr handle);

    [DllImport("ntdll.dll")]
    static extern int NtQueryInformationProcess(IntPtr process, int infoClass, IntPtr info, int infoLength, out int returnLength);

    // The command line, or null when the process can't be opened or queried.
    public static string Get(int processId) {
        IntPtr process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, processId);
        if (process == IntPtr.Zero) return null;
        try {
            int length;
            NtQueryInformationProcess(process, ProcessCommandLineInformation, IntPtr.Zero, 0, out length);
            if (length <= 0) return null;
            IntPtr info = Marshal.AllocHGlobal(length);
            try {
                if (NtQueryInformationProcess(process, ProcessCommandLineInformation, info, length, out length) != 0) return null;
                // A UNICODE_STRING: a ushort byte length, a ushort capacity, then (pointer-aligned) the buffer.
                int byteLength = (ushort) Marshal.ReadInt16(info);
                IntPtr buffer = Marshal.ReadIntPtr(info, IntPtr.Size);
                return Marshal.PtrToStringUni(buffer, byteLength / 2);
            } finally {
                Marshal.FreeHGlobal(info);
            }
        } finally {
            CloseHandle(process);
        }
    }
}
'@
