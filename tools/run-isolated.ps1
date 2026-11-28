# Runs a disposable copy of the game in the background, isolated from normal play:
#   - on a separate Windows desktop: no visible window, no focus or input changes on yours
#   - without Steam: the copy gets steam_appid.txt = 0 and no Steam pre-init, so Steam neither
#     relaunches the installed game nor records this process as the game
#   - only inside the given copy; the Steam library folder is refused
# Only the process started here is ever terminated.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$GameCopy,
    [int]$TimeoutSec = 230,
    [string]$DesktopName = 'MirklurkTest'
)
$ErrorActionPreference = 'Stop'

$GameCopy = (Resolve-Path -LiteralPath $GameCopy).ProviderPath
if ($GameCopy -match '\\steamapps\\') { throw 'refusing to run: the target is inside a Steam library' }
$exe = Join-Path $GameCopy 'Mirklurk.exe'
if (-not (Test-Path -LiteralPath $exe)) { throw "not a game copy: $GameCopy" }

# Steam isolation (written on every run so a re-copied folder cannot lose it).
[System.IO.File]::WriteAllText((Join-Path $GameCopy 'steam_appid.txt'), '0')
$options = Join-Path $GameCopy 'options.ini'
$text = [System.IO.File]::ReadAllText($options)
$text = [regex]::Replace($text, '(?m)^(PreGraphicsInitFile|AppID)=.*(\r?\n)?', '')
[System.IO.File]::WriteAllText($options, $text)

# Window mode, muted, no cursor lock.
$settings = Join-Path $GameCopy 'Settings.ini'
if (Test-Path -LiteralPath $settings) {
    $s = [System.IO.File]::ReadAllText($settings)
    foreach ($pair in @('Fullscreen=0', 'Borderless=0', 'LockCursor=0', 'AutoPause=0', 'Volume Main=0', 'Volume Music=0', 'Volume Ambient=0')) {
        $k, $v = $pair.Split('=')
        $s = [regex]::Replace($s, "(?m)^$([regex]::Escape($k))=`"[^`"\r\n]*`"", "$k=`"$v.000000`"")
    }
    [System.IO.File]::WriteAllText($settings, $s)
}

Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
public static class IsolatedDesktop {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct STARTUPINFO {
        public int cb; public string lpReserved; public string lpDesktop; public string lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2; public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
    }
    [StructLayout(LayoutKind.Sequential)]
    public struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr CreateDesktopW(string name, IntPtr device, IntPtr devmode, int flags, uint access, IntPtr sa);
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr desktop);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CreateProcessW(string app, string commandLine, IntPtr pa, IntPtr ta, bool inherit, uint flags,
        IntPtr env, string directory, ref STARTUPINFO si, out PROCESS_INFORMATION pi);
    [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr h, uint ms);
    [DllImport("kernel32.dll")] static extern bool TerminateProcess(IntPtr h, uint code);
    [DllImport("kernel32.dll")] static extern bool GetExitCodeProcess(IntPtr h, out uint code);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);

    // Returns "exit:<code>" or "timeout"; onStart receives the process id.
    public static string Run(string desktopName, string exe, string directory, int timeoutMs, out int processId) {
        IntPtr desktop = CreateDesktopW(desktopName, IntPtr.Zero, IntPtr.Zero, 0, 0x10000000u /* GENERIC_ALL */, IntPtr.Zero);
        if (desktop == IntPtr.Zero) throw new Win32Exception();
        try {
            var si = new STARTUPINFO(); si.cb = Marshal.SizeOf(typeof(STARTUPINFO)); si.lpDesktop = desktopName;
            PROCESS_INFORMATION pi;
            if (!CreateProcessW(exe, "\"" + exe + "\"", IntPtr.Zero, IntPtr.Zero, false, 0, IntPtr.Zero, directory, ref si, out pi))
                throw new Win32Exception();
            processId = pi.dwProcessId;
            try {
                if (WaitForSingleObject(pi.hProcess, (uint)timeoutMs) != 0) {
                    TerminateProcess(pi.hProcess, 1); WaitForSingleObject(pi.hProcess, 5000);
                    return "timeout";
                }
                uint code; GetExitCodeProcess(pi.hProcess, out code);
                return "exit:" + code;
            } finally { CloseHandle(pi.hThread); CloseHandle(pi.hProcess); }
        } finally { CloseDesktop(desktop); }
    }
}
'@

$processId = 0
$started = Get-Date
try {
    $result = [IsolatedDesktop]::Run($DesktopName, $exe, $GameCopy, $TimeoutSec * 1000, [ref]$processId)
} finally {
    # If this script is interrupted, never leave our own copy running.
    if ($processId) {
        $own = Get-Process -Id $processId -ErrorAction SilentlyContinue
        if ($own -and $own.Path -eq $exe) { Stop-Process -Id $processId -Force -Confirm:$false }
    }
}
"result=$result pid=$processId seconds=$([int]((Get-Date) - $started).TotalSeconds)"
$left = @(Get-Process Mirklurk -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe })
if ($left.Count) { throw 'the test copy is still running' }
