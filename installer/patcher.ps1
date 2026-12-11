# Mirklurk Korean patch: install / restore / status.
# Must run on Windows PowerShell 5.1 (no PowerShell 7 syntax). Saved as UTF-8 with BOM.
#
# data.win is classified by SHA-256 against the builds listed in manifest.json (schema 2):
#   original : an unmodified build this package was verified against (manifest builds[].originalSha256)  -> class A
#   current  : exactly what this package produces for such a build (builds[].patchedSha256, or a file this
#              package version built and recorded in the state file)                                      -> class C
#   older    : produced by an earlier version of this patch (builds[].previousPatchedSha256, or the state file) -> class C
#   unknown  : anything else (game update, another mod). Never overwritten without a check:
#              a read-only probe (UndertaleModCli, no output file) decides between
#                B  compatible but not verified: installs only after the user confirms (or -AcceptUnverified)
#                D  incompatible or suspicious: nothing is changed (exit code 2)
#
# Exit codes: 0 done, 1 error (rollback attempted), 2 incompatible file (nothing changed),
#             3 confirmation needed (non-interactive run without the matching -AcceptUnverified / -AcceptDegraded),
#             4 cancelled by the user. Codes 2, 3 and 4 never change anything.
[CmdletBinding()]
param(
    [ValidateSet('install', 'restore', 'status')][string]$Mode = 'status',
    [string]$GameDir,
    [string]$PackageDir,
    [int]$BuildTimeoutSec = 600,
    [int]$ProbeTimeoutSec = 180,
    [switch]$NonInteractive,
    # Non-interactive consent for a data.win this package has not verified: the first 8 or more characters
    # of the file's SHA-256 (valid for that one file only).
    [string]$AcceptUnverified = '',
    # Consent to skip an important patch group (for example the Korean input fix) in such an install.
    [switch]$AcceptDegraded,
    # Test hook: stop abruptly (no rollback) after the named step, to exercise recovery.
    [ValidateSet('', 'after-probe', 'after-merge', 'after-backup', 'after-state', 'after-built', 'after-replace', 'after-ini')][string]$TestCrash = '',
    # Test hook: selfcheck = make the self check of the built file fail, build = make the build fail,
    # force-merge = merge the translation even when the bundled one matches the build exactly,
    # no-english = behave as if the English text could not be read from data.win,
    # foreign-data / foreign-after-replace = another program writes a different data.win right before the
    # replacement check / right after the replacement (the rollback must then leave that file alone).
    [ValidateSet('', 'selfcheck', 'build', 'force-merge', 'no-english', 'foreign-data', 'foreign-after-replace')][string]$TestFault = ''
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# A parent shell (for example PowerShell 7) can pass its own module path, which makes Windows
# PowerShell load incompatible modules and lose basic commands. Use only the built-in modules.
if ($PSVersionTable.PSVersion.Major -le 5) { $env:PSModulePath = Join-Path $PSHOME 'Modules' }

$AppId = '3972980'
$BackupName = 'KoreanPatch_Backup'
$IniNames = @('UI.ini', 'Items.ini', 'Bestiary.ini', 'Keys.ini', 'Nature.ini')
$ReleaseUrl = 'https://github.com/msmckimgpt-tech/mirklurk-korean-patch/releases'
$KoEnvNames = @('KOPATCH_MODE', 'KOPATCH_GROUPS', 'KOPATCH_REPORT', 'KOPATCH_OUT', 'KOPATCH_EXPECT_GROUPS', 'KOPATCH_RUN')
$FailureMarkers = @('KOPATCH-FAIL', 'ScriptException', 'CompilationErrorException', 'error CS', 'Exception:')
# Share of the English keys whose text is the one the bundled translation was made for. Below it the
# game text changed so much that the translation would be mostly wrong. The value is a starting point
# (no data behind it); the game update this was made for scores 99.8%.
$MinTranslationMatch = 0.9

if (-not $PackageDir) { $PackageDir = Split-Path -Parent $PSScriptRoot }

class PatchStop : System.Exception {
    [int]$Code
    PatchStop([string]$message, [int]$code) : base($message) { $this.Code = $code }
}
function Stop-Patch([string]$message, [int]$code = 1) { throw [PatchStop]::new($message, $code) }
function Say([string]$message) { Write-Host $message }
function Step([string]$message) { Write-Host "  - $message" }

function Get-Sha([string]$path) {
    # .NET directly, so hashing does not depend on module loading.
    $stream = [System.IO.File]::Open($path, 'Open', 'Read', 'Read')
    try {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { return [System.BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '') }
        finally { $sha.Dispose() }
    } finally { $stream.Dispose() }
}

function Read-Json([string]$path) {
    return Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
}

function Get-Prop($object, [string]$name, $default = $null) {
    if ($null -eq $object) { return $default }
    $p = $object.PSObject.Properties[$name]
    if ($null -eq $p) { return $default }
    return $p.Value
}

function Get-ShortSha([string]$sha, [int]$length = 8) {
    if (-not $sha) { return '(없음)' }
    return $sha.Substring(0, [Math]::Min($length, $sha.Length))
}

# Writes through a temporary file so a crash never leaves a half-written file.
function Write-BytesAtomic([string]$path, [byte[]]$bytes) {
    $tmp = "$path.kopatch-tmp"
    [System.IO.File]::WriteAllBytes($tmp, $bytes)
    Move-Atomic $tmp $path
}

function Move-Atomic([string]$source, [string]$target) {
    for ($attempt = 1; ; $attempt++) {
        try {
            if ([System.IO.File]::Exists($target)) {
                [System.IO.File]::Replace($source, $target, [NullString]::Value)
            } else {
                [System.IO.File]::Move($source, $target)
            }
            return
        } catch [System.IO.IOException] {
            # Antivirus scanners may hold the file for a moment.
            if ($attempt -ge 5) { throw }
            Start-Sleep -Seconds 2
        }
    }
}

# The target is replaced only after the copy has the expected hash, so an older file stays
# in place (and valid) until the new one is known good.
function Copy-Verified([string]$source, [string]$target, [string]$expectedSha) {
    $tmp = "$target.kopatch-tmp"
    [System.IO.File]::Copy($source, $tmp, $true)
    if ((Get-Sha $tmp) -ne $expectedSha) {
        Remove-Item -LiteralPath $tmp -Force
        Stop-Patch "복사한 파일의 해시가 다릅니다: $target"
    }
    Move-Atomic $tmp $target
}

function Save-State($ctx, $state) {
    $json = $state | ConvertTo-Json -Depth 6
    Write-BytesAtomic $ctx.StatePath ([System.Text.Encoding]::UTF8.GetBytes($json))
}

# Copy of a state read from disk (or v1 file) that can be changed and saved again.
function ConvertTo-StateTable($state) {
    $table = [ordered]@{}
    if ($null -ne $state) { foreach ($p in $state.PSObject.Properties) { $table[$p.Name] = $p.Value } }
    return $table
}

# Temporary folders (probe results, merged translation, build report). They are outside the game
# folder and always removed when the run ends.
$script:TempDirs = New-Object System.Collections.Generic.List[string]
function New-TempWork([string]$label) {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("kopatch-$PID-$label-" + [guid]::NewGuid().ToString('N').Substring(0, 6))
    [void][System.IO.Directory]::CreateDirectory($dir)
    $script:TempDirs.Add($dir)
    return $dir
}
function Remove-TempWork {
    foreach ($dir in $script:TempDirs.ToArray()) {
        try { if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force } } catch { }
    }
    $script:TempDirs.Clear()
}

function Test-GameDir([string]$dir) {
    if (-not $dir) { return $false }
    return (Test-Path -LiteralPath (Join-Path $dir 'data.win') -PathType Leaf) -and
           (Test-Path -LiteralPath (Join-Path $dir 'Mirklurk.exe') -PathType Leaf)
}

