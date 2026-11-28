# Mirklurk Korean patch: install / restore / status.
# Must run on Windows PowerShell 5.1 (no PowerShell 7 syntax). Saved as UTF-8 with BOM.
#
# data.win is classified by SHA-256:
#   original : the supported unmodified build
#   current  : exactly what this package produces
#   older    : produced by an earlier version of this patch (recorded in the state file / manifest)
#   unknown  : anything else (game update, another mod) -> data.win is never overwritten
[CmdletBinding()]
param(
    [ValidateSet('install', 'restore', 'status')][string]$Mode = 'status',
    [string]$GameDir,
    [string]$PackageDir,
    [int]$BuildTimeoutSec = 600,
    [switch]$NonInteractive,
    # Test hook: stop abruptly (no rollback) after the named step, to exercise recovery.
    [ValidateSet('', 'after-backup', 'after-state', 'after-replace', 'after-ini')][string]$TestCrash = ''
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# A parent shell (for example PowerShell 7) can pass its own module path, which makes Windows
# PowerShell load incompatible modules and lose basic commands. Use only the built-in modules.
if ($PSVersionTable.PSVersion.Major -le 5) { $env:PSModulePath = Join-Path $PSHOME 'Modules' }

$AppId = '3972980'
$BackupName = 'KoreanPatch_Backup'
$IniNames = @('UI.ini', 'Items.ini', 'Bestiary.ini', 'Keys.ini', 'Nature.ini')

if (-not $PackageDir) { $PackageDir = Split-Path -Parent $PSScriptRoot }

class PatchStop : System.Exception {
    PatchStop([string]$message) : base($message) {}
}
function Stop-Patch([string]$message) { throw [PatchStop]::new($message) }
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
    $json = $state | ConvertTo-Json -Depth 5
    Write-BytesAtomic $ctx.StatePath ([System.Text.Encoding]::UTF8.GetBytes($json))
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

function Assert-GameClosed($ctx) {
    $prefix = $ctx.Game.TrimEnd('\') + '\'
    foreach ($p in @(Get-Process -Name 'Mirklurk' -ErrorAction SilentlyContinue)) {
        $path = $null
        try { $path = $p.Path } catch { }
        if (-not $path -or $path.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            Stop-Patch '게임이 실행 중입니다. 게임을 완전히 종료한 뒤 다시 실행하세요.'
        }
    }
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

function Get-GameState($ctx, $manifest, $state) {
    $sha = Get-Sha $ctx.DataWin
    if ($sha -eq $manifest.originalSha256) { $kind = 'original' }
    elseif ($sha -eq $manifest.patchedSha256) { $kind = 'current' }
    elseif (($sha -eq (Get-Prop $state 'patchedSha256')) -or (@(Get-Prop $manifest 'previousPatchedSha256' @()) -contains $sha)) { $kind = 'older' }
    else { $kind = 'unknown' }
    return [pscustomobject]@{ Sha = $sha; Kind = $kind }
}

function Test-Backup($ctx, $manifest) {
    return (Test-Path -LiteralPath $ctx.BackupData -PathType Leaf) -and ((Get-Sha $ctx.BackupData) -eq $manifest.originalSha256)
}

# --- Settings.ini -----------------------------------------------------------------
# The game writes its default key bindings only when Settings.ini does not exist,
# so this tool never creates the file; it only edits the Language line.
function Get-SettingsLanguage($ctx) {
    if (-not (Test-Path -LiteralPath $ctx.Settings)) { return $null }
    $m = [regex]::Match([System.IO.File]::ReadAllText($ctx.Settings), '(?m)^Language="([^"\r\n]*)"')
    if ($m.Success) { return $m.Groups[1].Value }
    return $null
}

function Set-SettingsLanguage($ctx, [string]$language) {
    if (-not (Test-Path -LiteralPath $ctx.Settings)) { return $false }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $text = [System.IO.File]::ReadAllText($ctx.Settings, $utf8)
    $line = "Language=`"$language`""
    if ([regex]::IsMatch($text, '(?m)^Language="[^"\r\n]*"')) {
        $new = [regex]::Replace($text, '(?m)^Language="[^"\r\n]*"', $line)
    } elseif ([regex]::IsMatch($text, '(?m)^\[Settings\]\r?$')) {
        $new = [regex]::Replace($text, '(?m)^\[Settings\]\r?$', "[Settings]`r`n$line`r", 1)
    } else {
        return $false
    }
    Write-BytesAtomic $ctx.Settings ($utf8.GetBytes($new))
    return $true
}

# --- Korean language folder ---------------------------------------------------------
function Install-KoreanFiles($ctx, $manifest) {
    New-Item -ItemType Directory -Force -Path $ctx.KoreanDir | Out-Null
    foreach ($name in $IniNames) {
        $source = Join-Path $PackageDir "payload\Korean\$name"
        Copy-Verified $source (Join-Path $ctx.KoreanDir $name) (Get-Sha $source)
    }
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
function Invoke-Builder($ctx, $manifest, [string]$output) {
    $cli = Join-Path $PackageDir 'tools\utmt\UndertaleModCli.exe'
    $scripts = @($manifest.patchScripts | ForEach-Object { Join-Path $PackageDir "patch\$_" })
    $arguments = 'load "' + $ctx.BackupData + '"'
    foreach ($s in $scripts) { $arguments += ' -s "' + $s + '"' }
    $arguments += ' -o "' + $output + '"'

    $stdin = Join-Path $ctx.BackupDir 'builder.stdin'
    [System.IO.File]::WriteAllBytes($stdin, (New-Object byte[] 0))
    for ($attempt = 1; $attempt -le 2; $attempt++) {
        if (Test-Path -LiteralPath $output) { Remove-Item -LiteralPath $output -Force }
        # Standard input is redirected: the tool can hang when it inherits a console handle.
        $process = Start-Process -FilePath $cli -ArgumentList $arguments -WorkingDirectory $ctx.BackupDir `
            -RedirectStandardInput $stdin -RedirectStandardOutput $ctx.BuildLog -RedirectStandardError "$($ctx.BuildLog).err" `
            -NoNewWindow -PassThru
        $null = $process.Handle
        if (-not $process.WaitForExit($BuildTimeoutSec * 1000)) {
            try { $process.Kill(); $process.WaitForExit(15000) | Out-Null } catch { }
            Step "패치 생성이 $BuildTimeoutSec초 안에 끝나지 않았습니다. (시도 $attempt/2)"
            continue
        }
        if ((Test-Path -LiteralPath $output) -and ((Get-Sha $output) -eq $manifest.patchedSha256)) { return }
        Step "패치 생성 결과가 예상과 다릅니다. (시도 $attempt/2, 종료 코드 $($process.ExitCode))"
    }
    Stop-Patch "패치된 data.win을 만들지 못했습니다. 기록: $($ctx.BuildLog)"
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
        [System.Environment]::Exit(99)
    }
}

function Remove-Backup($ctx) {
    foreach ($path in $ctx.BackupData, "$($ctx.BackupData).kopatch-tmp", $ctx.BuildTemp, $ctx.StatePath, "$($ctx.StatePath).kopatch-tmp",
                      $ctx.BuildLog, "$($ctx.BuildLog).err", (Join-Path $ctx.BackupDir 'builder.stdin')) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
}

function Restore-DataWin($ctx, $manifest) {
    if (-not (Test-Backup $ctx $manifest)) {
        Stop-Patch ("원본 백업이 없거나 손상되었습니다.`nSteam 라이브러리 > 게임 우클릭 > 속성 > 설치된 파일 > 게임 파일 무결성 확인으로 원본을 받은 뒤, '원본 복구'를 다시 실행하세요.")
    }
    Test-FreeSpace $ctx ((Get-Item -LiteralPath $ctx.BackupData).Length + 50MB)
    Copy-Verified $ctx.BackupData $ctx.DataWin $manifest.originalSha256
}

# --- Install ------------------------------------------------------------------------
function Invoke-Install($ctx, $manifest, $state) {
    $game = Get-GameState $ctx $manifest $state
    if ($game.Kind -eq 'unknown') {
        Stop-Patch ("지원하지 않는 data.win입니다. 아무것도 바꾸지 않았습니다.`n" +
            "게임이 업데이트되었거나 다른 수정이 적용된 것 같습니다. 지원 빌드: Steam $($manifest.steamBuildId)`n" +
            "현재 SHA-256: $($game.Sha)")
    }
    if ((Test-Path -LiteralPath $ctx.KoreanDir) -and ($null -eq $state)) {
        foreach ($name in $IniNames) {
            $there = Join-Path $ctx.KoreanDir $name
            if ((Test-Path -LiteralPath $there) -and ((Get-Sha $there) -ne (Get-Sha (Join-Path $PackageDir "payload\Korean\$name")))) {
                Stop-Patch "이 패치가 만들지 않은 Languages\Korean 폴더가 이미 있습니다. 아무것도 바꾸지 않았습니다."
            }
        }
    }
    if (($game.Kind -ne 'original') -and -not (Test-Backup $ctx $manifest)) {
        if ($game.Kind -eq 'older') {
            Stop-Patch "이전 버전 패치의 원본 백업이 없습니다. Steam에서 '게임 파일 무결성 확인'을 한 뒤 다시 설치하세요."
        }
    }

    $previousLanguage = Get-Prop $state 'previousLanguage'
    if (-not $previousLanguage) {
        $current = Get-SettingsLanguage $ctx
        if ($current -and $current -ne 'Korean') { $previousLanguage = $current } else { $previousLanguage = 'English' }
    }

    New-Item -ItemType Directory -Force -Path $ctx.BackupDir | Out-Null
    if ($game.Kind -eq 'original') {
        if (-not (Test-Backup $ctx $manifest)) {
            Test-FreeSpace $ctx ((Get-Item -LiteralPath $ctx.DataWin).Length * 2 + 100MB)
            Step '원본 data.win을 백업합니다.'
            Copy-Verified $ctx.DataWin $ctx.BackupData $manifest.originalSha256
        }
    }
    Invoke-TestCrash 'after-backup'

    $newState = [ordered]@{
        phase = 'applying'; version = $manifest.version; originalSha256 = $manifest.originalSha256
        patchedSha256 = $manifest.patchedSha256; previousLanguage = $previousLanguage
        updatedAt = (Get-Date).ToString('s')
    }
    Save-State $ctx $newState
    Invoke-TestCrash 'after-state'

    try {
        if ($game.Kind -ne 'current') {
            Test-FreeSpace $ctx ((Get-Item -LiteralPath $ctx.DataWin).Length + 100MB)
            Step '원본에서 한글 패치본을 만듭니다. (보통 1분 안에 끝납니다)'
            Invoke-Builder $ctx $manifest $ctx.BuildTemp
            Assert-GameClosed $ctx
            if ((Get-Sha $ctx.DataWin) -ne $game.Sha) { Stop-Patch '작업 중에 data.win이 바뀌었습니다. 교체하지 않았습니다.' }
            Step 'data.win을 교체합니다.'
            Move-Atomic $ctx.BuildTemp $ctx.DataWin
        }
        Invoke-TestCrash 'after-replace'
        Step '한국어 언어 파일을 설치합니다.'
        Install-KoreanFiles $ctx $manifest
        Invoke-TestCrash 'after-ini'
        $languageSet = Set-SettingsLanguage $ctx 'Korean'
        if ((Get-Sha $ctx.DataWin) -ne $manifest.patchedSha256) { Stop-Patch '설치 후 data.win 확인에 실패했습니다.' }
        $newState.phase = 'installed'
        $newState.updatedAt = (Get-Date).ToString('s')
        Save-State $ctx $newState
    } catch {
        $failure = $_
        Say ''
        Say '설치에 실패해 설치 전 상태로 되돌립니다.'
        try {
            if (Test-Path -LiteralPath $ctx.BuildTemp) { Remove-Item -LiteralPath $ctx.BuildTemp -Force }
            if ((Get-Sha $ctx.DataWin) -ne $manifest.originalSha256) { Restore-DataWin $ctx $manifest }
            Remove-KoreanFiles $ctx
            if ((Get-SettingsLanguage $ctx) -eq 'Korean') { $null = Set-SettingsLanguage $ctx $previousLanguage }
            Remove-Item -LiteralPath $ctx.StatePath -Force
            Say '원본 상태로 되돌렸습니다.'
        } catch {
            Say "되돌리기에도 실패했습니다: $($_.Exception.Message)"
            Say "'원본 복구'를 실행하거나 Steam에서 '게임 파일 무결성 확인'을 하세요."
        }
        throw $failure
    }

    Say ''
    Say "한글 패치 $($manifest.version) 설치를 마쳤습니다."
    if ($languageSet) { Say '게임 언어를 Korean으로 설정했습니다. Steam에서 평소처럼 실행하세요.' }
    else { Say "게임을 실행한 뒤 메인 메뉴의 언어(Languages) 메뉴에서 'Korean'을 선택하세요." }
}

# --- Restore ------------------------------------------------------------------------
function Invoke-Restore($ctx, $manifest, $state) {
    $game = Get-GameState $ctx $manifest $state
    $hasTraces = ($null -ne $state) -or (Test-Path -LiteralPath $ctx.KoreanDir) -or (Test-Path -LiteralPath $ctx.BackupData)
    if (($game.Kind -eq 'original') -and -not $hasTraces) {
        Say '설치된 한글 패치가 없습니다. 바꾼 것이 없습니다.'
        return
    }
    $previousLanguage = Get-Prop $state 'previousLanguage' 'English'

    if ($game.Kind -eq 'current' -or $game.Kind -eq 'older') {
        Step '백업한 원본 data.win을 복원합니다.'
        Restore-DataWin $ctx $manifest
    }
    Step '한국어 언어 파일을 지웁니다.'
    Remove-KoreanFiles $ctx
    if ((Get-SettingsLanguage $ctx) -eq 'Korean') {
        if (Set-SettingsLanguage $ctx $previousLanguage) { Step "게임 언어를 $previousLanguage(으)로 되돌렸습니다." }
    }

    if ((Get-Sha $ctx.DataWin) -eq $manifest.originalSha256) {
        Remove-Backup $ctx
        if ((Test-Path -LiteralPath $ctx.BackupDir) -and -not @(Get-ChildItem -LiteralPath $ctx.BackupDir -Force).Count) {
            Remove-Item -LiteralPath $ctx.BackupDir -Force
        }
        Say ''
        Say '원본 상태로 복구했습니다. data.win이 원본과 같은 것을 확인했습니다. 세이브는 그대로입니다.'
    } else {
        Say ''
        Say '한국어 파일과 언어 설정은 정리했습니다.'
        Say 'data.win은 이 패치가 만든 파일이 아니어서(게임 업데이트 등) 건드리지 않았습니다.'
        Say "원본이 필요하면 Steam에서 '게임 파일 무결성 확인'을 하세요. 예전 백업은 $BackupName 폴더에 남겨 두었습니다."
    }
}

function Invoke-Status($ctx, $manifest, $state) {
    $game = Get-GameState $ctx $manifest $state
    $names = @{ original = '원본 (패치 안 됨)'; current = "한글 패치 $($manifest.version) 적용됨"; older = '이전 버전 한글 패치 적용됨'; unknown = '알 수 없음 (게임 업데이트 또는 다른 수정)' }
    Say "data.win : $($names[$game.Kind])"
    Say "언어 폴더: $(if (Test-Path -LiteralPath $ctx.KoreanDir) { '있음' } else { '없음' })"
    Say "게임 언어: $(Get-SettingsLanguage $ctx)"
    Say "원본 백업: $(if (Test-Backup $ctx $manifest) { '정상' } else { '없음' })"
    if (Get-Prop $state 'phase') { Say "기록 상태: $($state.phase)" }
}

# --- Main ---------------------------------------------------------------------------
$exitCode = 0
$lock = $null
$ctx = $null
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
    }
    if ($Mode -ne 'status') {
        Assert-GameClosed $ctx
        # The OS releases this handle even if the process dies, so no stale lock can remain.
        $lockPath = Join-Path $game 'KoreanPatch.lock'
        try { $lock = [System.IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None') }
        catch { Stop-Patch '다른 설치/복구 작업이 실행 중이거나 게임 폴더에 쓸 수 없습니다.' }
        if ($Mode -eq 'install') {
            Step '패치 파일을 확인합니다.'
            Test-Package $manifest
        }
    }
    $state = $null
    if (Test-Path -LiteralPath $ctx.StatePath) {
        try { $state = Read-Json $ctx.StatePath } catch { $state = $null }
    }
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
        Say "[중단] $($_.Exception.Message)"
    } else {
        Say "[오류] $($_.Exception.Message)"
        Say $_.InvocationInfo.PositionMessage
    }
} finally {
    if ($lock) {
        $lock.Dispose()
        Remove-Item -LiteralPath (Join-Path $ctx.Game 'KoreanPatch.lock') -Force -ErrorAction SilentlyContinue
    }
}
exit $exitCode
