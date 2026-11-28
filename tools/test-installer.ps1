# End-to-end installer test on a disposable copy of the game, run with Windows PowerShell 5.1.
# The real game folder is only read (to make the copy). Saved as UTF-8 with BOM.
#
# powershell.exe -NoProfile -ExecutionPolicy Bypass -File tools\test-installer.ps1 `
#   -OriginalGame "<game folder>" -Zip dist\mirklurk-korean-patch-vX.zip -Work <empty work folder>
param(
    [Parameter(Mandatory)][string]$OriginalGame,
    [Parameter(Mandatory)][string]$Zip,
    [Parameter(Mandatory)][string]$Work,
    [string]$PreviousZip
)
$ErrorActionPreference = 'Stop'
$script:failures = 0
$script:checks = 0

function Check([string]$name, [bool]$ok) {
    $script:checks++
    if ($ok) { Write-Host "  PASS $name" } else { $script:failures++; Write-Host "  FAIL $name" }
}
function Sha($p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }

if (Test-Path -LiteralPath $Work) { throw "work folder already exists: $Work" }
New-Item -ItemType Directory -Path $Work | Out-Null
$Work = (Resolve-Path -LiteralPath $Work).ProviderPath

# Paths with spaces and Korean characters on purpose.
$pkgRoot = Join-Path $Work '받은 파일 (패치)'
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::ExtractToDirectory((Resolve-Path -LiteralPath $Zip).ProviderPath, $pkgRoot, [System.Text.Encoding]::UTF8)
$pkg = (Get-ChildItem -LiteralPath $pkgRoot -Directory | Select-Object -First 1).FullName
$manifest = Get-Content -LiteralPath (Join-Path $pkg 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json

$game = Join-Path $Work '게임 사본 Mirklurk'
New-Item -ItemType Directory -Path $game | Out-Null
foreach ($n in 'data.win', 'Mirklurk.exe', 'options.ini', 'steam_api64.dll', 'Steamworks_x64.dll', 'display_mouse_lock_x64.dll', 'Settings.ini') {
    Copy-Item -LiteralPath (Join-Path $OriginalGame $n) -Destination (Join-Path $game $n)
}
Copy-Item -LiteralPath (Join-Path $OriginalGame 'Languages') -Destination (Join-Path $game 'Languages') -Recurse
New-Item -ItemType Directory -Path (Join-Path $game 'Saves\hero') | Out-Null
[System.IO.File]::WriteAllText((Join-Path $game 'Saves\hero\player.save'), 'save-sentinel')

$dataWin = Join-Path $game 'data.win'
$settings = Join-Path $game 'Settings.ini'
$korean = Join-Path $game 'Languages\Korean'
$backupDir = Join-Path $game 'KoreanPatch_Backup'
$orig = $manifest.originalSha256
$patched = $manifest.patchedSha256
$settingsBefore = Sha $settings
$englishBefore = @(Get-ChildItem -LiteralPath (Join-Path $game 'Languages\English') | Sort-Object Name | ForEach-Object { Sha $_.FullName }) -join ','
Check 'copy starts as the supported original' ((Sha $dataWin) -eq $orig)

# Runs a bat file exactly as a double click would (cmd.exe, no pause for the test).
function Run-Bat([string]$bat, [string]$extra = '') {
    $env:KOPATCH_NOPAUSE = '1'
    $log = Join-Path $Work 'run.log'
    $line = '/d /s /c ""' + (Join-Path $pkg $bat) + '" -GameDir "' + $game + '" -NonInteractive ' + $extra + ' > "' + $log + '" 2>&1"'
    $p = Start-Process -FilePath "$env:SystemRoot\System32\cmd.exe" -ArgumentList $line -Wait -PassThru -NoNewWindow
    $text = ''
    if (Test-Path -LiteralPath $log) { $text = Get-Content -LiteralPath $log -Raw -Encoding UTF8 }
    return [pscustomobject]@{ Code = $p.ExitCode; Text = [string]$text }
}
$install = '한글패치 설치.bat'
$restore = '원본 복구.bat'

function Check-Installed([string]$label) {
    Check "$label : data.win is the patched build" ((Sha $dataWin) -eq $patched)
    $same = $true
    foreach ($n in 'UI.ini', 'Items.ini', 'Bestiary.ini', 'Keys.ini', 'Nature.ini') {
        $a = Join-Path $korean $n
        if (-not (Test-Path -LiteralPath $a) -or (Sha $a) -ne (Sha (Join-Path $pkg "payload\Korean\$n"))) { $same = $false }
    }
    Check "$label : five Korean files match the package" $same
    Check "$label : language is Korean" ([System.IO.File]::ReadAllText($settings) -match '(?m)^Language="Korean"')
    Check "$label : verified original backup exists" ((Sha (Join-Path $backupDir 'data.win.original')) -eq $orig)
    Check "$label : no leftover temp or lock files" (-not (Test-Path -LiteralPath (Join-Path $backupDir 'data.win.build')) -and -not (Test-Path -LiteralPath (Join-Path $game 'KoreanPatch.lock')))
}
function Check-Original([string]$label) {
    Check "$label : data.win equals the original" ((Sha $dataWin) -eq $orig)
    Check "$label : Korean folder removed" (-not (Test-Path -LiteralPath $korean))
    Check "$label : Settings.ini equals the pre-install file" ((Sha $settings) -eq $settingsBefore)
    Check "$label : backup folder removed" (-not (Test-Path -LiteralPath $backupDir))
    Check "$label : save file untouched" ([System.IO.File]::ReadAllText((Join-Path $game 'Saves\hero\player.save')) -eq 'save-sentinel')
    $now = @(Get-ChildItem -LiteralPath (Join-Path $game 'Languages\English') | Sort-Object Name | ForEach-Object { Sha $_.FullName }) -join ','
    Check "$label : other languages untouched" ($now -eq $englishBefore)
}

Write-Host '[1] restore when nothing is installed'
$r = Run-Bat $restore
Check 'exit 0' ($r.Code -eq 0)
Check-Original 'noop restore'

Write-Host '[2] install'
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$r = Run-Bat $install
Write-Host $r.Text
Write-Host ("  install took {0:N0}s" -f $sw.Elapsed.TotalSeconds)
Check 'exit 0' ($r.Code -eq 0)
Check-Installed 'install'

Write-Host '[3] install again (idempotent)'
$r = Run-Bat $install
Check 'exit 0' ($r.Code -eq 0)
Check-Installed 'reinstall'

Write-Host '[4] restore'
$r = Run-Bat $restore
Write-Host $r.Text
Check 'exit 0' ($r.Code -eq 0)
Check-Original 'restore'

Write-Host '[5] abrupt stop during install, then recover'
foreach ($point in 'after-backup', 'after-state', 'after-replace', 'after-ini') {
    $r = Run-Bat $install "-TestCrash $point"
    Check "$point : process stopped abruptly" ($r.Code -eq 99)
    $r = Run-Bat $install
    Check "$point : reinstall exit 0" ($r.Code -eq 0)
    Check-Installed "$point reinstall"
    $r = Run-Bat $restore
    Check "$point : restore exit 0" ($r.Code -eq 0)
    Check-Original "$point restore"
    $r = Run-Bat $install "-TestCrash $point"
    $r = Run-Bat $restore
    Check "$point : direct restore after crash exit 0" ($r.Code -eq 0)
    Check-Original "$point direct restore"
}

Write-Host '[6] unsupported data.win is never overwritten'
$fs = [System.IO.File]::Open($dataWin, 'Open', 'ReadWrite'); $fs.Position = $fs.Length - 1; $b = $fs.ReadByte(); $fs.Position = $fs.Length - 1; $fs.WriteByte($b -bxor 255); $fs.Close()
$modified = Sha $dataWin
$r = Run-Bat $install
Write-Host $r.Text
Check 'install refused' ($r.Code -ne 0)
Check 'data.win unchanged' ((Sha $dataWin) -eq $modified)
Check 'nothing added' (-not (Test-Path -LiteralPath $korean) -and -not (Test-Path -LiteralPath $backupDir) -and (Sha $settings) -eq $settingsBefore)
Copy-Item -LiteralPath (Join-Path $OriginalGame 'data.win') -Destination $dataWin -Force

Write-Host '[7] game update after install: restore cleans up but keeps the new data.win'
$r = Run-Bat $install
Check 'install exit 0' ($r.Code -eq 0)
[System.IO.File]::WriteAllText($dataWin, 'pretend this is a newer game build')
$updated = Sha $dataWin
$r = Run-Bat $install
Check 'reinstall refused after update' ($r.Code -ne 0 -and (Sha $dataWin) -eq $updated)
$r = Run-Bat $restore
Write-Host $r.Text
Check 'restore exit 0' ($r.Code -eq 0)
Check 'updated data.win kept' ((Sha $dataWin) -eq $updated)
Check 'Korean files removed and language reset' (-not (Test-Path -LiteralPath $korean) -and (Sha $settings) -eq $settingsBefore)
Check 'old backup kept' ((Sha (Join-Path $backupDir 'data.win.original')) -eq $orig)
Copy-Item -LiteralPath (Join-Path $OriginalGame 'data.win') -Destination $dataWin -Force
$r = Run-Bat $restore
Check-Original 'cleanup after integrity repair'

Write-Host '[8] damaged backup is not restored over the game'
$r = Run-Bat $install
[System.IO.File]::WriteAllText((Join-Path $backupDir 'data.win.original'), 'broken')
$r = Run-Bat $restore
Write-Host $r.Text
Check 'restore refused with damaged backup' ($r.Code -ne 0 -and (Sha $dataWin) -eq $patched)
Copy-Item -LiteralPath (Join-Path $OriginalGame 'data.win') -Destination (Join-Path $backupDir 'data.win.original') -Force
$r = Run-Bat $restore
Check-Original 'restore with repaired backup'

Write-Host '[9] tampered package is rejected'
$victim = Join-Path $pkg 'payload\Korean\Keys.ini'
$saved = [System.IO.File]::ReadAllBytes($victim)
[System.IO.File]::AppendAllText($victim, "`r`n")
$r = Run-Bat $install
Check 'install refused' ($r.Code -ne 0)
Check-Original 'tampered package'
[System.IO.File]::WriteAllBytes($victim, $saved)

Write-Host '[10] running game blocks install and restore'
$fake = Join-Path $game 'Mirklurk.exe'
$realExe = Join-Path $Work 'Mirklurk.exe.real'
Move-Item -LiteralPath $fake -Destination $realExe
Copy-Item -LiteralPath "$env:SystemRoot\System32\PING.EXE" -Destination $fake
$proc = Start-Process -FilePath $fake -ArgumentList '-n 120 127.0.0.1' -PassThru -WindowStyle Hidden
try {
    Start-Sleep -Seconds 2
    $r = Run-Bat $install
    Check 'install refused while running' ($r.Code -ne 0 -and (Sha $dataWin) -eq $orig -and -not (Test-Path -LiteralPath $korean))
} finally {
    if (-not $proc.HasExited) { $proc.Kill(); $proc.WaitForExit() }
    Start-Sleep -Seconds 1
    Remove-Item -LiteralPath $fake -Force
    Move-Item -LiteralPath $realExe -Destination $fake
}

Write-Host '[11] no Settings.ini: the file is not created'
Move-Item -LiteralPath $settings -Destination (Join-Path $Work 'Settings.keep')
$r = Run-Bat $install
Check 'install exit 0' ($r.Code -eq 0)
Check 'Settings.ini still absent' (-not (Test-Path -LiteralPath $settings))
$r = Run-Bat $restore
Check 'restore exit 0' ($r.Code -eq 0)
Move-Item -LiteralPath (Join-Path $Work 'Settings.keep') -Destination $settings
Check-Original 'no-settings round trip'

Write-Host '[12] bat started from a shell that passes a PowerShell 7 module path'
$r = Run-Bat $restore
Check-Original 'before polluted module path'
$savedModulePath = $env:PSModulePath
# A broken Utility module that shadows the built-in one, like the PowerShell 7 module folder does.
$shadow = Join-Path $Work 'shadow-modules'
$shadowUtility = Join-Path $shadow 'Microsoft.PowerShell.Utility'
New-Item -ItemType Directory -Force -Path $shadowUtility | Out-Null
Set-Content -LiteralPath (Join-Path $shadowUtility 'Microsoft.PowerShell.Utility.psd1') -Encoding ASCII -Value "@{ ModuleVersion = '7.0.0.0'; PowerShellVersion = '7.0'; CompatiblePSEditions = @('Core'); CmdletsToExport = @('Get-FileHash','ConvertTo-Json','ConvertFrom-Json') }"
try {
    $paths = @($shadow, (Join-Path $env:ProgramFiles 'PowerShell\7\Modules'), $savedModulePath)
    $env:PSModulePath = $paths -join ';'
    $r = Run-Bat $install
    $installCode = $r.Code
    if ($installCode -ne 0) { Write-Host $r.Text }
    $r = Run-Bat $restore
    $restoreCode = $r.Code
} finally { $env:PSModulePath = $savedModulePath }
Check 'polluted module path : install exit 0' ($installCode -eq 0)
Check 'polluted module path : restore exit 0' ($restoreCode -eq 0)
Check-Original 'polluted module path round trip'

if ($PreviousZip) {
    Write-Host '[13] upgrade from the previously published package'
    $r = Run-Bat $restore
    Check-Original 'before upgrade test'
    $oldRoot = Join-Path $Work '이전 버전'
    [System.IO.Compression.ZipFile]::ExtractToDirectory((Resolve-Path -LiteralPath $PreviousZip).ProviderPath, $oldRoot, [System.Text.Encoding]::UTF8)
    $oldPkg = (Get-ChildItem -LiteralPath $oldRoot -Directory | Select-Object -First 1).FullName
    $oldManifest = Get-Content -LiteralPath (Join-Path $oldPkg 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $newPkg = $pkg; $pkg = $oldPkg
    $r = Run-Bat $install
    $pkg = $newPkg
    Check "old $($oldManifest.version) installed" ($r.Code -eq 0 -and (Sha $dataWin) -eq $oldManifest.patchedSha256)
    $r = Run-Bat $install
    Write-Host $r.Text
    Check 'upgrade exit 0' ($r.Code -eq 0)
    Check-Installed 'upgrade'
    $r = Run-Bat $restore
    Check 'restore after upgrade exit 0' ($r.Code -eq 0)
    Check-Original 'restore after upgrade'

    Write-Host '[14] restore directly with the new package over an old installation'
    $pkg = $oldPkg; $r = Run-Bat $install; $pkg = $newPkg
    Check 'old version installed again' ((Sha $dataWin) -eq $oldManifest.patchedSha256)
    $r = Run-Bat $restore
    Check 'new restore over old install exit 0' ($r.Code -eq 0)
    Check-Original 'new restore over old install'
}

Write-Host '[15] leave an installed copy for the runtime check'
$r = Run-Bat $install
Check-Installed 'final install'

Write-Host ''
Write-Host "checks=$($script:checks) failures=$($script:failures)"
exit [int]($script:failures -gt 0)