function Find-GameDir {
    $roots = New-Object System.Collections.Generic.List[string]
    foreach ($key in 'HKCU:\Software\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam') {
        if (Test-Path $key) {
            $item = Get-ItemProperty $key
            foreach ($name in 'SteamPath', 'InstallPath') {
                $value = Get-Prop $item $name
                if ($value) { $roots.Add(($value -replace '/', '\')) }
            }
        }
    }
    $libraries = New-Object System.Collections.Generic.List[string]
    foreach ($root in $roots) {
        $libraries.Add($root)
        $vdf = Join-Path $root 'steamapps\libraryfolders.vdf'
        if (Test-Path -LiteralPath $vdf) {
            foreach ($m in [regex]::Matches((Get-Content -LiteralPath $vdf -Raw -Encoding UTF8), '"path"\s+"([^"]+)"')) {
                $libraries.Add(($m.Groups[1].Value -replace '\\\\', '\'))
            }
        }
    }
    foreach ($library in ($libraries | Select-Object -Unique)) {
        $manifest = Join-Path $library "steamapps\appmanifest_$AppId.acf"
        if (-not (Test-Path -LiteralPath $manifest)) { continue }
        $m = [regex]::Match((Get-Content -LiteralPath $manifest -Raw -Encoding UTF8), '"installdir"\s+"([^"]+)"')
        if (-not $m.Success) { continue }
        $dir = Join-Path $library ('steamapps\common\' + $m.Groups[1].Value)
        if (Test-GameDir $dir) { return $dir }
    }
    return $null
}

function Resolve-GameDir {
    if ($GameDir) {
        if (-not (Test-GameDir $GameDir)) { Stop-Patch "게임 폴더가 아닙니다: $GameDir" }
        return (Resolve-Path -LiteralPath $GameDir).ProviderPath
    }
    $found = Find-GameDir
    if ($found) { return $found }
    if (-not $NonInteractive) {
        Say 'Steam에서 게임을 자동으로 찾지 못했습니다.'
        Say 'Steam 라이브러리에서 게임을 우클릭 > 관리 > 로컬 파일 보기로 연 폴더 경로를 붙여 넣으세요.'
        $typed = (Read-Host '게임 폴더 경로').Trim().Trim('"')
        if (Test-GameDir $typed) { return (Resolve-Path -LiteralPath $typed).ProviderPath }
    }
    Stop-Patch '게임 폴더(data.win, Mirklurk.exe)를 찾지 못했습니다.'
}

# Steam's build number for the installed game (information only, never used to decide anything).
function Get-SteamBuildId($ctx) {
    try {
        $common = Split-Path -Parent $ctx.Game
        $steamapps = Split-Path -Parent $common
        $acf = Join-Path $steamapps "appmanifest_$AppId.acf"
        if (Test-Path -LiteralPath $acf) {
            $m = [regex]::Match([System.IO.File]::ReadAllText($acf), '"buildid"\s+"(\d+)"')
            if ($m.Success) { return $m.Groups[1].Value }
        }
    } catch { }
    return $null
}

# --- Running game detection -----------------------------------------------------------
function Get-FullPathSafe([string]$path) {
    if (-not $path) { return $null }
    try {
        $full = [System.IO.Path]::GetFullPath($path)
        if ($full.StartsWith('\\?\')) { $full = $full.Substring(4) }
        return $full
    } catch { return $path }
}

function Get-ProcessPath($process) {
    $path = $null
    try { $path = $process.Path } catch { }
    if ($path) { return $path }
    # Process.Path can be denied for processes in another session; WMI often still knows it.
    try {
        $cim = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$($process.Id)" -ErrorAction Stop
        if ($cim -and $cim.ExecutablePath) { return $cim.ExecutablePath }
    } catch { }
    return $null
}

# The game blocks a change only when it runs from THIS game folder, so a copy of the game
# started somewhere else (for example an isolated test) does not matter. A process named
# Mirklurk whose path cannot be read is treated as running, because that is the safe answer.
function Assert-GameClosed($ctx) {
    $prefix = (Get-FullPathSafe $ctx.Game).TrimEnd('\') + '\'
    foreach ($p in @(Get-Process -Name 'Mirklurk' -ErrorAction SilentlyContinue)) {
        # A process that is starting or exiting right now may not reveal its path for a moment.
        $path = $null
        for ($try = 1; $try -le 5; $try++) {
            $exited = $false
            try { $p.Refresh(); $exited = $p.HasExited } catch { }
            if ($exited) { break }
            $path = Get-FullPathSafe (Get-ProcessPath $p)
            if ($path) { break }
            Start-Sleep -Milliseconds 300
        }
        if ($exited) { continue }
        if (-not $path -or $path.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            Stop-Patch '게임이 실행 중입니다. 게임을 완전히 종료한 뒤 다시 실행하세요.'
        }
    }
    # Any other program started from the game folder (for example a renamed game executable).
    try {
        foreach ($c in @(Get-CimInstance -ClassName Win32_Process -ErrorAction Stop)) {
            if ($c.ProcessId -eq $PID -or -not $c.ExecutablePath) { continue }
            $path = Get-FullPathSafe $c.ExecutablePath
            if ($path.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                Stop-Patch "게임 폴더에서 실행 중인 프로그램이 있습니다($($c.Name)). 종료한 뒤 다시 실행하세요."
            }
        }
    } catch [PatchStop] { throw } catch { }
}

function Test-Package($manifest) {
    foreach ($p in $manifest.files.PSObject.Properties) {
        $path = Join-Path $PackageDir $p.Name
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            Stop-Patch "패치 파일이 없습니다: $($p.Name)`n압축을 모두 푼 폴더에서 실행했는지 확인하세요."
        }
        if ((Get-Sha $path) -ne $p.Value) {
            Stop-Patch "패치 파일이 손상되었거나 바뀌었습니다: $($p.Name)`n배포 압축 파일을 다시 받아 푸세요."
        }
    }
}

# --- Classification -----------------------------------------------------------------
# Verified builds. A schema 1 manifest (one build) is read as a list of one.
function Get-Builds($manifest) {
    $builds = Get-Prop $manifest 'builds'
    if ($builds) { return @($builds) }
    return @([pscustomobject]@{
        steamBuildId = (Get-Prop $manifest 'steamBuildId'); originalSha256 = $manifest.originalSha256
        patchedSha256 = $manifest.patchedSha256; exeSha256 = $null; translationExact = $true
        previousPatchedSha256 = @(Get-Prop $manifest 'previousPatchedSha256' @())
    })
}

function Find-BuildByOriginal($manifest, [string]$sha) {
    if (-not $sha) { return $null }
    foreach ($b in (Get-Builds $manifest)) { if ($b.originalSha256 -eq $sha) { return $b } }
    return $null
}

# Kind: original | current | older | unknown.  Build: the verified build the file belongs to (or $null;
# a file made from an original this package has not verified has no build).
function Get-GameState($ctx, $manifest, $state) {
    $sha = Get-Sha $ctx.DataWin
    $builds = Get-Builds $manifest
    $kind = 'unknown'
    $build = $null
    foreach ($b in $builds) { if ($sha -eq $b.originalSha256) { $kind = 'original'; $build = $b; break } }
    if ($kind -eq 'unknown') {
        foreach ($b in $builds) { if ($sha -eq $b.patchedSha256) { $kind = 'current'; $build = $b; break } }
    }
    if ($kind -eq 'unknown') {
        foreach ($b in $builds) {
            if (@(Get-Prop $b 'previousPatchedSha256' @()) -contains $sha) { $kind = 'older'; $build = $b; break }
        }
    }
    if ($kind -eq 'unknown') {
        # Files this installer wrote earlier (recorded in the state before the data.win was replaced).
        foreach ($name in 'patchedSha256', 'builtSha256') {
            $recorded = Get-Prop $state $name
            if ($recorded -and ($sha -eq $recorded)) {
                $kind = 'older'
                $build = Find-BuildByOriginal $manifest (Get-Prop $state 'originalSha256')
                # An unverified install finished by this very package version is current: reinstalling it
                # does not need a new decision.
                if (-not $build -and $name -eq 'patchedSha256' -and (Get-Prop $state 'trust') -eq 'unverified' -and
                    (Get-Prop $state 'phase') -eq 'installed' -and (Get-Prop $state 'patchVersion') -eq $manifest.version) {
                    $kind = 'current'
                }
                break
            }
        }
    }
    return [pscustomobject]@{ Sha = $sha; Kind = $kind; Build = $build }
}

# Which original data.win must the backup hold for the file we are looking at.
# Problem is set when the records disagree; the backup is then never used.
function Get-ExpectedOriginal($game, $state) {
    $stateOriginal = Get-Prop $state 'originalSha256'
    $stateBackup = Get-Prop $state 'backupSha256'
    $problem = $null
    $sha = $stateOriginal
    # An original needs no record: its own hash is the truth, and an old record is just stale.
    if ($game.Kind -eq 'original') { return [pscustomobject]@{ Sha = $game.Sha; Problem = $null } }
    if ($game.Build) {
        $sha = $game.Build.originalSha256
        if ($stateOriginal -and $stateOriginal -ne $sha) { $problem = '설치 기록의 원본이 이 data.win의 빌드와 다릅니다.' }
    }
    if (-not $sha) { $problem = '설치 기록이 없어 원본 백업이 어느 빌드의 것인지 확인할 수 없습니다.' }
    elseif ($stateBackup -and $stateBackup -ne $sha) { $problem = '설치 기록의 백업 해시가 원본 해시와 다릅니다.' }
    return [pscustomobject]@{ Sha = $sha; Problem = $problem }
}

function Test-Backup($ctx, [string]$expectedSha) {
    if (-not $expectedSha) { return $false }
    return (Test-Path -LiteralPath $ctx.BackupData -PathType Leaf) -and ((Get-Sha $ctx.BackupData) -eq $expectedSha)
}

function Get-BackupProblem($ctx, $manifest, [string]$expectedSha) {
    if (-not (Test-Path -LiteralPath $ctx.BackupData -PathType Leaf)) { return '원본 백업이 없습니다.' }
    $actual = Get-Sha $ctx.BackupData
    if ($actual -eq $expectedSha) { return $null }
    $other = Find-BuildByOriginal $manifest $actual
    if ($other) { return "백업은 다른 빌드(Steam $($other.steamBuildId))의 원본이라 이 data.win에 쓸 수 없습니다." }
    return '원본 백업이 손상되었거나 이 data.win의 원본이 아닙니다.'
}

# --- Settings.ini -----------------------------------------------------------------
# The game writes its default key bindings only when Settings.ini does not exist,
# so this tool never creates the file; it only edits the Language line.
# Settings.ini is handled as text and only the Language line of the first [Settings] section changes; line
# endings, a BOM and every other line stay as they were. A file this cannot read safely (UTF-16, bytes that are
# not UTF-8) is left alone.
function Read-SettingsFile($ctx) {
    if (-not (Test-Path -LiteralPath $ctx.Settings)) { return $null }
    $bytes = [System.IO.File]::ReadAllBytes($ctx.Settings)
    $bom = $false
    if ($bytes.Length -ge 2 -and (($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) -or ($bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF))) { return $null }
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $bom = $true }
    $offset = 0
    if ($bom) { $offset = 3 }
    try { $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes, $offset, $bytes.Length - $offset) }
    catch { return $null }
    return [pscustomobject]@{ Bom = $bom; Text = $text }
}

# The first [Settings] section: where its body starts (after the header, before the line break) and ends,
# and the Language line in it (Success = false when it has none).
function Find-SettingsLanguage([string]$text) {
    $head = [regex]::Match($text, '(?im)^\[settings\][ \t]*\r?$')
    if (-not $head.Success) { return $null }
    $start = $head.Index + $head.Length
    $next = [regex]::Match($text.Substring($start), '(?m)^\[')
    $end = $text.Length
    if ($next.Success) { $end = $start + $next.Index }
    $line = [regex]::Match($text.Substring($start, $end - $start), '(?im)^Language="([^"\r\n]*)"')
    return [pscustomobject]@{ Start = $start; End = $end; Line = $line }
}

function Get-SettingsLanguage($ctx) {
    $file = Read-SettingsFile $ctx
    if ($null -eq $file) { return $null }
    $found = Find-SettingsLanguage $file.Text
    if ($found -and $found.Line.Success) { return $found.Line.Groups[1].Value }
    return $null
}

function Set-SettingsLanguage($ctx, [string]$language) {
    $file = Read-SettingsFile $ctx
    if ($null -eq $file) { return $false }
    $text = $file.Text
    $found = Find-SettingsLanguage $text
    if ($null -eq $found) { return $false }
    $line = 'Language="' + $language + '"'
    if ($found.Line.Success) {
        # Cut and join as text: the new value is never read as a regular expression replacement.
        $at = $found.Start + $found.Line.Index
        $new = $text.Substring(0, $at) + $line + $text.Substring($at + $found.Line.Length)
    } else {
        $eol = "`n"
        if ($text.Contains("`r`n")) { $eol = "`r`n" }
        if ($found.Start -ge $text.Length) { $new = $text + $eol + $line }
        else {
            $at = $found.Start + 1   # after the line break that ends the header
            $new = $text.Substring(0, $at) + $line + $eol + $text.Substring($at)
        }
    }
    $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($new)
    if ($file.Bom) { $bytes = [byte[]](0xEF, 0xBB, 0xBF) + $bytes }
    Write-BytesAtomic $ctx.Settings $bytes
    return $true
}

# --- Korean language folder ---------------------------------------------------------
# sourceDir holds the five files to install: the bundled payload or the merged translation.
function Install-KoreanFiles($ctx, [string]$sourceDir) {
    [void][System.IO.Directory]::CreateDirectory($ctx.KoreanDir)
    foreach ($name in $IniNames) {
        $source = Join-Path $sourceDir $name
        Copy-Verified $source (Join-Path $ctx.KoreanDir $name) (Get-Sha $source)
    }
}

function Get-KoreanHashes($ctx) {
    $table = [ordered]@{}
    foreach ($name in $IniNames) {
        $path = Join-Path $ctx.KoreanDir $name
        if (Test-Path -LiteralPath $path) { $table[$name] = Get-Sha $path }
    }
    return $table
}

function Remove-KoreanFiles($ctx) {
    if (-not (Test-Path -LiteralPath $ctx.KoreanDir)) { return }
    foreach ($name in $IniNames) {
        foreach ($path in (Join-Path $ctx.KoreanDir $name), (Join-Path $ctx.KoreanDir "$name.kopatch-tmp")) {
            if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
        }
    }
    if (-not @(Get-ChildItem -LiteralPath $ctx.KoreanDir -Force).Count) {
        Remove-Item -LiteralPath $ctx.KoreanDir -Force
    } else {
        Step "Languages\Korean 폴더에 이 패치가 만들지 않은 파일이 있어 폴더는 남겼습니다."
    }
}

# --- UndertaleModCli ----------------------------------------------------------------
# Runs UndertaleModCli on a file with the given patch scripts (paths relative to the package's patch
# folder). The KOPATCH_* variables are exactly the ones in $environment (stale ones are removed).
# Standard input is redirected and the run has a time limit: the tool can hang when it inherits a console
# handle or reads a damaged file. Returns TimedOut, ExitCode and the log text.
function Invoke-Utmt([string]$source, [string[]]$scripts, [string]$output, [hashtable]$environment, [string]$workDir,
                     [string]$outPath, [string]$errPath, [int]$timeoutSec) {
    $cli = Join-Path $PackageDir 'tools\utmt\UndertaleModCli.exe'
    $arguments = 'load "' + $source + '"'
    foreach ($s in $scripts) { $arguments += ' -s "' + (Join-Path $PackageDir "patch\$s") + '"' }
    if ($output) { $arguments += ' -o "' + $output + '"' }
    $saved = @{}
    foreach ($n in $KoEnvNames) {
        $saved[$n] = [System.Environment]::GetEnvironmentVariable($n, 'Process')
        [System.Environment]::SetEnvironmentVariable($n, $null, 'Process')
    }
    foreach ($k in $environment.Keys) { [System.Environment]::SetEnvironmentVariable($k, [string]$environment[$k], 'Process') }
    $timedOut = $false
    $exit = $null
    $outText = ''
    $errText = ''
    try {
        # System.Diagnostics.Process, not Start-Process: Start-Process reads -WorkingDirectory (and other
        # path parameters) as a wildcard pattern, so a folder name with [ or ] made every run fail.
        # Standard input is closed at once (empty), so the tool never waits for a console.
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = $cli
        $info.Arguments = $arguments
        $info.WorkingDirectory = $workDir
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardInput = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $info.StandardErrorEncoding = [System.Text.Encoding]::UTF8
        $process = [System.Diagnostics.Process]::Start($info)
        try {
            $process.StandardInput.Close()
            $outTask = $process.StandardOutput.ReadToEndAsync()
            $errTask = $process.StandardError.ReadToEndAsync()
            if (-not $process.WaitForExit($timeoutSec * 1000)) {
                try { $process.Kill(); $process.WaitForExit(15000) | Out-Null } catch { }
                $timedOut = $true
            } else {
                $exit = $process.ExitCode
            }
            # The pipes close when the tool ends; a stray child process holding them must not hang the installer.
            if ($outTask.Wait(15000)) { $outText = $outTask.Result }
            if ($errTask.Wait(15000)) { $errText = $errTask.Result }
        } finally { $process.Dispose() }
    } finally {
        foreach ($n in $KoEnvNames) { [System.Environment]::SetEnvironmentVariable($n, $saved[$n], 'Process') }
    }
    $noBom = New-Object System.Text.UTF8Encoding($false)
    try { [System.IO.File]::WriteAllText($outPath, $outText, $noBom); [System.IO.File]::WriteAllText($errPath, $errText, $noBom) } catch { }
    return [pscustomobject]@{ TimedOut = $timedOut; ExitCode = $exit; Log = ($outText + "`n" + $errText + "`n") }
}

function Test-LogFailure([string]$log) {
    foreach ($m in $FailureMarkers) { if ($log.Contains($m)) { return $true } }
    return $false
}

# Builds the patched data.win from the verified backup with the given groups. expectedSha is the hash
# this package recorded for a verified build (a different result is never accepted); it is empty for a
# build that has not been verified. The build report and its baseline stay in reportPath's folder for the
# self check.
function Invoke-Builder($ctx, $manifest, [string]$output, [string]$expectedSha, [string[]]$groups, [string]$reportPath) {
    $groupList = @($groups)
    if ($TestFault -eq 'build') { $groupList += 'no-such-group' }
    $environment = @{ KOPATCH_MODE = 'build'; KOPATCH_GROUPS = ($groupList -join ','); KOPATCH_REPORT = $reportPath }
    $scripts = @($manifest.patchScripts)
    for ($attempt = 1; $attempt -le 2; $attempt++) {
        if (Test-Path -LiteralPath $output) { Remove-Item -LiteralPath $output -Force }
        $run = Invoke-Utmt $ctx.BackupData $scripts $output $environment $ctx.BackupDir $ctx.BuildLog "$($ctx.BuildLog).err" $BuildTimeoutSec
        if ($run.TimedOut) {
            Step "패치 생성이 ${BuildTimeoutSec}초 안에 끝나지 않았습니다. (시도 $attempt/2)"
            continue
        }
        $made = (Test-Path -LiteralPath $output) -and ((Get-Item -LiteralPath $output).Length -gt 0) -and -not (Test-LogFailure $run.Log)
        if ($made -and ((-not $expectedSha) -or ((Get-Sha $output) -eq $expectedSha))) { return }
        Step "패치 생성 결과가 예상과 다릅니다. (시도 $attempt/2, 종료 코드 $($run.ExitCode))"
        # A script that refused the request (group missing, anchor changed) fails the same way again.
        if ($run.Log.Contains('KOPATCH-FAIL')) { break }
    }
    Stop-Patch "패치된 data.win을 만들지 못했습니다. 기록: $($ctx.BuildLog)"
}

# The built file is read again by a separate process and checked (patch/support/selfcheck.csx) before it
# may replace data.win.
function Invoke-SelfCheck($ctx, [string]$built, [string]$reportPath, [string[]]$groups) {
    $expect = @($groups)
    if ($TestFault -eq 'selfcheck' -and $expect.Count -gt 1) { $expect = @($expect | Select-Object -First ($expect.Count - 1)) }
    $run = Invoke-Utmt $built @('support\selfcheck.csx') $null @{ KOPATCH_REPORT = $reportPath; KOPATCH_EXPECT_GROUPS = ($expect -join ',') } `
        $ctx.BackupDir (Join-Path $ctx.BackupDir 'selfcheck.log') (Join-Path $ctx.BackupDir 'selfcheck.log.err') $BuildTimeoutSec
    if ($run.TimedOut) { Stop-Patch "만든 파일의 자체 검사가 ${BuildTimeoutSec}초 안에 끝나지 않았습니다. data.win은 바꾸지 않았습니다." }
    if (-not $run.Log.Contains('KOPATCH-SELFCHECK ok=true')) {
        # The check prints its findings as English log lines; they are shown as detail lines, not as raw log text.
        $prefix = 'KOPATCH-SELFCHECK failure='
        $failures = @($run.Log -split "`r?`n" | Where-Object { $_.StartsWith($prefix) } | Select-Object -First 3 |
            ForEach-Object { '  - 실패한 검사: ' + $_.Substring($prefix.Length) })
        $text = "만든 파일의 자체 검사에 실패했습니다. data.win은 바꾸지 않았습니다."
        if ($failures.Count -gt 0) { $text += "`n" + ($failures -join "`n") }
        Stop-Patch ($text + "`n  자세한 기록: " + (Join-Path $ctx.BackupDir 'selfcheck.log'))
    }
    $match = [regex]::Match($run.Log, 'KOPATCH-SELFCHECK ok=true checks=(\d+)')
    if ($match.Success) { return [int]$match.Groups[1].Value }
    return 0
}

function Test-FreeSpace($ctx, [long]$needed) {
    try {
        $drive = New-Object System.IO.DriveInfo([System.IO.Path]::GetPathRoot($ctx.Game))
        $free = $drive.AvailableFreeSpace
    } catch { return }
    if ($free -lt $needed) {
        Stop-Patch ("게임 드라이브의 여유 공간이 부족합니다. 약 {0:N0}MB가 필요합니다." -f ($needed / 1MB))
    }
}

function Invoke-TestCrash([string]$step) {
    if ($TestCrash -eq $step) {
        Say "[시험] $step 직후 강제 중단"
        Remove-TempWork
        if ($script:lock) {
            $script:lock.Dispose()
            Remove-Item -LiteralPath (Join-Path $script:ctx.Game 'KoreanPatch.lock') -Force -ErrorAction SilentlyContinue
        }
        [System.Environment]::Exit(99)
    }
}

# The lock is taken only when something is about to change (not for a refusal, a cancel or a status), so a
# read-only game folder still gets the explanation instead of a lock error. Between the first look at
# data.win and the lock another run may have changed things, so the file and the record are checked again.
function Get-StateFileSha($ctx) {
    if (-not (Test-Path -LiteralPath $ctx.StatePath -PathType Leaf)) { return '' }
    return Get-Sha $ctx.StatePath
}

function Lock-ForChange($ctx, [string]$expectedDataSha) {
    if (-not $script:lock) {
        $lockPath = Join-Path $ctx.Game 'KoreanPatch.lock'
        # The OS releases this handle even if the process dies, so no stale lock can remain.
        try { $script:lock = [System.IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None') }
        catch { Stop-Patch '다른 설치/복구 작업이 실행 중이거나 게임 폴더에 쓸 수 없습니다. 아무것도 바꾸지 않았습니다.' }
    }
    if (((Get-Sha $ctx.DataWin) -ne $expectedDataSha) -or ((Get-StateFileSha $ctx) -ne $script:stateSha0)) {
        Stop-Patch '확인한 뒤에 다른 작업이 data.win이나 설치 기록을 바꿨습니다. 아무것도 바꾸지 않았습니다. 다시 실행하세요.'
    }
}

# Removes the original backup copy (and what is left of a half-written one). The logs stay.
function Remove-BackupCopy($ctx) {
    foreach ($path in $ctx.BackupData, "$($ctx.BackupData).kopatch-tmp") {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
    if ((Test-Path -LiteralPath $ctx.BackupDir) -and -not @(Get-ChildItem -LiteralPath $ctx.BackupDir -Force).Count) {
        Remove-Item -LiteralPath $ctx.BackupDir -Force
    }
}

function Remove-Backup($ctx) {
    foreach ($path in $ctx.BackupData, "$($ctx.BackupData).kopatch-tmp", $ctx.BuildTemp, $ctx.StatePath, "$($ctx.StatePath).kopatch-tmp",
                      $ctx.BuildLog, "$($ctx.BuildLog).err", (Join-Path $ctx.BackupDir 'builder.stdin'),
                      (Join-Path $ctx.BackupDir 'selfcheck.stdin'), (Join-Path $ctx.BackupDir 'selfcheck.log'),
                      (Join-Path $ctx.BackupDir 'selfcheck.log.err'), $ctx.ReportPath) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

# Writes the backup over data.win. Only called when data.win is a file this patch made, and
# only from a backup whose hash is the original recorded for that very file.
function Restore-DataWin($ctx, $manifest, [string]$expectedOriginalSha, [string]$announce = '') {
    $problem = Get-BackupProblem $ctx $manifest $expectedOriginalSha
    if ($problem) {
        Stop-Patch ("$problem 복원하지 않았습니다.`nSteam 라이브러리 > 게임 우클릭 > 속성 > 설치된 파일 > 게임 파일 무결성 확인으로 원본을 받은 뒤, '원본 복구'를 다시 실행하세요.")
    }
    if ($announce) { Step $announce }
    Test-FreeSpace $ctx ((Get-Item -LiteralPath $ctx.BackupData).Length + 50MB)
    Copy-Verified $ctx.BackupData $ctx.DataWin $expectedOriginalSha
}

# --- Patch groups and the read-only probe ----------------------------------------------
function Get-GroupDefinitions {
    return @((Read-Json (Join-Path $PackageDir 'patch\groups.json')).groups)
}

# The probe loads the file with the three patch scripts in probe mode (nothing is changed or saved, no
# output file) and the English extraction script. The report and the extracted English files stay in a
# temporary folder. The file's hash must be the same afterwards.
function Invoke-Probe($manifest, [string]$source) {
    $dir = New-TempWork 'probe'
    $report = Join-Path $dir 'probe.json'
    $english = Join-Path $dir 'English'
    $before = Get-Sha $source
    $scripts = @($manifest.patchScripts) + 'support\extract-english.csx'
    $run = Invoke-Utmt $source $scripts $null @{ KOPATCH_MODE = 'probe'; KOPATCH_REPORT = $report; KOPATCH_OUT = $english } $dir `
        (Join-Path $dir 'probe.out') (Join-Path $dir 'probe.err') $ProbeTimeoutSec
    if ((Get-Sha $source) -ne $before) { Stop-Patch '파일을 검사하는 동안 data.win이 바뀌었습니다. 아무것도 적용하지 않았습니다.' }
    $data = $null
    if ((-not $run.TimedOut) -and (Test-Path -LiteralPath $report)) { try { $data = Read-Json $report } catch { $data = $null } }
    return [pscustomobject]@{ Report = $data; EnglishDir = $english; TimedOut = $run.TimedOut; Log = $run.Log }
}

# Fatal problems found by the probe (class D). Returns the list of Korean reasons (empty: compatible).
function Get-ProbeProblems($manifest, $groupDefs, $probe) {
    $problems = New-Object System.Collections.Generic.List[string]
    $report = $probe.Report
    if ($probe.TimedOut) { $problems.Add("파일을 검사하는 데 ${ProbeTimeoutSec}초가 넘게 걸려 중단했습니다."); return $problems.ToArray() }
    if ($null -eq $report) {
        $problems.Add('파일을 읽을 수 없습니다. 잘렸거나 게임 데이터(data.win)가 아닌 파일이거나, 이 도구가 읽지 못하는 형식입니다.')
        return $problems.ToArray()
    }
    $gen8 = Get-Prop $report 'gen8'
    if ($null -eq $gen8) { $problems.Add('게임 데이터의 종류를 확인하지 못했습니다.') }
    else {
        $known = @(Get-Builds $manifest | Where-Object { $null -ne (Get-Prop $_ 'gen8') })
        if ($known.Count -gt 0) {
            $majorMinor = { param($text) ([string]$text -split '\.' | Select-Object -First 2) -join '.' }
            $same = $false
            foreach ($b in $known) {
                $g = $b.gen8
                if ((Get-Prop $g 'name') -eq (Get-Prop $gen8 'name') -and (Get-Prop $g 'bytecode') -eq (Get-Prop $gen8 'bytecode') -and
                    (& $majorMinor (Get-Prop $g 'gm')) -eq (& $majorMinor (Get-Prop $gen8 'gm'))) { $same = $true }
            }
            if (-not $same) {
                $problems.Add("게임 데이터의 종류가 이 패치가 확인한 것과 다릅니다(이름 $(Get-Prop $gen8 'name'), 바이트코드 $(Get-Prop $gen8 'bytecode'), GameMaker $(Get-Prop $gen8 'gm')).")
            }
        }
    }
    $markers = Get-Prop $report 'markers'
    $hangul = [bool](Get-Prop $markers 'hangulGlyphs' $false)
    $missKo = [bool](Get-Prop $markers 'missKo' $false)
    $codeMarkers = @(Get-Prop $markers 'codeMarkers' @())
    $groupStatus = @{}
    foreach ($g in @(Get-Prop $report 'groups' @())) { $groupStatus[[string]$g.id] = [string]$g.status }
    $anyPatched = ($groupStatus.Values | Where-Object { $_ -eq 'already-patched' } | Measure-Object).Count -gt 0
    if ($hangul -or $missKo -or $codeMarkers.Count -gt 0 -or $anyPatched) {
        if ($hangul -and -not $missKo -and $codeMarkers.Count -eq 0) {
            $problems.Add('한글 글리프가 이미 들어 있습니다. 게임이 한국어를 직접 지원하는 것 같거나 다른 한글 패치가 적용된 파일입니다. 패치가 필요 없을 수 있습니다.')
        } else {
            $problems.Add("다른 한글 패치나 수정의 흔적이 있습니다(이 설치기가 만든 기록은 없습니다). Steam의 '게임 파일 무결성 확인' 뒤에 다시 실행하세요.")
        }
    }
    foreach ($g in $groupDefs) {
        if ($g.tier -ne 'required') { continue }
        $st = $groupStatus[[string]$g.id]
        if ($st -ne 'ok' -and -not ($anyPatched -or $hangul)) {
            if (-not $st) { $st = '검사 결과 없음' }
            $problems.Add("필수 항목 '$($g.descKo)'을(를) 넣을 위치를 찾지 못했습니다($($g.id): $st). 게임 코드가 많이 바뀐 것 같습니다.")
        }
    }
    if (-not [bool](Get-Prop $report 'extractionComplete' $false)) {
        $problems.Add('영어 원문을 data.win에서 빠짐없이 읽지 못해 번역을 안전하게 합칠 수 없습니다.')
    }
    return $problems.ToArray()
}

# Decides which groups are applied. A group is applied when its probe status is ok and every group it
# requires is applied. Skipped groups keep the reason.
function Select-Groups($groupDefs, $report) {
    $status = @{}
    foreach ($g in @(Get-Prop $report 'groups' @())) { $status[[string]$g.id] = [string]$g.status }
    $selected = New-Object System.Collections.Generic.List[string]
    $skipped = New-Object System.Collections.Generic.List[object]
    foreach ($g in $groupDefs) {
        $st = $status[[string]$g.id]
        $reason = $null
        if ($st -ne 'ok') { if ($st) { $reason = $st } else { $reason = 'no-result' } }
        else {
            foreach ($r in @($g.requires)) {
                if (-not $selected.Contains([string]$r)) { $reason = "requires-$r"; break }
            }
        }
        if ($reason) {
            $skipped.Add([pscustomobject]@{ id = [string]$g.id; reason = $reason; tier = [string]$g.tier; descKo = [string]$g.descKo; impactKo = [string]$g.impactKo })
        } else { $selected.Add([string]$g.id) }
    }
    return [pscustomobject]@{ Selected = $selected.ToArray(); Skipped = $skipped.ToArray() }
}

# Code entries of the probe whose original text differs from every... from the best matching verified build.
function Get-EntryComparison($manifest, $report) {
    $entries = @(Get-Prop $report 'entries' @())
    $best = $null
    foreach ($b in (Get-Builds $manifest)) {
        $fp = Get-Prop $b 'entryFingerprints'
        if ($null -eq $fp) { continue }
        $same = 0; $changed = New-Object System.Collections.Generic.List[string]
        foreach ($e in $entries) {
            if ((Get-Prop $fp ([string]$e.name)) -eq $e.origTextSha256) { $same++ } else { $changed.Add([string]$e.name) }
        }
        if ($null -eq $best -or $same -gt $best.Same) { $best = [pscustomobject]@{ Build = $b; Same = $same; Changed = $changed.ToArray() } }
    }
    return $best
}

# --- Translation merge ---------------------------------------------------------------
function ConvertFrom-IniFile([string]$path) {
    $text = [System.IO.File]::ReadAllText($path, (New-Object System.Text.UTF8Encoding($false)))
    $sections = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($line in ($text -split "\r?\n")) {
        if ($line.Trim().Length -eq 0) { continue }
        if ($line.StartsWith('[') -and $line.EndsWith(']')) {
            $current = [pscustomobject]@{ Name = $line.Substring(1, $line.Length - 2); Keys = (New-Object System.Collections.Specialized.OrderedDictionary) }
            foreach ($other in $sections) { if ($other.Name -ceq $current.Name) { throw "중복된 섹션: $($current.Name) ($path)" } }
            $sections.Add($current)
            continue
        }
        $m = [regex]::Match($line, '^(.*?)="(.*)"$')
        if (-not $m.Success -or $null -eq $current) { throw "읽을 수 없는 줄이 있습니다(값에 줄바꿈이 있거나 키=""값"" 형식이 아닙니다): $([System.IO.Path]::GetFileName($path))" }
        if ($current.Keys.Contains($m.Groups[1].Value)) { throw "중복된 키: $($m.Groups[1].Value) ($path)" }
        $current.Keys.Add($m.Groups[1].Value, $m.Groups[2].Value)
    }
    return , $sections
}

# SHA-256 of the UTF-8 text, first 16 hex digits in lower case (tools/mlini.py source_hash).
function Get-SourceHash([string]$text, $sha) {
    return ([System.BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($text))).Replace('-', '').ToLowerInvariant()).Substring(0, 16)
}

# True when the translation of a key whose English text changed cannot be trusted any more: it uses other
# key tokens, quote markers or emphasis marks than the new English text.
function Test-FormatMismatch([string]$english, [string]$korean) {
    foreach ($token in 'FFF', 'LLL', 'RRR', 'SSS', 'UUU', 'EEE', 'XXX', 'KKK', 'QQQ', 'DDD', 'CCC', "''", '*') {
        $pattern = [regex]::Escape($token)
        if ([regex]::Matches($english, $pattern).Count -ne [regex]::Matches($korean, $pattern).Count) { return $true }
    }
    $stripped = [regex]::Replace($korean, '(FFF|LLL|RRR|SSS|UUU|EEE|XXX|KKK)\{(을/를|이/가|은/는|과/와|으로/로|이나/나)\}', '$1')
    if ($stripped.Contains('{') -or $stripped.Contains('}')) { return $true }
    return $false
}

# Result files follow the English order and format (CRLF, no BOM, key="value"). English text only ever goes
# to the game's own Korean folder, never into a report: the lists below hold key names.
function Merge-Korean([string]$englishDir, [string]$payloadDir, [string]$outDir, $hashFile) {
    $hashes = New-Object 'System.Collections.Generic.Dictionary[string,string]'
    foreach ($p in $hashFile.PSObject.Properties) { $hashes[$p.Name] = [string]$p.Value }
    $result = [pscustomobject]@{
        Translated = 0; KeptChanged = (New-Object System.Collections.Generic.List[string]); EnglishChanged = (New-Object System.Collections.Generic.List[string])
        New = (New-Object System.Collections.Generic.List[string]); Removed = (New-Object System.Collections.Generic.List[string]); Total = 0
        Unwritable = (New-Object System.Collections.Generic.List[string])
    }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    [void][System.IO.Directory]::CreateDirectory($outDir)
    try {
        foreach ($name in $IniNames) {
            $english = ConvertFrom-IniFile (Join-Path $englishDir $name)
            $korean = ConvertFrom-IniFile (Join-Path $payloadDir $name)
            $koMap = New-Object 'System.Collections.Generic.Dictionary[string,string]'
            foreach ($sec in $korean) { foreach ($k in $sec.Keys.Keys) { $koMap["$name|$($sec.Name)|$k"] = [string]$sec.Keys[$k] } }
            $seen = New-Object 'System.Collections.Generic.HashSet[string]'
            $sb = New-Object System.Text.StringBuilder
            foreach ($sec in $english) {
                [void]$sb.Append('[').Append($sec.Name).Append("]`r`n")
                foreach ($k in $sec.Keys.Keys) {
                    $id = "$name|$($sec.Name)|$k"
                    $en = [string]$sec.Keys[$k]
                    [void]$seen.Add($id)
                    $result.Total++
                    $value = $en
                    $ko = $null
                    if ($koMap.TryGetValue($id, [ref]$ko)) {
                        if ($ko.Trim().ToLowerInvariant() -eq 'unknown') { $result.New.Add($id) }
                        else {
                            $expected = $null
                            if ($hashes.TryGetValue($id, [ref]$expected) -and $expected -eq (Get-SourceHash $en $sha)) {
                                $result.Translated++
                                $value = $ko
                            } elseif (Test-FormatMismatch $en $ko) {
                                $result.EnglishChanged.Add($id)
                            } else {
                                $result.KeptChanged.Add($id)
                                $value = $ko
                            }
                        }
                    } else { $result.New.Add($id) }
                    # The game cannot read a value that contains a double quote (the file format has no escape), and the
                    # text is not changed to make it fit: that one key is left out and reported by name.
                    if ($value.Contains('"')) { $result.Unwritable.Add($id); continue }
                    [void]$sb.Append($k).Append('="').Append($value).Append("`"`r`n")
                }
            }
            foreach ($id in $koMap.Keys) { if (-not $seen.Contains($id)) { $result.Removed.Add($id) } }
            [System.IO.File]::WriteAllBytes((Join-Path $outDir $name), $utf8.GetBytes($sb.ToString()))
        }
    } finally { $sha.Dispose() }
    return $result
}

# Chooses the five Korean files to install. A build whose English text the bundled translation matches
# exactly gets the bundled files byte for byte. Otherwise the English text is read from the file's own code
# (the probe already did that for an unverified file), the translation is merged with it and the result is
# written to a temporary folder. If the English text cannot be read, a verified build falls back to the
# bundled files (with a warning); an unverified file cannot continue (Stop-Patch, exit code 2).
function Get-KoreanSource($manifest, $build, [string]$englishSourcePath, $probe, [bool]$verified) {
    $payloadDir = Join-Path $PackageDir 'payload\Korean'
    if ($verified -and $build -and [bool](Get-Prop $build 'translationExact' $false) -and $TestFault -ne 'force-merge') {
        return [pscustomobject]@{ Dir = $payloadDir; Mode = 'payload'; Merge = $null; Warning = $null }
    }
    $fail = {
        param($why)
        if ($verified) {
            return [pscustomobject]@{ Dir = $payloadDir; Mode = 'payload-fallback'; Merge = $null; Warning = "$why 번들 번역을 그대로 설치합니다. 이 빌드에서 바뀐 영어 문장은 반영되지 않을 수 있습니다." }
        }
        Stop-Patch "$why 아무것도 바꾸지 않았습니다." 2
    }
    $englishDir = $null
    $complete = $false
    if ($probe) {
        $englishDir = $probe.EnglishDir
        $complete = [bool](Get-Prop $probe.Report 'extractionComplete' $false)
    } elseif ($englishSourcePath) {
        $dir = New-TempWork 'english'
        $report = Join-Path $dir 'english.json'
        $englishDir = Join-Path $dir 'English'
        $run = Invoke-Utmt $englishSourcePath @('support\extract-english.csx') $null @{ KOPATCH_REPORT = $report; KOPATCH_OUT = $englishDir } $dir `
            (Join-Path $dir 'e.out') (Join-Path $dir 'e.err') $ProbeTimeoutSec
        if ((-not $run.TimedOut) -and (Test-Path -LiteralPath $report)) {
            try { $complete = [bool](Get-Prop (Read-Json $report) 'extractionComplete' $false) } catch { $complete = $false }
        }
    }
    if ($TestFault -eq 'no-english') { $complete = $false }
    if (-not $complete) { return (& $fail '영어 원문을 data.win에서 빠짐없이 읽지 못했습니다.') }
    $outDir = New-TempWork 'merged'
    try {
        $hashFile = Read-Json (Join-Path $PackageDir 'translation\source-hashes.json')
        $merge = Merge-Korean $englishDir $payloadDir $outDir $hashFile
    } catch {
        return (& $fail "번역을 합치지 못했습니다($($_.Exception.Message)).")
    }
    return [pscustomobject]@{ Dir = $outDir; Mode = 'merged'; Merge = $merge; Warning = $null }
}

function Get-MergeLine($korean) {
    if ($korean.Mode -ne 'merged') {
        if ($korean.Mode -eq 'payload') { return '번역: 이 빌드의 영어 원문과 같은 기준이라 번들 번역을 그대로 사용합니다.' }
        return "번역: $($korean.Warning)"
    }
    $m = $korean.Merge
    $line = ("번역: 그대로 사용 {0:N0} / 원문이 바뀐 문장 {1} (번역 유지 {2}, 영어로 대체 {3}) / 새 문장 {4}(영어로 표시) / 사라진 문장 {5}" -f
        $m.Translated, ($m.KeptChanged.Count + $m.EnglishChanged.Count), $m.KeptChanged.Count, $m.EnglishChanged.Count, $m.New.Count, $m.Removed.Count)
    if ($m.Unwritable.Count -gt 0) { $line += " / 큰따옴표가 있어 쓰지 못한 문장 $($m.Unwritable.Count)(게임에서 'unknown'으로 보일 수 있음)" }
    return $line
}

# --- Unverified files (class B) and refusals (class D) -----------------------------------
function Get-DataWinFacts($ctx, [string]$path, [string]$sha) {
    $size = (Get-Item -LiteralPath $path).Length
    $text = "  파일 지문 : $(Get-ShortSha $sha 8)... (SHA-256 $sha)`n  크기      : $size 바이트`n"
    $steam = Get-SteamBuildId $ctx
    if ($steam) { $text += "  Steam 빌드(참고): $steam`n" }
    return $text
}

function Stop-Incompatible($ctx, [string]$path, [string]$sha, [string[]]$problems) {
    $text = "이 data.win에는 한글 패치를 안전하게 적용할 수 없습니다. 아무것도 바꾸지 않았습니다.`n"
    foreach ($p in $problems) { $text += "  이유: $p`n" }
    $text += (Get-DataWinFacts $ctx $path $sha)
    $text += "  - 새 패치가 나올 때까지 기다려 주세요: $ReleaseUrl`n"
    $text += "  - 다른 수정이나 패치를 쓰고 있다면 Steam의 '게임 파일 무결성 확인' 뒤에 다시 실행하세요."
    if ((Get-SettingsLanguage $ctx) -eq 'Korean') {
        $text += "`n  - 지금 한글이 깨져 보이면 '원본 복구.bat'을 실행하세요. 게임 언어가 되돌아갑니다."
    }
    Stop-Patch $text 2
}

# Everything needed to install a data.win this package has not verified. Nothing is changed here.
# The file is probed (read only), the groups are chosen and the translation is merged; then the user decides.
function Resolve-Unverified($ctx, $manifest, [string]$path, [string]$sha) {
    $groupDefs = Get-GroupDefinitions
    Step '이 패치가 확인하지 않은 data.win입니다. 읽기 전용으로 호환성을 검사합니다. (약 15초)'
    $probe = Invoke-Probe $manifest $path
    Invoke-TestCrash 'after-probe'
    $problems = @(Get-ProbeProblems $manifest $groupDefs $probe)
    if ($problems.Count -gt 0) { Stop-Incompatible $ctx $path $sha $problems }
    $choice = Select-Groups $groupDefs $probe.Report
    foreach ($s in $choice.Skipped) {
        if ($s.tier -eq 'required') {
            Stop-Incompatible $ctx $path $sha @("필수 항목 '$($s.descKo)'을(를) 적용할 수 없습니다($($s.id): $($s.reason)). 게임 코드가 많이 바뀐 것 같습니다.")
        }
    }
    $korean = Get-KoreanSource $manifest $null $null $probe $false
    $total = $korean.Merge.Total
    if ($total -gt 0 -and ($korean.Merge.Translated / $total) -lt $MinTranslationMatch) {
        Stop-Incompatible $ctx $path $sha @(("게임 문장이 크게 바뀌었습니다(번역이 맞는 문장 {0:P0}). 번역을 그대로 쓰면 어긋나는 곳이 많아집니다." -f ($korean.Merge.Translated / $total)))
    }
    Invoke-TestCrash 'after-merge'
    $degraded = @($choice.Skipped | Where-Object { $_.tier -eq 'important' })
    return [pscustomobject]@{
        Path = $path; Sha = $sha; Probe = $probe; Groups = $choice.Selected; Skipped = $choice.Skipped
        Degraded = ($degraded.Count -gt 0); GroupCount = $groupDefs.Count; Korean = $korean
        Entries = (Get-EntryComparison $manifest $probe.Report)
    }
}

function Get-UnverifiedSummary($ctx, $manifest, $plan) {
    $text = "[확인 필요] 이 data.win은 이 패치가 직접 확인한 빌드가 아닙니다.`n"
    $text += "  게임이 업데이트됐거나 다른 수정이 적용된 파일로 보입니다. 파일을 검사한 결과 한글 패치를 적용할 수 있어 보입니다.`n"
    $text += (Get-DataWinFacts $ctx $plan.Path $plan.Sha)
    $exeSha = Get-Sha (Join-Path $ctx.Game 'Mirklurk.exe')
    $knownExe = @(Get-Builds $manifest | Where-Object { (Get-Prop $_ 'exeSha256') -eq $exeSha }).Count -gt 0
    $text += "  Mirklurk.exe: $(if ($knownExe) { '이 패치가 아는 빌드의 것' } else { '이 패치가 모르는 것' }) ($(Get-ShortSha $exeSha 8)...)`n`n"
    $text += "  - 적용할 기능: 전체 $($plan.GroupCount)개 중 $($plan.Groups.Count)개`n"
    if ($plan.Skipped.Count -eq 0) { $text += "  - 건너뛸 기능: 없음`n" }
    else {
        $text += "  - 건너뛸 기능 $($plan.Skipped.Count)개`n"
        foreach ($s in $plan.Skipped) {
            $tierText = @{ important = '중요'; optional = '선택'; required = '필수' }[$s.tier]
            $text += "      * $($s.descKo) ($tierText, $($s.reason)): $($s.impactKo)`n"
        }
    }
    if ($plan.Entries) {
        $n = $plan.Entries.Changed.Count
        if ($n -eq 0) { $text += "  - 코드가 바뀐 곳: 없음 (확인한 빌드와 같습니다)`n" }
        else {
            $names = @($plan.Entries.Changed | ForEach-Object { $_ -replace '^gml_(GlobalScript|Object)_', '' }) -join ', '
            $text += "  - 코드가 바뀐 곳: ${n}곳 ($names). 패치 위치는 찾았지만 바뀐 코드와 맞는지는 확인하지 못했습니다.`n"
        }
    }
    $text += "  - $(Get-MergeLine $plan.Korean)`n`n"
    $text += "  확인하지 못한 조합이라 드물게 글자나 화면이 어긋나거나 오류가 날 수 있습니다.`n"
    $text += "  원본은 $BackupName 폴더에 보관하며 '원본 복구'로 언제든 되돌릴 수 있습니다.`n"
    if ($plan.Degraded) {
        $text += "`n  주의: 중요한 기능이 빠진 채로 설치됩니다. 위 '건너뛸 기능'의 증상을 확인하세요.`n"
    }
    return $text
}

# The user's decision for a file this package has not verified. Returns when installation may go on;
# otherwise stops with exit code 3 (confirmation needed, non-interactive) or 4 (cancelled). Nothing changed.
function Confirm-Unverified($ctx, $manifest, $plan) {
    $summary = Get-UnverifiedSummary $ctx $manifest $plan
    Say $summary
    $short8 = Get-ShortSha $plan.Sha 8
    if ($AcceptUnverified) {
        if ($AcceptUnverified.Length -lt 8 -or -not $plan.Sha.StartsWith($AcceptUnverified, [System.StringComparison]::OrdinalIgnoreCase)) {
            Stop-Patch "-AcceptUnverified 값이 이 파일의 지문과 맞지 않습니다. 이 파일에 동의하려면 -AcceptUnverified $short8 을 쓰세요. 아무것도 바꾸지 않았습니다." 3
        }
        if ($plan.Degraded -and -not $AcceptDegraded) {
            Stop-Patch "중요한 기능이 빠지는 설치입니다. 그래도 설치하려면 -AcceptDegraded 도 함께 쓰세요. 아무것도 바꾸지 않았습니다." 3
        }
        Step "-AcceptUnverified 로 이 파일(지문 $short8)에 동의했습니다."
        return
    }
    if ($NonInteractive) {
        Stop-Patch "진행하지 않았습니다. 이 파일로 설치하려면 -AcceptUnverified $short8 을 붙여 다시 실행하세요.$(if ($plan.Degraded) { ' 중요한 기능이 빠지므로 -AcceptDegraded 도 필요합니다.' }) 아무것도 바꾸지 않았습니다." 3
    }
    $short4 = Get-ShortSha $plan.Sha 4
    for ($try = 1; $try -le 2; $try++) {
        Say "  계속하려면 파일 지문의 앞 4글자 $short4 를 입력하고 Enter 를 누르세요."
        Say '  그만두려면 그냥 Enter 를 누르세요. 아무것도 바뀌지 않습니다.'
        $typed = $null
        try { $typed = [Console]::In.ReadLine() } catch { $typed = $null }
        if ($null -eq $typed -or $typed.Trim().Length -eq 0) { break }
        if ($typed.Trim() -ieq $short4) {
            if (-not $plan.Degraded) { return }
            # Skipping an important group is a second decision (the fingerprint alone is not enough).
            Say ''
            Say '  중요한 기능이 빠진 채 설치합니다. 위 ''건너뛸 기능''의 증상을 확인하세요.'
            Say '  그래도 계속하려면 예 (또는 yes)를 입력하고 Enter 를 누르세요. 그 밖의 입력은 취소입니다.'
            $answer = $null
            try { $answer = [Console]::In.ReadLine() } catch { $answer = $null }
            if ($null -ne $answer) {
                $a = $answer.Trim()
                if ($a -ceq '예' -or $a -ieq 'yes' -or $a -ieq 'y') { return }
            }
            break
        }
        if ($try -eq 1) { Say '  입력이 파일 지문과 다릅니다. 한 번만 더 입력할 수 있습니다.' }
    }
    Stop-Patch '취소했습니다. 아무것도 바꾸지 않았습니다.' 4
}

# --- Report of what was installed ------------------------------------------------------
function Get-PatchReportText($manifest, $stateTable, $korean, $entries) {
    # The state as it will be read back (property access works on it, not on the ordered table).
    $state = $stateTable | ConvertTo-Json -Depth 6 | ConvertFrom-Json
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("Mirklurk 한글 패치 $($manifest.version) 설치 기록")
    $lines.Add("설치 시각: $((Get-Date).ToString('s'))")
    $trust = Get-Prop $state 'trust'
    if ($trust -eq 'unverified') { $lines.Add('분류: 이 패치가 확인하지 않은 파일(사용자가 확인하고 설치)') } else { $lines.Add('분류: 이 패치가 확인한 빌드의 원본') }
    $reportSteam = Get-Prop $state 'steamBuildId'
    if (-not $reportSteam) { $reportSteam = '(알 수 없음)' }
    $lines.Add("Steam 빌드: $reportSteam")
    $lines.Add("원본 data.win SHA-256: $(Get-Prop $state 'originalSha256')")
    $lines.Add("패치본 data.win SHA-256: $(Get-Prop $state 'builtSha256')")
    $groups = Get-Prop $state 'groups'
    $applied = @(Get-Prop $groups 'applied' @())
    $skipped = @(Get-Prop $groups 'skipped' @())
    $lines.Add("적용한 기능($($applied.Count)): $($applied -join ', ')")
    $lines.Add("건너뛴 기능($($skipped.Count)): $(@($skipped | ForEach-Object { "$($_.id) ($($_.reason))" }) -join ', ')")
    if ($entries) {
        $lines.Add("코드가 바뀐 곳($($entries.Changed.Count)): $(@($entries.Changed) -join ', ')")
    }
    if ($korean.Mode -eq 'merged') {
        $m = $korean.Merge
        $lines.Add('번역: 이 data.win의 영어 원문과 번들 번역을 합쳤습니다.')
        $lines.Add(("  그대로 사용 {0}, 원문이 바뀐 문장 {1}, 새 문장 {2}, 사라진 문장 {3} (영어 문장 {4}개)" -f $m.Translated, ($m.KeptChanged.Count + $m.EnglishChanged.Count), $m.New.Count, $m.Removed.Count, $m.Total))
        $lines.Add("원문이 바뀌어 번역을 유지한 키($($m.KeptChanged.Count)): 새 영어 문장과 비교해 확인하세요.")
        foreach ($id in $m.KeptChanged) { $lines.Add("  $id") }
        $lines.Add("원문이 바뀌고 형식이 달라 영어로 대체한 키($($m.EnglishChanged.Count)):")
        foreach ($id in $m.EnglishChanged) { $lines.Add("  $id") }
        $lines.Add("새 키(영어로 표시, $($m.New.Count)):")
        foreach ($id in $m.New) { $lines.Add("  $id") }
        $lines.Add("사라진 키(제외, $($m.Removed.Count)):")
        foreach ($id in $m.Removed) { $lines.Add("  $id") }
        $lines.Add("값에 큰따옴표가 있어 INI에 쓰지 못한 키($($m.Unwritable.Count)): 게임이 읽을 수 없는 형식이라 뺐습니다. 게임에서 'unknown'으로 보일 수 있습니다.")
        foreach ($id in $m.Unwritable) { $lines.Add("  $id") }
    } elseif ($korean.Mode -eq 'payload') {
        $lines.Add('번역: 이 빌드의 영어 원문과 같은 기준이라 번들 번역을 그대로 설치했습니다.')
    } else {
        $lines.Add("번역: $($korean.Warning)")
    }
    $lines.Add('(영어 원문 문장은 이 기록에 넣지 않았습니다. 키 이름만 적습니다.)')
    return (($lines -join "`r`n") + "`r`n")
}

# --- Install ------------------------------------------------------------------------
function Invoke-Install($ctx, $manifest, $state) {
    $game = Get-GameState $ctx $manifest $state
    $plan = $null          # set for a file this package has not verified (class B)
    $build = $game.Build

    if ($game.Kind -eq 'unknown') {
        $plan = Resolve-Unverified $ctx $manifest $ctx.DataWin $game.Sha
        Confirm-Unverified $ctx $manifest $plan
        $expected = [pscustomobject]@{ Sha = $game.Sha; Problem = $null }
    } else {
        $expected = Get-ExpectedOriginal $game $state
        if ($game.Kind -ne 'original' -and $expected.Problem) {
            Stop-Patch "$($expected.Problem) 아무것도 바꾸지 않았습니다.`nSteam에서 '게임 파일 무결성 확인'을 한 뒤 다시 설치하세요."
        }
        if (-not $build -and $game.Kind -eq 'older') {
            # Made earlier from an original this package has not verified: needs the backup, and a new decision.
            $build = Find-BuildByOriginal $manifest $expected.Sha
        }
        if (-not $build -and $game.Kind -ne 'current') {
            $problem = Get-BackupProblem $ctx $manifest $expected.Sha
            if ($problem) {
                Stop-Patch "이전 설치의 원본 백업을 쓸 수 없습니다. $problem`nSteam에서 '게임 파일 무결성 확인'을 한 뒤 다시 설치하세요."
            }
            $plan = Resolve-Unverified $ctx $manifest $ctx.BackupData $expected.Sha
            Confirm-Unverified $ctx $manifest $plan
        } elseif (-not $build) {
            # An unverified install of this very version: only the Korean files are refreshed (below).
            $build = $null
        }
    }
    $originalSha = $expected.Sha
    $verified = ($null -ne $build)
    $trust = 'verified'
    if (-not $verified) { $trust = 'unverified' }
    $patchedSha = $null
    if ($verified) { $patchedSha = $build.patchedSha256 }

    if ((Test-Path -LiteralPath $ctx.KoreanDir) -and ($null -eq $state)) {
        foreach ($name in $IniNames) {
            $there = Join-Path $ctx.KoreanDir $name
            if ((Test-Path -LiteralPath $there) -and ((Get-Sha $there) -ne (Get-Sha (Join-Path $PackageDir "payload\Korean\$name")))) {
                Stop-Patch "이 패치가 만들지 않은 Languages\Korean 폴더가 이미 있습니다. 아무것도 바꾸지 않았습니다."
            }
        }
    }
    if ($game.Kind -eq 'older' -and $verified) {
        $problem = Get-BackupProblem $ctx $manifest $originalSha
        if ($problem) {
            Stop-Patch "이전 버전 패치의 원본 백업을 쓸 수 없습니다. $problem`nSteam에서 '게임 파일 무결성 확인'을 한 뒤 다시 설치하세요."
        }
    }

    $backupUsable = Test-Backup $ctx $originalSha
    if ($game.Kind -eq 'current' -and -not $backupUsable) {
        Step '경고: 쓸 수 있는 원본 백업이 없습니다. 한국어 파일만 다시 설치하며, 원본 복구는 Steam의 게임 파일 무결성 확인으로 해야 합니다.'
    }

    # The Korean files to install and the groups the patched file will have.
    if ($plan) {
        $korean = $plan.Korean
        $groupIds = $plan.Groups
        $skipped = $plan.Skipped
    } else {
        $groupIds = @(Get-GroupDefinitions | ForEach-Object { [string]$_.id })
        $skipped = @()
        $englishSource = $null
        if ($game.Kind -eq 'original') { $englishSource = $ctx.DataWin }
        elseif ($backupUsable) { $englishSource = $ctx.BackupData }
        if (-not $verified -and -not $backupUsable) {
            # An unverified install of this version whose backup is gone: leave the Korean files as they are.
            $korean = $null
        } else {
            $korean = Get-KoreanSource $manifest $build $englishSource $null $verified
        }
        if ($game.Kind -eq 'current' -and -not $verified -and $state) {
            $oldGroups = Get-Prop $state 'groups'
            $groupIds = @(Get-Prop $oldGroups 'applied' @())
            $skipped = @(Get-Prop $oldGroups 'skipped' @())
        }
    }
    if ($korean -and $korean.Warning) { Step "경고: $($korean.Warning)" }
    if ($korean -and $korean.Mode -eq 'merged') { Step (Get-MergeLine $korean) }

    $previousLanguage = $null
    if ((Get-Prop $state 'phase') -ne 'released') { $previousLanguage = Get-Prop $state 'previousLanguage' }
    if (-not $previousLanguage) {
        $current = Get-SettingsLanguage $ctx
        if ($current -and $current -ne 'Korean') { $previousLanguage = $current } else { $previousLanguage = 'English' }
    }

    Lock-ForChange $ctx $game.Sha
    [void][System.IO.Directory]::CreateDirectory($ctx.BackupDir)
    $backupMadeNow = $false   # true when this run wrote the backup copy (a failed run then removes it again)
    if ($game.Kind -eq 'original' -or $game.Kind -eq 'unknown') {
        # A backup left by an earlier build (stale) is replaced only after the new copy is verified.
        if (-not $backupUsable) {
            Test-FreeSpace $ctx ((Get-Item -LiteralPath $ctx.DataWin).Length * 2 + 100MB)
            if (Test-Path -LiteralPath $ctx.BackupData) { Step '남아 있던 이전 백업을 현재 원본으로 교체합니다.' }
            else { Step '원본 data.win을 백업합니다.' }
            Copy-Verified $ctx.DataWin $ctx.BackupData $originalSha
            $backupMadeNow = $true
        }
    }
    Invoke-TestCrash 'after-backup'

    $backupSha = $null
    if (Test-Backup $ctx $originalSha) { $backupSha = $originalSha }
    $steamId = $null
    if ($build) { $steamId = Get-Prop $build 'steamBuildId' } elseif ($state -and $game.Kind -eq 'current') { $steamId = Get-Prop $state 'steamBuildId' } else { $steamId = Get-SteamBuildId $ctx }
    if (-not $steamId) { $steamId = Get-SteamBuildId $ctx }
    $newState = [ordered]@{
        schema = 2; phase = 'applying'; version = $manifest.version; patchVersion = $manifest.version; trust = $trust
        originalSha256 = $originalSha; backupSha256 = $backupSha
        exeSha256 = (Get-Sha (Join-Path $ctx.Game 'Mirklurk.exe')); steamBuildId = $steamId
        groups = [ordered]@{ applied = @($groupIds); skipped = @($skipped | ForEach-Object { [ordered]@{ id = $_.id; reason = $_.reason } }) }
        merge = $null; entriesCompared = $false; changedEntries = @()
        builtSha256 = $null; patchedSha256 = $null; koreanSha256 = $null
        previousLanguage = $previousLanguage; stale = $false
        updatedAt = (Get-Date).ToString('s')
    }
    if ($korean -and $korean.Mode -eq 'merged') {
        $m = $korean.Merge
        $newState.merge = [ordered]@{ translated = $m.Translated; changedKept = $m.KeptChanged.Count; changedEnglish = $m.EnglishChanged.Count; new = $m.New.Count; removed = $m.Removed.Count; unwritable = $m.Unwritable.Count }
    }
    if ($plan -and $plan.Entries) { $newState.entriesCompared = $true; $newState.changedEntries = @($plan.Entries.Changed) }
    if ($game.Kind -eq 'current' -and -not $verified -and $state) {
        # Same file, same decision: keep what was recorded for it.
        if (-not $newState.merge) { $newState.merge = Get-Prop $state 'merge' }
        $newState.builtSha256 = Get-Prop $state 'builtSha256'
        if ([bool](Get-Prop $state 'entriesCompared' $false)) { $newState.entriesCompared = $true; $newState.changedEntries = @(Get-Prop $state 'changedEntries' @()) }
    }
    Save-State $ctx $newState
    Invoke-TestCrash 'after-state'

    $reportEntries = $null
    if ($plan) { $reportEntries = $plan.Entries }
    elseif ($newState.entriesCompared) { $reportEntries = [pscustomobject]@{ Changed = @($newState.changedEntries) } }
    try {
        if ($game.Kind -ne 'current') {
            Test-FreeSpace $ctx ((Get-Item -LiteralPath $ctx.DataWin).Length + 100MB)
            Step '원본에서 한글 패치본을 만듭니다. (보통 1분 안에 끝납니다)'
            $workDir = New-TempWork 'build'
            $buildReport = Join-Path $workDir 'build.json'
            Invoke-Builder $ctx $manifest $ctx.BuildTemp $patchedSha $groupIds $buildReport
            Step '만든 파일을 다시 읽어 검사합니다.'
            $checks = Invoke-SelfCheck $ctx $ctx.BuildTemp $buildReport $groupIds
            Step "자체 검사를 통과했습니다. (검사 ${checks}개)"
            # Recorded before the replacement, so a crash right after it still shows the file is ours.
            $newState.builtSha256 = Get-Sha $ctx.BuildTemp
            $newState.updatedAt = (Get-Date).ToString('s')
            Save-State $ctx $newState
            Invoke-TestCrash 'after-built'
            Assert-GameClosed $ctx
            if ($TestFault -eq 'foreign-data') { [System.IO.File]::WriteAllText($ctx.DataWin, 'data.win written by another program during the install') }
            if ((Get-Sha $ctx.DataWin) -ne $game.Sha) { Stop-Patch '작업 중에 data.win이 바뀌었습니다. 교체하지 않았습니다.' }
            Step 'data.win을 교체합니다.'
            Move-Atomic $ctx.BuildTemp $ctx.DataWin
            if ($TestFault -eq 'foreign-after-replace') { [System.IO.File]::WriteAllText($ctx.DataWin, 'data.win written by another program after the replacement') }
        } elseif ($verified) {
            $newState.builtSha256 = $game.Sha
        }
        Invoke-TestCrash 'after-replace'
        if ($korean) {
            Step '한국어 언어 파일을 설치합니다.'
            Install-KoreanFiles $ctx $korean.Dir
        } else {
            Step '원본 백업이 없어 한국어 파일은 그대로 두었습니다.'
        }
        Invoke-TestCrash 'after-ini'
        $languageSet = Set-SettingsLanguage $ctx 'Korean'
        $finalSha = Get-Sha $ctx.DataWin
        $wanted = $patchedSha
        if (-not $verified) { $wanted = $newState.builtSha256 }
        if ($finalSha -ne $wanted) { Stop-Patch '설치 후 data.win 확인에 실패했습니다.' }
        $newState.phase = 'installed'
        $newState.patchedSha256 = $finalSha
        $newState.koreanSha256 = Get-KoreanHashes $ctx
        $newState.updatedAt = (Get-Date).ToString('s')
        if ($korean) {
            try {
                [System.IO.File]::WriteAllBytes($ctx.ReportPath, (New-Object System.Text.UTF8Encoding($true)).GetPreamble() + [System.Text.Encoding]::UTF8.GetBytes((Get-PatchReportText $manifest $newState $korean $reportEntries)))
            } catch { Step "설치 기록(patch-report.txt)을 쓰지 못했습니다: $($_.Exception.Message)" }
        }
        Save-State $ctx $newState
    } catch {
        $failure = $_
        Say ''
        Say '설치에 실패해 설치 전 상태로 되돌립니다.'
        try {
            if (Test-Path -LiteralPath $ctx.BuildTemp) { Remove-Item -LiteralPath $ctx.BuildTemp -Force }
            # data.win is written back only when it is a file this run knows: the original, the file this run
            # built, or the file it started from. Anything else was put there by someone else in the meantime
            # (a Steam update, another program) and is never overwritten with the older backup.
            $nowSha = Get-Sha $ctx.DataWin
            $known = @($originalSha, $newState.builtSha256, $game.Sha) | Where-Object { $_ }
            $foreignData = $false
            if ($nowSha -ne $originalSha) {
                if ($known -contains $nowSha) { Restore-DataWin $ctx $manifest $originalSha }
                else { $foreignData = $true }
            }
            Remove-KoreanFiles $ctx
            if ((Get-SettingsLanguage $ctx) -eq 'Korean') { $null = Set-SettingsLanguage $ctx $previousLanguage }
            Remove-Item -LiteralPath $ctx.StatePath -Force
            if (Test-Path -LiteralPath $ctx.ReportPath) { Remove-Item -LiteralPath $ctx.ReportPath -Force }
            if ($foreignData) {
                Say 'data.win이 설치 도중 이 설치기가 아는 파일(원본, 만든 파일)이 아닌 다른 파일로 바뀌었습니다(Steam 업데이트 등).'
                Say '그 파일은 건드리지 않았습니다. 한국어 파일과 설치 기록은 지웠습니다.'
                if (Test-Path -LiteralPath $ctx.BackupData) { Say "$BackupName 폴더의 백업은 바뀌기 전 파일의 원본이라 남겨 두었고, 다음 설치 때 현재 원본으로 교체합니다." }
                Say "게임이 이상하면 Steam에서 '게임 파일 무결성 확인'을 하세요."
            } else {
                $wasInstalled = ($game.Kind -eq 'current' -or $game.Kind -eq 'older')
                if ($wasInstalled) { Say '이전에 설치된 한글 패치도 함께 걷어내고 data.win을 원본으로 되돌렸습니다.' }
                else { Say 'data.win을 원본 상태로 되돌렸습니다.' }
                if ($backupMadeNow) {
                    Remove-BackupCopy $ctx
                    Say "이번 설치가 새로 만든 원본 백업은 지웠습니다(원본이 data.win에 그대로 있습니다). 실패 기록이 있으면 $BackupName 폴더에 남아 있습니다."
                } elseif (Test-Path -LiteralPath $ctx.BackupData) {
                    Say "원본 백업은 이전부터 있던 것이라 $BackupName 폴더에 그대로 남겨 두었습니다. '원본 복구'를 실행하면 지워집니다."
                }
            }
        } catch {
            Say "되돌리기에도 실패했습니다: $($_.Exception.Message)"
            Say "'원본 복구'를 실행하거나 Steam에서 '게임 파일 무결성 확인'을 하세요."
        }
        throw $failure
    }

    Say ''
    $buildText = ''
    if ($steamId) { $buildText = " (Steam 빌드 $steamId)" }
    if ($verified) { Say "한글 패치 $($manifest.version) 설치를 마쳤습니다.$buildText" }
    else { Say "한글 패치 $($manifest.version) 설치를 마쳤습니다.$buildText 이 패치가 확인하지 않은 파일에 설치했습니다. 이상하면 '원본 복구'를 실행하세요." }
    if ($newState.groups.skipped.Count -gt 0) { Say "건너뛴 기능: $(@($newState.groups.skipped | ForEach-Object { $_.id }) -join ', ')" }
    if ($languageSet) { Say '게임 언어를 Korean으로 설정했습니다. Steam에서 평소처럼 실행하세요.' }
    else { Say "게임을 실행한 뒤 메인 메뉴의 언어(Languages) 메뉴에서 'Korean'을 선택하세요." }
    if ($korean) { Say "자세한 기록: $($ctx.ReportPath)" }
}

# --- Restore ------------------------------------------------------------------------
function Invoke-Restore($ctx, $manifest, $state) {
    $game = Get-GameState $ctx $manifest $state
    # A file this package does not know that is byte for byte the backup is the original it was made from
    # (an interrupted install of an unverified build): nothing to restore, only the leftovers to clean.
    if ($game.Kind -eq 'unknown' -and (Test-Path -LiteralPath $ctx.BackupData -PathType Leaf) -and ((Get-Sha $ctx.BackupData) -eq $game.Sha)) {
        $game = [pscustomobject]@{ Sha = $game.Sha; Kind = 'original'; Build = $null }
    }
    $hasTraces = ($null -ne $state) -or (Test-Path -LiteralPath $ctx.KoreanDir) -or (Test-Path -LiteralPath $ctx.BackupDir)
    if (($game.Kind -eq 'original') -and -not $hasTraces) {
        Say '설치된 한글 패치가 없습니다. 바꾼 것이 없습니다.'
        return
    }
    $previousLanguage = Get-Prop $state 'previousLanguage' 'English'

    $madeByPatch = ($game.Kind -eq 'current' -or $game.Kind -eq 'older')
    $expected = $null
    if ($madeByPatch) {
        # data.win is a file this patch made. The backup must be the original recorded for it.
        $expected = Get-ExpectedOriginal $game $state
        if ($expected.Problem) {
            Stop-Patch "$($expected.Problem) data.win을 복원하지 않았습니다.`nSteam에서 '게임 파일 무결성 확인'을 한 뒤 '원본 복구'를 다시 실행하세요."
        }
        # Refused here, before anything is announced or locked, when the backup cannot be used.
        $backupProblem = Get-BackupProblem $ctx $manifest $expected.Sha
        if ($backupProblem) {
            Stop-Patch ("$backupProblem 복원하지 않았습니다.`nSteam 라이브러리 > 게임 우클릭 > 속성 > 설치된 파일 > 게임 파일 무결성 확인으로 원본을 받은 뒤, '원본 복구'를 다시 실행하세요.")
        }
    }
    Lock-ForChange $ctx $game.Sha
    if ($madeByPatch) { Restore-DataWin $ctx $manifest $expected.Sha '백업한 원본 data.win을 복원합니다.' }
    Step '한국어 언어 파일을 지웁니다.'
    Remove-KoreanFiles $ctx
    if ((Get-SettingsLanguage $ctx) -eq 'Korean') {
        if (Set-SettingsLanguage $ctx $previousLanguage) { Step "게임 언어를 $previousLanguage(으)로 되돌렸습니다." }
    }

    if ($game.Kind -ne 'unknown') {
        Remove-Backup $ctx
        if ((Test-Path -LiteralPath $ctx.BackupDir) -and -not @(Get-ChildItem -LiteralPath $ctx.BackupDir -Force).Count) {
            Remove-Item -LiteralPath $ctx.BackupDir -Force
        }
        Say ''
        Say '원본 상태로 복구했습니다. data.win이 원본과 같은 것을 확인했습니다. 세이브는 그대로입니다.'
    } else {
        # Only logs of a failed install are left (no backup copy, no record): nothing to keep.
        if ($null -eq $state -and -not (Test-Path -LiteralPath $ctx.BackupData)) {
            Remove-Backup $ctx
            if ((Test-Path -LiteralPath $ctx.BackupDir) -and -not @(Get-ChildItem -LiteralPath $ctx.BackupDir -Force).Count) {
                Remove-Item -LiteralPath $ctx.BackupDir -Force
            }
        }
        # data.win was replaced by something else (game update, another mod). The backup now belongs
        # to an older file, so it is kept but marked and never written over the new file.
        if ($null -ne $state) {
            $table = ConvertTo-StateTable $state
            $table['phase'] = 'released'
            $table['stale'] = $true
            $table['updatedAt'] = (Get-Date).ToString('s')
            if (-not $table.Contains('schema')) { $table['schema'] = 2 }
            Save-State $ctx $table
        }
        Say ''
        Say '한국어 파일과 언어 설정은 정리했습니다.'
        if ($null -eq $state) {
            # Without the install record there is no proof that this file is ours (it may be the result of an
            # install whose record was lost, or a game update), so it is left alone.
            Say '설치 기록(state.json)이 없고 data.win도 이 패치가 아는 파일이 아니어서, 이 패치가 만든 파일인지 확인할 수 없어 건드리지 않았습니다.'
            if (Test-Path -LiteralPath $ctx.BackupData) {
                Say "$BackupName 폴더의 백업(data.win.original)은 지우지 않고 남겨 두었습니다. 이 패치가 만든 파일이라면 그 백업이 원본일 수 있습니다."
                Say "확실하지 않으면 Steam에서 '게임 파일 무결성 확인'으로 원본을 받으세요."
            } else {
                Say "원본이 필요하면 Steam에서 '게임 파일 무결성 확인'을 하세요."
            }
        } else {
            Say 'data.win은 이 패치가 만든 파일이 아니어서(게임 업데이트 등) 건드리지 않았습니다.'
            Say "원본이 필요하면 Steam에서 '게임 파일 무결성 확인'을 하세요. 예전 백업은 $BackupName 폴더에 남겨 두었고, 다음 설치 때 현재 원본으로 교체합니다."
        }
    }
}

function Invoke-Status($ctx, $manifest, $state) {
    $game = Get-GameState $ctx $manifest $state
    $steamText = ''
    if ($game.Build) { $steamText = " (Steam $($game.Build.steamBuildId))" }
    elseif ($game.Kind -eq 'current' -or $game.Kind -eq 'older') { $recordedBuild = Get-Prop $state 'steamBuildId'; if ($recordedBuild) { $steamText = " (Steam $recordedBuild)" } }
    $trustText = ''
    if (($game.Kind -eq 'current' -or $game.Kind -eq 'older') -and -not $game.Build) { $trustText = ', 이 패치가 확인하지 않은 파일에 설치됨' }
    $names = @{
        original = "원본 (패치 안 됨)$steamText"; current = "한글 패치 $($manifest.version) 적용됨$steamText$trustText"
        older = "이전 버전 한글 패치 적용됨$steamText$trustText"; unknown = '알 수 없음 (게임 업데이트 또는 다른 수정)'
    }
    Say "data.win : $($names[$game.Kind])"
    Say "언어 폴더: $(if (Test-Path -LiteralPath $ctx.KoreanDir) { '있음' } else { '없음' })"
    Say "게임 언어: $(Get-SettingsLanguage $ctx)"
    # A record and a backup made for a data.win that is no longer there (the game was updated).
    $stale = $false
    if ($null -ne $state -and ($game.Kind -eq 'unknown' -or $game.Kind -eq 'original')) {
        $recorded = Get-Prop $state 'patchedSha256'
        $stateOriginal = Get-Prop $state 'originalSha256'
        if ((Get-Prop $state 'stale' $false) -or ($recorded -and $recorded -ne $game.Sha) -or ($stateOriginal -and $stateOriginal -ne $game.Sha -and (Get-Prop $state 'phase') -eq 'installed')) { $stale = $true }
    }
    $backupText = '없음'
    if (Test-Path -LiteralPath $ctx.BackupData -PathType Leaf) {
        $expected = Get-ExpectedOriginal $game $state
        if ($game.Kind -eq 'unknown' -and (Get-Sha $ctx.BackupData) -eq $game.Sha) { $backupText = '정상 (지금의 data.win과 같은 원본)' }
        elseif ($game.Kind -eq 'unknown' -or $stale) { $backupText = '오래된 백업(다른 빌드의 원본). 다음 설치 때 교체합니다.' }
        elseif ($expected.Sha -and -not $expected.Problem -and (Test-Backup $ctx $expected.Sha)) { $backupText = '정상' }
        else { $backupText = '손상되었거나 이 data.win의 것이 아님' }
    }
    Say "원본 백업: $backupText"
    if (Get-Prop $state 'phase') {
        $phaseText = [string]$state.phase
        if ($stale) { $phaseText += ' (낡은 기록: 지금의 data.win은 이 기록의 파일이 아닙니다. 게임이 업데이트됐거나 data.win이 바뀐 것 같습니다)' }
        Say "기록 상태: $phaseText"
        $groups = Get-Prop $state 'groups'
        $skipped = @(Get-Prop $groups 'skipped' @())
        if ($skipped.Count -gt 0 -and -not $stale) { Say "건너뛴 기능: $(@($skipped | ForEach-Object { $_.id }) -join ', ')" }
    }
}

# --- Main ---------------------------------------------------------------------------
$exitCode = 0
$lock = $null
$ctx = $null
$stateSha0 = ''   # hash of state.json when the run began (Lock-ForChange compares it)
try {
    try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
    $manifestPath = Join-Path $PackageDir 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath)) {
        Stop-Patch "manifest.json이 없습니다. 압축을 모두 푼 폴더에서 실행하세요."
    }
    $manifest = Read-Json $manifestPath
    Say "Mirklurk 한글 패치 $($manifest.version)"
    $game = Resolve-GameDir
    Say "게임 폴더: $game"
    $backup = Join-Path $game $BackupName
    $ctx = [pscustomobject]@{
        Game = $game; DataWin = Join-Path $game 'data.win'; Settings = Join-Path $game 'Settings.ini'
        KoreanDir = Join-Path $game 'Languages\Korean'; BackupDir = $backup
        BackupData = Join-Path $backup 'data.win.original'; BuildTemp = Join-Path $backup 'data.win.build'
        StatePath = Join-Path $backup 'state.json'; BuildLog = Join-Path $backup 'build.log'
        ReportPath = Join-Path $backup 'patch-report.txt'
    }
    if ($Mode -ne 'status') {
        Assert-GameClosed $ctx
        # The lock is taken later, right before the first change (Lock-ForChange).
        if ($Mode -eq 'install') {
            Step '패치 파일을 확인합니다.'
            Test-Package $manifest
        }
    }
    $state = $null
    if (Test-Path -LiteralPath $ctx.StatePath) {
        try { $state = Read-Json $ctx.StatePath } catch { $state = $null }
    }
    $stateSha0 = Get-StateFileSha $ctx
    if ($state -and (Get-Prop $state 'phase') -eq 'applying' -and $Mode -ne 'status') {
        Step '이전 설치가 끝나지 않은 기록이 있습니다. 현재 파일 상태를 확인해 이어서 처리합니다.'
    }
    switch ($Mode) {
        'install' { Invoke-Install $ctx $manifest $state }
        'restore' { Invoke-Restore $ctx $manifest $state }
        'status' { Invoke-Status $ctx $manifest $state }
    }
} catch {
    $exitCode = 1
    Say ''
    if ($_.Exception.GetType().Name -eq 'PatchStop') {
        $label = @{ 2 = '[중단]'; 3 = '[확인 필요]'; 4 = '[취소]' }[[int]$_.Exception.Code]
        if (-not $label) { $label = '[중단]' }
        Say "$label $($_.Exception.Message)"
        $exitCode = $_.Exception.Code
    } else {
        Say "[오류] $($_.Exception.Message)"
        Say $_.InvocationInfo.PositionMessage
    }
} finally {
    Remove-TempWork
    if ($lock) {
        $lock.Dispose()
        Remove-Item -LiteralPath (Join-Path $ctx.Game 'KoreanPatch.lock') -Force -ErrorAction SilentlyContinue
    }
}
exit $exitCode
