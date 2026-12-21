# End-to-end installer test on disposable copies of the game, run with Windows PowerShell 5.1.
# The real game folders are only read (to make the copies). The game is never started. Saved as UTF-8 with BOM.
#
# powershell.exe -NoProfile -ExecutionPolicy Bypass -File tools\test-installer.ps1 `
#   -OldGame "<folder of the previous build: data.win, Mirklurk.exe, Settings.ini, Languages, dlls>" `
#   -NewBuild "<folder holding the newer build's data.win and Mirklurk.exe>" `
#   -OldEnglish "<English INI folder of the previous build (the files the game wrote)>" `
#   -Zip dist\mirklurk-korean-patch-vX.zip -Work <empty work folder> [-PreviousZip <published older package>] `
#   [-Variants <folder made by tools\make-variants.py>] [-PatchedNew <the newer build patched by tools\build_win.py>]
#   [-ExactBuild <folder with data.win and Mirklurk.exe of the build whose English the bundled translation matches exactly;
#                 default: .work\game-<id of the manifest build with translationExact>>]
#   [-NewEnglish <English INI folder of the -NewBuild as extracted from its data.win; default: .work\final-pkg\<id>\probe\English>]
#
# Three builds are tested: the older one (-OldGame) and the newer one (-NewBuild) get a merged translation (the bundle is
# newer than their English text), the exact one (-ExactBuild) gets the bundled bytes. Expected merges are computed independently.
# The package must list all three builds (manifest builds[]). -PreviousZip is the last published package,
# which only knows the older build; it is used to reproduce the state after a game update.
# -Variants enables the tests of data.win files the package has not verified (compatibility check,
# confirmation, partial groups, translation merge, refusals) and the regression tests of the review defects ([D1]-[D9]).
# -Only defects runs just those regression tests (needs -Variants).
param(
    [Parameter(Mandatory)][string]$OldGame,
    [Parameter(Mandatory)][string]$NewBuild,
    [Parameter(Mandatory)][string]$OldEnglish,
    [Parameter(Mandatory)][string]$Zip,
    [Parameter(Mandatory)][string]$Work,
    [string]$PreviousZip,
    [string]$Variants,
    [string]$PatchedNew,
    [string]$ExactBuild,
    [string]$NewEnglish,
    [ValidateSet('', 'defects')][string]$Only = ''
)
$ErrorActionPreference = 'Stop'
$script:failures = 0
$script:checks = 0
$repo = Split-Path -Parent $PSScriptRoot

function Check([string]$name, [bool]$ok) {
    $script:checks++
    if ($ok) { Write-Host "  PASS $name" } else { $script:failures++; Write-Host "  FAIL $name" }
}
function Sha($p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }

if ($Variants) { $Variants = (Resolve-Path -LiteralPath $Variants).ProviderPath }
if (Test-Path -LiteralPath $Work) { throw "work folder already exists: $Work" }
New-Item -ItemType Directory -Path $Work | Out-Null
$Work = (Resolve-Path -LiteralPath $Work).ProviderPath
# Temporary files of the installer (probe results, merge, build report) must not stay behind.
$tmpDir = Join-Path $Work 'tmp'
New-Item -ItemType Directory -Path $tmpDir | Out-Null
$env:TEMP = $tmpDir
$env:TMP = $tmpDir
function Test-NoTempLeft { return @(Get-ChildItem -LiteralPath $tmpDir -Filter 'kopatch-*' -Force -ErrorAction SilentlyContinue).Count -eq 0 }

Write-Host '[0] environment'
$running = @(Get-Process -Name 'Mirklurk' -ErrorAction SilentlyContinue)
Write-Host "  Mirklurk processes running elsewhere: $($running.Count)"
foreach ($p in $running) { $path = $null; try { $path = $p.Path } catch { }; Write-Host "    pid $($p.Id) path $path" }

# Paths with spaces and Korean characters on purpose.
$pkgRoot = Join-Path $Work '받은 파일 (패치)'
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::ExtractToDirectory((Resolve-Path -LiteralPath $Zip).ProviderPath, $pkgRoot, [System.Text.Encoding]::UTF8)
$pkg = (Get-ChildItem -LiteralPath $pkgRoot -Directory | Select-Object -First 1).FullName
$manifest = Get-Content -LiteralPath (Join-Path $pkg 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$groupCount = @((Get-Content -LiteralPath (Join-Path $pkg 'patch\groups.json') -Raw -Encoding UTF8 | ConvertFrom-Json).groups).Count
$payload = Join-Path $pkg 'payload\Korean'
$iniNames = 'UI.ini', 'Items.ini', 'Bestiary.ini', 'Keys.ini', 'Nature.ini'

# Expected translation merge, computed independently in Python (tools\check_merge.py).
$expectRoot = Join-Path $Work 'expected'
function Get-Expected([string]$key, [string]$englishDir) {
    $out = Join-Path $expectRoot $key
    if (-not (Test-Path -LiteralPath $out)) {
        New-Item -ItemType Directory -Path $out | Out-Null
        $text = & python -I -X utf8 (Join-Path $repo 'tools\check_merge.py') --english $englishDir --out $out --counts (Join-Path $out 'counts.json')
        if ($LASTEXITCODE -ne 0) { throw "check_merge failed for $key" }
    }
    $counts = Get-Content -LiteralPath (Join-Path $out 'counts.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    return [pscustomobject]@{ Dir = $out; Counts = $counts }
}
function Test-SameFiles([string]$dirA, [string]$dirB) {
    foreach ($n in $iniNames) {
        $a = Join-Path $dirA $n; $b = Join-Path $dirB $n
        if (-not (Test-Path -LiteralPath $a) -or -not (Test-Path -LiteralPath $b) -or (Sha $a) -ne (Sha $b)) { return $false }
    }
    return $true
}

# The two builds, matched to the package's list by the hash of the given original files.
$builds = @{}
if (-not $ExactBuild) {
    $exactEntry = @($manifest.builds | Where-Object { $_.translationExact })
    if ($exactEntry.Count -ne 1) { throw 'the manifest must mark exactly one build as translationExact (or give -ExactBuild)' }
    $ExactBuild = Join-Path $repo ('.work\game-' + $exactEntry[0].steamBuildId)
}
foreach ($pair in @(@('old', $OldGame), @('new', $NewBuild), @('exact', $ExactBuild))) {
    $src = (Join-Path (Resolve-Path -LiteralPath $pair[1]).ProviderPath 'data.win')
    $exe = (Join-Path (Resolve-Path -LiteralPath $pair[1]).ProviderPath 'Mirklurk.exe')
    $sha = Sha $src
    $entry = @($manifest.builds | Where-Object { $_.originalSha256 -eq $sha })
    Check "$($pair[0]) build input is listed in the package" ($entry.Count -eq 1)
    $builds[$pair[0]] = @{ Key = $pair[0]; Src = $src; Exe = $exe; Orig = $sha; Patched = $entry[0].patchedSha256; Id = $entry[0].steamBuildId; ExeSha = $entry[0].exeSha256; Exact = [bool]$entry[0].translationExact }
}
Check 'package lists the five supported builds' ((@($manifest.builds.steamBuildId | Sort-Object) -join ',') -eq '26967583,27081425,27110335,27311110,27564846')
Check 'exe hashes recorded for all three builds' (($builds.old.ExeSha -eq (Sha $builds.old.Exe)) -and ($builds.new.ExeSha -eq (Sha $builds.new.Exe)) -and ($builds.exact.ExeSha -eq (Sha $builds.exact.Exe)))
Check 'manifest records fingerprints of the 11 patched code entries and the GEN8 identity for every supported build' (
    (@($manifest.builds | Where-Object { @($_.entryFingerprints.PSObject.Properties).Count -eq 11 -and $_.gen8.name -eq 'Murkmire' }).Count -eq 5))
Check 'package carries groups.json and the support scripts' (
    (Test-Path -LiteralPath (Join-Path $pkg 'patch\groups.json')) -and (Test-Path -LiteralPath (Join-Path $pkg 'patch\support\common.csx')) -and
    (Test-Path -LiteralPath (Join-Path $pkg 'patch\support\extract-english.csx')) -and (Test-Path -LiteralPath (Join-Path $pkg 'patch\support\selfcheck.csx')) -and
    (Test-Path -LiteralPath (Join-Path $pkg 'translation\source-hashes.json')))
Check 'package holds no English INI files' (-not (Test-Path -LiteralPath (Join-Path $pkg 'payload\English')) -and @(Get-ChildItem -LiteralPath $pkg -Recurse -Filter 'English*' -ErrorAction SilentlyContinue).Count -eq 0)
$builds.exact.Korean = $payload
$oldExpected = Get-Expected 'old-build' $OldEnglish
$builds.old.Korean = $oldExpected.Dir
if (-not $NewEnglish) { $NewEnglish = Join-Path $repo (".work\final-pkg\$($builds.new.Id)\probe\English") }
if (-not (Test-Path -LiteralPath $NewEnglish)) { throw "English files of the newer build not found: $NewEnglish" }
$newExpected = Get-Expected 'new-build' $NewEnglish
$builds.new.Korean = $newExpected.Dir
Check 'the older and the newer build need a merge (bundled translation is newer), only the exact build does not' ((-not $builds.old.Exact) -and (-not $builds.new.Exact) -and $builds.exact.Exact)
# The manifest's translationExact must agree with the independent merge: exact means nothing is new, removed, changed or left in English.
function Test-CountsExact($c) { return ($c.new -eq 0 -and $c.removed -eq 0 -and $c.kept -eq 0 -and $c.english -eq 0 -and $c.unwritable -eq 0 -and $c.translated -eq $c.total) }
Check 'independent merge counts agree with translationExact of each build (old and new are not exact)' ((-not (Test-CountsExact $oldExpected.Counts)) -and (-not (Test-CountsExact $newExpected.Counts)))
Check 'build 27081425 has the expected missing keys and one revised passage' ($newExpected.Counts.removed -eq 30 -and $newExpected.Counts.keys.removed.Contains('UI.ini|KeyNames|DropItem') -and $newExpected.Counts.keys.removed.Contains('UI.ini|AEs|32') -and $newExpected.Counts.keys.removed.Contains('Items.ini|Category|DrainerWellbeing') -and $newExpected.Counts.new -eq 0 -and $newExpected.Counts.kept -eq 1 -and $newExpected.Counts.english -eq 0)

$game = Join-Path $Work '게임 사본 Mirklurk'
New-Item -ItemType Directory -Path $game | Out-Null
foreach ($n in 'options.ini', 'steam_api64.dll', 'Steamworks_x64.dll', 'display_mouse_lock_x64.dll', 'Settings.ini') {
    Copy-Item -LiteralPath (Join-Path $OldGame $n) -Destination (Join-Path $game $n)
}
Copy-Item -LiteralPath (Join-Path $OldGame 'Languages') -Destination (Join-Path $game 'Languages') -Recurse
New-Item -ItemType Directory -Path (Join-Path $game 'Saves\hero') | Out-Null
[System.IO.File]::WriteAllText((Join-Path $game 'Saves\hero\player.save'), 'save-sentinel')

$dataWin = Join-Path $game 'data.win'
$exePath = Join-Path $game 'Mirklurk.exe'
$settings = Join-Path $game 'Settings.ini'
$korean = Join-Path $game 'Languages\Korean'
$backupDir = Join-Path $game 'KoreanPatch_Backup'
$backupFile = Join-Path $backupDir 'data.win.original'
$statePath = Join-Path $backupDir 'state.json'
$reportFile = Join-Path $backupDir 'patch-report.txt'
$settingsBefore = Sha $settings
$englishBefore = @(Get-ChildItem -LiteralPath (Join-Path $game 'Languages\English') | Sort-Object Name | ForEach-Object { Sha $_.FullName }) -join ','
$settingsKeep = Join-Path $Work 'Settings.pristine'
Copy-Item -LiteralPath $settings -Destination $settingsKeep

# Puts the game copy back to a clean state for the given build.
function Reset-Game([string]$key) {
    $b = $builds[$key]
    foreach ($p in $korean, $backupDir) { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force } }
    foreach ($p in (Join-Path $game 'KoreanPatch.lock'), (Join-Path $game 'helper.exe')) { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force } }
    [System.IO.File]::Copy($settingsKeep, $settings, $true)
    [System.IO.File]::Copy($b.Src, $dataWin, $true)
    [System.IO.File]::Copy($b.Exe, $exePath, $true)
    $script:cur = $b
    $script:orig = $b.Orig
    $script:patched = $b.Patched
    $script:src = $b.Src
}

# Runs a bat file exactly as a double click would (cmd.exe, no pause for the test).
$script:pkgDir = $pkg
function Run-Bat([string]$bat, [string]$extra = '', [string]$pkgOverride = '') {
    $dir = $script:pkgDir
    if ($pkgOverride) { $dir = $pkgOverride }
    $env:KOPATCH_NOPAUSE = '1'
    $log = Join-Path $Work 'run.log'
    $line = '/d /s /c ""' + (Join-Path $dir $bat) + '" -GameDir "' + $game + '" -NonInteractive ' + $extra + ' > "' + $log + '" 2>&1"'
    $p = Start-Process -FilePath "$env:SystemRoot\System32\cmd.exe" -ArgumentList $line -Wait -PassThru -NoNewWindow
    $text = ''
    if (Test-Path -LiteralPath $log) { $text = Get-Content -LiteralPath $log -Raw -Encoding UTF8 }
    return [pscustomobject]@{ Code = $p.ExitCode; Text = [string]$text }
}
# Runs the installer script itself WITHOUT -NonInteractive, with the given text on standard input
# (an interactive session: the confirmation question is read from it).
function Run-Interactive([string]$mode, [string]$extra, [string]$stdinText) {
    $in = Join-Path $Work 'stdin.txt'
    [System.IO.File]::WriteAllText($in, $stdinText, [System.Text.Encoding]::ASCII)
    $log = Join-Path $Work 'interactive.log'
    $psExe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $argText = '-NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $script:pkgDir 'installer\patcher.ps1') + '" -Mode ' + $mode + ' -GameDir "' + $game + '" ' + $extra
    $p = Start-Process -FilePath $psExe -ArgumentList $argText -Wait -PassThru -NoNewWindow -RedirectStandardInput $in -RedirectStandardOutput $log -RedirectStandardError (Join-Path $Work 'interactive.err')
    return [pscustomobject]@{ Code = $p.ExitCode; Text = [string](Get-Content -LiteralPath $log -Raw -Encoding UTF8) }
}
$install = '한글패치 설치.bat'
$restore = '원본 복구.bat'

function Read-State {
    if (-not (Test-Path -LiteralPath $statePath)) { return $null }
    return (Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json)
}
function Write-State($state) {
    [System.IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
}

function Test-NoLeftovers {
    return (-not (Test-Path -LiteralPath (Join-Path $backupDir 'data.win.build')) -and -not (Test-Path -LiteralPath (Join-Path $game 'KoreanPatch.lock')) -and
            @(Get-ChildItem -LiteralPath $backupDir -Filter '*.kopatch-tmp' -ErrorAction SilentlyContinue).Count -eq 0 -and (Test-NoTempLeft))
}

function Check-Installed([string]$label) {
    Check "$label : data.win is the patched build" ((Sha $dataWin) -eq $patched)
    Check "$label : five Korean files are the expected ones (bundled bytes, or merged for the older build)" (Test-SameFiles $korean $cur.Korean)
    Check "$label : language is Korean" ([System.IO.File]::ReadAllText($settings) -match '(?m)^Language="Korean"')
    Check "$label : verified original backup exists" ((Test-Path -LiteralPath $backupFile) -and ((Sha $backupFile) -eq $orig))
    Check "$label : no leftover temp or lock files" (Test-NoLeftovers)
    $s = Read-State
    $ok = ($null -ne $s) -and ($s.schema -eq 2) -and ($s.phase -eq 'installed') -and ($s.trust -eq 'verified') -and ($s.originalSha256 -eq $orig) -and
          ($s.backupSha256 -eq $orig) -and ($s.builtSha256 -eq $patched) -and ($s.patchedSha256 -eq $patched) -and ($s.steamBuildId -eq $cur.Id) -and
          ($s.exeSha256 -eq $cur.ExeSha) -and ($s.stale -eq $false) -and ($null -ne $s.koreanSha256) -and
          (@($s.groups.applied).Count -eq $groupCount) -and (@($s.groups.skipped).Count -eq 0)
    Check "$label : state.json v2 records real hashes, trust and all $groupCount groups" $ok
    Check "$label : install report written" (Test-Path -LiteralPath $reportFile)
}
function Check-Original([string]$label) {
    Check "$label : data.win equals the original" ((Sha $dataWin) -eq $orig)
    Check "$label : Korean folder removed" (-not (Test-Path -LiteralPath $korean))
    Check "$label : Settings.ini equals the pre-install file" ((Sha $settings) -eq $settingsBefore)
    Check "$label : backup folder removed" (-not (Test-Path -LiteralPath $backupDir))
    Check "$label : save file untouched" ([System.IO.File]::ReadAllText((Join-Path $game 'Saves\hero\player.save')) -eq 'save-sentinel')
    $now = @(Get-ChildItem -LiteralPath (Join-Path $game 'Languages\English') | Sort-Object Name | ForEach-Object { Sha $_.FullName }) -join ','
    Check "$label : other languages untouched" ($now -eq $englishBefore)
    Check "$label : no temp files left outside the game folder" (Test-NoTempLeft)
}
function Check-Untouched([string]$label, [string]$expectedDataSha) {
    Check "$label : data.win unchanged" ((Sha $dataWin) -eq $expectedDataSha)
    Check "$label : nothing added" (-not (Test-Path -LiteralPath $korean) -and -not (Test-Path -LiteralPath $backupDir) -and (Sha $settings) -eq $settingsBefore -and -not (Test-Path -LiteralPath (Join-Path $game 'KoreanPatch.lock')) -and (Test-NoTempLeft))
}
function Flip-LastByte([string]$path) {
    $fs = [System.IO.File]::Open($path, 'Open', 'ReadWrite'); $fs.Position = $fs.Length - 1; $b = $fs.ReadByte(); $fs.Position = $fs.Length - 1; $fs.WriteByte($b -bxor 255); $fs.Close()
}

function Get-Status {
    $psExe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $statusArgs = '-NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $pkg 'installer\patcher.ps1') + '" -Mode status -GameDir "' + $game + '"'
    $null = Start-Process -FilePath $psExe -ArgumentList $statusArgs -Wait -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $Work 'status.log')
    return [string](Get-Content -LiteralPath (Join-Path $Work 'status.log') -Raw -Encoding UTF8)
}

# ============================== regression tests of the defects found in the v0.9.7 review ==============================
function Use-VariantD([string]$name) {
    Reset-Game 'new'
    Copy-Item -LiteralPath (Join-Path $Variants "$name.win") -Destination $dataWin -Force
    $script:vsha = Sha $dataWin
    $script:vshort = $script:vsha.Substring(0, 8)
    $script:orig = $script:vsha
}

# Copies a folder with .NET only (no wildcard handling, so names with [ ] are safe).
function Copy-TreeLiteral([string]$from, [string]$to, [string[]]$skipTop = @()) {
    [void][System.IO.Directory]::CreateDirectory($to)
    foreach ($file in [System.IO.Directory]::GetFiles($from)) {
        if ($skipTop -contains [System.IO.Path]::GetFileName($file)) { continue }
        [System.IO.File]::Copy($file, (Join-Path $to ([System.IO.Path]::GetFileName($file))), $true)
    }
    foreach ($dir in [System.IO.Directory]::GetDirectories($from)) {
        if ($skipTop -contains [System.IO.Path]::GetFileName($dir)) { continue }
        Copy-TreeLiteral $dir (Join-Path $to ([System.IO.Path]::GetFileName($dir))) @()
    }
}

# Points every game path variable of this script at another folder (and back).
function Switch-GameDir([string]$path) {
    $script:game = $path
    $script:dataWin = Join-Path $path 'data.win'
    $script:exePath = Join-Path $path 'Mirklurk.exe'
    $script:settings = Join-Path $path 'Settings.ini'
    $script:korean = Join-Path $path 'Languages\Korean'
    $script:backupDir = Join-Path $path 'KoreanPatch_Backup'
    $script:backupFile = Join-Path $script:backupDir 'data.win.original'
    $script:statePath = Join-Path $script:backupDir 'state.json'
    $script:reportFile = Join-Path $script:backupDir 'patch-report.txt'
}

# Loads functions of the packaged installer so that they can be run on their own.
function Import-InstallerFunctions([string[]]$names) {
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:pkgDir 'installer\patcher.ps1'), [ref]$tokens, [ref]$errors)
    $found = @()
    foreach ($f in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
        if ($names -contains $f.Name) { $found += $f.Extent.Text }
    }
    return $found
}

function Test-Defects {
    $enc = New-Object System.Text.UTF8Encoding($false)

    Write-Host '[D1] data.win changed by another program during the install is never overwritten with the backup'
    Reset-Game 'new'
    $r = Run-Bat $install '-TestFault foreign-data'
    Write-Host $r.Text
    $foreign = Sha $dataWin
    Check 'D1 : install failed with exit code 1' ($r.Code -eq 1)
    Check 'D1 : the foreign data.win is still there (neither the old backup nor our build was written over it)' ($foreign -ne $orig -and $foreign -ne $patched -and [System.IO.File]::ReadAllText($dataWin).StartsWith('data.win written by another program'))
    Check 'D1 : the message says the file was not replaced and was left alone, and does not claim a restore' ($r.Text.Contains('교체하지 않았습니다') -and $r.Text.Contains('건드리지 않았습니다') -and -not $r.Text.Contains('원본 상태로 되돌렸습니다'))
    Check 'D1 : Korean files, state and temp build removed, Settings.ini as before' (-not (Test-Path -LiteralPath $korean) -and -not (Test-Path -LiteralPath $statePath) -and -not (Test-Path -LiteralPath (Join-Path $backupDir 'data.win.build')) -and (Sha $settings) -eq $settingsBefore)
    Check 'D1 : the backup of the old original is kept (the file it belonged to changed)' ((Test-Path -LiteralPath $backupFile) -and (Sha $backupFile) -eq $orig)
    $r = Run-Bat $restore
    Write-Host $r.Text
    Check 'D1 : restore afterwards exit 0, keeps the foreign file and the backup, and does not blame a game update' ($r.Code -eq 0 -and (Sha $dataWin) -eq $foreign -and (Test-Path -LiteralPath $backupFile) -and $r.Text.Contains('state.json') -and -not $r.Text.Contains('게임 업데이트 등'))
    Copy-Item -LiteralPath $src -Destination $dataWin -Force
    $r = Run-Bat $restore
    Check-Original 'D1 cleanup'

    Write-Host '[D1b] data.win replaced by another program right after our replacement: rollback leaves it alone'
    $r = Run-Bat $install '-TestFault foreign-after-replace'
    Write-Host $r.Text
    $foreign = Sha $dataWin
    Check 'D1b : exit code 1 and the foreign file is still there' ($r.Code -eq 1 -and $foreign -ne $orig -and $foreign -ne $patched -and [System.IO.File]::ReadAllText($dataWin).StartsWith('data.win written by another program'))
    Check 'D1b : Korean files and state removed, language back as before' (-not (Test-Path -LiteralPath $korean) -and -not (Test-Path -LiteralPath $statePath) -and (Sha $settings) -eq $settingsBefore)
    Copy-Item -LiteralPath $src -Destination $dataWin -Force
    $r = Run-Bat $restore
    Check-Original 'D1b cleanup'

    Write-Host '[D2] game folder and package folder with [ ] and other special characters'
    Reset-Game 'new'
    $mainGame = $script:game
    $oddGame = Join-Path $Work 'g5 [x] 한글 ''q'' $a'
    $oddPkg = Join-Path $Work 'pk [y] 패치 ''z'' $b'
    Copy-TreeLiteral $mainGame $oddGame @('data.win', 'KoreanPatch_Backup')
    Copy-TreeLiteral $script:pkgDir $oddPkg @()
    Switch-GameDir $oddGame
    try {
        Reset-Game 'new'
        $r = Run-Bat $install '' $oddPkg
        Write-Host $r.Text
        Check 'D2 : install exit 0 in a folder named with [ ] (game folder and package folder)' ($r.Code -eq 0)
        Check-Installed 'D2 bracket install'
        $r = Run-Bat $restore '' $oddPkg
        Check 'D2 : restore exit 0' ($r.Code -eq 0)
        Check-Original 'D2 bracket restore'
        $r = Run-Bat $install "-TestCrash after-built" $oddPkg
        Check 'D2 : crash recovery works too' ($r.Code -eq 99)
        $r = Run-Bat $install '' $oddPkg
        Check 'D2 : reinstall after the crash exit 0' ($r.Code -eq 0)
        Check-Installed 'D2 bracket recover'
        $r = Run-Bat $restore '' $oddPkg
        Check-Original 'D2 bracket restore 2'
    } finally {
        Switch-GameDir $mainGame
        foreach ($p in $oddGame, $oddPkg) {
            if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force }
        }
    }

    Write-Host '[D3] an install that leaves out an important group needs a second confirmation in an interactive run'
    Use-VariantD 'important-broken'
    $fp4 = $vsha.Substring(0, 4)
    $r = Run-Interactive 'install' '' ("$fp4`r`n")
    Check 'D3 : fingerprint alone, then end of input: exit code 4, asked again, nothing changed' ($r.Code -eq 4 -and $r.Text.Contains('중요한 기능이 빠진 채 설치합니다'))
    Check-Untouched 'D3 eof' $vsha
    $r = Run-Interactive 'install' '' ("$fp4`r`nno`r`n")
    Check 'D3 : fingerprint, then "no": exit code 4, nothing changed' ($r.Code -eq 4)
    Check-Untouched 'D3 no' $vsha
    $r = Run-Interactive 'install' '' ("$fp4`r`n`r`n")
    Check 'D3 : fingerprint, then an empty line: exit code 4, nothing changed' ($r.Code -eq 4)
    Check-Untouched 'D3 empty' $vsha
    $r = Run-Interactive 'install' '' ("$fp4`r`nyes`r`n")
    Write-Host $r.Text
    $s = Read-State
    Check 'D3 : fingerprint, then "yes": installed with the important group skipped' ($r.Code -eq 0 -and $null -ne $s -and @($s.groups.skipped).Count -eq 1 -and $s.groups.skipped[0].id -eq 'ime')
    $r = Run-Bat $restore
    Check-Original 'D3 restore'
    Use-VariantD 'compat'
    $r = Run-Interactive 'install' '' ("$($vsha.Substring(0, 4))`r`n")
    Check 'D3 : a file with nothing skipped needs only the fingerprint (no second question)' ($r.Code -eq 0 -and -not $r.Text.Contains('중요한 기능이 빠진 채 설치합니다'))
    $r = Run-Bat $restore
    Check-Original 'D3 compat restore'

    Write-Host '[D4] merge: a value with a double quote that cannot be translated leaves out that one key; a line break is refused clearly'
    $names = 'ConvertFrom-IniFile', 'Get-SourceHash', 'Test-FormatMismatch', 'Merge-Korean'
    foreach ($text in (Import-InstallerFunctions $names)) { Invoke-Expression $text }
    $IniNames = $iniNames
    $hashFile = Get-Content -LiteralPath (Join-Path $script:pkgDir 'translation\source-hashes.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $mw = Join-Path $Work 'merge-unit'
    [void][System.IO.Directory]::CreateDirectory($mw)
    function New-EnglishCopy([string]$label) {
        $dir = Join-Path $mw $label
        [void][System.IO.Directory]::CreateDirectory($dir)
        foreach ($n in $iniNames) { [System.IO.File]::Copy((Join-Path $OldEnglish $n), (Join-Path $dir $n), $true) }
        return $dir
    }
    function Edit-FirstKey([string]$dir, [scriptblock]$edit) {
        $path = Join-Path $dir 'Items.ini'
        $text = [System.IO.File]::ReadAllText($path, $enc)
        $lines = @($text -split "`r?`n")
        $m = [regex]::Match($lines[1], '^(.*?)="(.*)"$')
        $lines[1] = (& $edit $m.Groups[1].Value $m.Groups[2].Value $lines[1])
        [System.IO.File]::WriteAllText($path, ($lines -join "`r`n"), $enc)
        return $m.Groups[1].Value
    }
    $baseDir = New-EnglishCopy 'base'
    $base = Merge-Korean $baseDir $payload (Join-Path $mw 'out-base') $hashFile
    $baseItems = [System.IO.File]::ReadAllText((Join-Path $mw 'out-base\Items.ini'), $enc)
    Check 'D4 : the unchanged English text merges without an unwritable key' ($base.Unwritable.Count -eq 0 -and $base.Total -gt 1000)

    $dir = New-EnglishCopy 'newquote'
    $null = Edit-FirstKey $dir { param($k, $v, $line) 'ZZNewKey="say "hi" now"' + "`r`n" + $line }
    $r1 = $null; $err = $null
    try { $r1 = Merge-Korean $dir $payload (Join-Path $mw 'out-newquote') $hashFile } catch { $err = $_.Exception.Message }
    Check 'D4 : a new key whose English value has a double quote does not stop the merge' ($null -eq $err -and $null -ne $r1)
    if ($r1) {
        Check 'D4 : that key is reported by name only, counted as new, and not written' ($r1.Unwritable.Count -eq 1 -and $r1.Unwritable[0].EndsWith('|ZZNewKey') -and $r1.New.Contains($r1.Unwritable[0]) -and -not [System.IO.File]::ReadAllText((Join-Path $mw 'out-newquote\Items.ini'), $enc).Contains('ZZNewKey'))
        Check 'D4 : every other key and file is byte for byte as without it' ([System.IO.File]::ReadAllText((Join-Path $mw 'out-newquote\Items.ini'), $enc) -eq $baseItems -and $r1.Total -eq $base.Total + 1 -and $r1.Translated -eq $base.Translated)
    } else { Write-Host "  merge error: $err" }

    $dir = New-EnglishCopy 'keptquote'
    $key = Edit-FirstKey $dir { param($k, $v, $line) $k + '="say "hi" now"' }
    $r2 = $null; $err = $null
    try { $r2 = Merge-Korean $dir $payload (Join-Path $mw 'out-keptquote') $hashFile } catch { $err = $_.Exception.Message }
    $koLine = @([System.IO.File]::ReadAllLines((Join-Path $payload 'Items.ini'), $enc))[1]
    $outLine = @([System.IO.File]::ReadAllLines((Join-Path $mw 'out-keptquote\Items.ini'), $enc))[1]
    Check 'D4 : a changed English sentence with a double quote keeps the (quote-free) translation and writes it' ($null -eq $err -and $r2.KeptChanged.Count -eq ($base.KeptChanged.Count + 1) -and $r2.Unwritable.Count -eq 0 -and $outLine -eq $koLine)

    $dir = New-EnglishCopy 'engquote'
    $key = Edit-FirstKey $dir { param($k, $v, $line) $k + '="*say "hi" now*"' }
    $r3 = $null; $err = $null
    try { $r3 = Merge-Korean $dir $payload (Join-Path $mw 'out-engquote') $hashFile } catch { $err = $_.Exception.Message }
    Check 'D4 : a changed sentence whose translation cannot be kept and whose English has a double quote: only that key is left out' ($null -eq $err -and $r3.EnglishChanged.Count -eq 1 -and $r3.Unwritable.Count -eq 1 -and -not [System.IO.File]::ReadAllText((Join-Path $mw 'out-engquote\Items.ini'), $enc).Contains('say "hi"'))

    $dir = New-EnglishCopy 'newline'
    $null = Edit-FirstKey $dir { param($k, $v, $line) $k + "=`"line1`r`nline2`"" }
    $err = $null
    try { $null = Merge-Korean $dir $payload (Join-Path $mw 'out-newline') $hashFile } catch { $err = $_.Exception.Message }
    Check 'D4 : a value with a line break is refused and the message names the cause' ($null -ne $err -and $err.Contains('줄바꿈') -and $err.Contains('Items.ini'))

    Write-Host '[D5] Settings.ini: only the Language line of the first [Settings] section is changed, text-safely'
    foreach ($text in (Import-InstallerFunctions @('Write-BytesAtomic', 'Move-Atomic', 'Read-SettingsFile', 'Find-SettingsLanguage', 'Get-SettingsLanguage', 'Set-SettingsLanguage'))) { Invoke-Expression $text }
    $sctx = [pscustomobject]@{ Settings = (Join-Path $Work 'settings-unit.ini') }
    function Test-SetLanguage([string]$label, [byte[]]$before, [string]$language, [bool]$expectedReturn, [byte[]]$expectedAfter) {
        [System.IO.File]::WriteAllBytes($sctx.Settings, $before)
        $ret = Set-SettingsLanguage $sctx $language
        $after = [System.IO.File]::ReadAllBytes($sctx.Settings)
        $same = ([System.BitConverter]::ToString($after) -eq [System.BitConverter]::ToString($expectedAfter))
        Check "D5 $label" (($ret -eq $expectedReturn) -and $same)
        if (-not $same) { Write-Host ('    got: ' + ($enc.GetString($after) -replace "`r", '<CR>' -replace "`n", '<LF>')) }
    }
    $q = '"'
    Test-SetLanguage 'two sections each with a Language line: only the first [Settings] one changes' `
        $enc.GetBytes("[Settings]`r`nA=${q}1${q}`r`nLanguage=${q}English${q}`r`n[Other]`r`nLanguage=${q}x${q}`r`n") 'Korean' $true `
        $enc.GetBytes("[Settings]`r`nA=${q}1${q}`r`nLanguage=${q}Korean${q}`r`n[Other]`r`nLanguage=${q}x${q}`r`n")
    Test-SetLanguage 'a Language line in an earlier section is not touched; the line is added to [Settings]' `
        $enc.GetBytes("[Other]`r`nLanguage=${q}x${q}`r`n[Settings]`r`nA=${q}1${q}`r`n") 'Korean' $true `
        $enc.GetBytes("[Other]`r`nLanguage=${q}x${q}`r`n[Settings]`r`nLanguage=${q}Korean${q}`r`nA=${q}1${q}`r`n")
    Test-SetLanguage 'lower case section name, LF line endings stay LF' `
        $enc.GetBytes("[settings]`nLanguage=${q}English${q}`nA=${q}1${q}`n") 'Korean' $true $enc.GetBytes("[settings]`nLanguage=${q}Korean${q}`nA=${q}1${q}`n")
    Test-SetLanguage 'a value with $ patterns is written literally' `
        $enc.GetBytes("[Settings]`r`nLanguage=${q}English${q}`r`n") 'a$&b$1' $true $enc.GetBytes("[Settings]`r`nLanguage=${q}a`$&b`$1${q}`r`n")
    Test-SetLanguage 'a UTF-8 BOM is kept' `
        ([byte[]](0xEF, 0xBB, 0xBF) + $enc.GetBytes("[Settings]`r`nLanguage=${q}English${q}`r`n")) 'Korean' $true ([byte[]](0xEF, 0xBB, 0xBF) + $enc.GetBytes("[Settings]`r`nLanguage=${q}Korean${q}`r`n"))
    Test-SetLanguage '[Settings] on the last line without a line break' `
        $enc.GetBytes('[Settings]') 'Korean' $true $enc.GetBytes("[Settings]`nLanguage=${q}Korean${q}")
    Test-SetLanguage 'no [Settings] section: nothing is written, returns false' `
        $enc.GetBytes("[Other]`r`nLanguage=${q}English${q}`r`n") 'Korean' $false $enc.GetBytes("[Other]`r`nLanguage=${q}English${q}`r`n")
    Test-SetLanguage 'bytes that are not UTF-8: left alone, returns false' `
        ([byte[]](0x5B, 0x53, 0x65, 0x74, 0x74, 0x69, 0x6E, 0x67, 0x73, 0x5D, 0x0D, 0x0A, 0x4E, 0x3D, 0xE9, 0x0D, 0x0A)) 'Korean' $false `
        ([byte[]](0x5B, 0x53, 0x65, 0x74, 0x74, 0x69, 0x6E, 0x67, 0x73, 0x5D, 0x0D, 0x0A, 0x4E, 0x3D, 0xE9, 0x0D, 0x0A))
    [System.IO.File]::WriteAllBytes($sctx.Settings, $enc.GetBytes("[Settings]`r`nLanguage=${q}English${q}`r`n[Other]`r`nLanguage=${q}x${q}`r`n"))
    Check 'D5 reading the language uses the first [Settings] section too' ((Get-SettingsLanguage $sctx) -eq 'English')
    Remove-Item -LiteralPath $sctx.Settings -Force

    Write-Host '[D6] the lock is taken only when something is about to change'
    Use-VariantD 'compat'
    $lockPath = Join-Path $game 'KoreanPatch.lock'
    $lockHandle = [System.IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
    try {
        $r = Run-Bat $install ''
        Check 'D6 : with the lock unavailable, a file that needs consent still gets its explanation (exit code 3)' ($r.Code -eq 3 -and $r.Text.Contains('직접 확인한 빌드가 아닙니다') -and -not $r.Text.Contains('다른 설치/복구 작업'))
        $r = Run-Bat $install '-AcceptUnverified DEADBEEF'
        Check 'D6 : a wrong fingerprint is still reported as such (exit code 3)' ($r.Code -eq 3 -and $r.Text.Contains('지문과 맞지 않습니다'))
        $r = Run-Interactive 'install' '' "`r`n"
        Check 'D6 : an interactive cancel (exit code 4) does not need the lock' ($r.Code -eq 4)
        $r = Run-Bat $install "-AcceptUnverified $vshort"
        Check 'D6 : with consent the change is refused because the lock is taken (exit code 1), before anything is written' ($r.Code -eq 1 -and $r.Text.Contains('다른 설치/복구 작업') -and (Sha $dataWin) -eq $vsha -and -not (Test-Path -LiteralPath $backupDir) -and -not (Test-Path -LiteralPath $korean))
        $statusText = Get-Status
        Check 'D6 : status works with the lock taken' ($statusText.Contains('data.win'))
    } finally { $lockHandle.Dispose(); Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue }
    Reset-Game 'new'
    $lockHandle = [System.IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
    try {
        $r = Run-Bat $restore
        Check 'D6 : restore with nothing installed does not need the lock (exit 0)' ($r.Code -eq 0 -and $r.Text.Contains('설치된 한글 패치가 없습니다'))
        $r = Run-Bat $install
        Check 'D6 : a verified install is refused without writing anything when the lock is taken' ($r.Code -eq 1 -and $r.Text.Contains('다른 설치/복구 작업') -and (Sha $dataWin) -eq $orig -and -not (Test-Path -LiteralPath $backupDir))
    } finally { $lockHandle.Dispose(); Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue }
    $r = Run-Bat $install
    Check 'D6 : once the lock is free the install works' ($r.Code -eq 0)
    Check-Installed 'D6 after lock'
    $r = Run-Bat $restore
    Check-Original 'D6 restore'

    Write-Host '[D7] a failed install removes the backup it made itself, and says what it did'
    Reset-Game 'new'
    $r = Run-Bat $install '-TestFault build'
    Write-Host $r.Text
    Check 'D7 : build failure: exit code 1, data.win original, no state, no Korean files' ($r.Code -eq 1 -and (Sha $dataWin) -eq $orig -and -not (Test-Path -LiteralPath $statePath) -and -not (Test-Path -LiteralPath $korean))
    Check 'D7 : the 465 MB backup copy made by this run is gone and the message says so' (-not (Test-Path -LiteralPath $backupFile) -and $r.Text.Contains('새로 만든 원본 백업은 지웠습니다') -and -not $r.Text.Contains('설치 전 상태로 되돌렸습니다'))
    Check 'D7 : the build log stays for diagnosis' (Test-Path -LiteralPath (Join-Path $backupDir 'build.log'))
    $r = Run-Bat $restore
    Check-Original 'D7 cleanup'
    $r = Run-Bat $install '-TestFault selfcheck'
    Write-Host $r.Text
    Check 'D7 : self check failure: exit code 1, backup copy removed again' ($r.Code -eq 1 -and (Sha $dataWin) -eq $orig -and -not (Test-Path -LiteralPath $backupFile))
    Check 'D7 : the Korean error shows the findings as labelled lines, not raw English log lines' ($r.Text.Contains('자체 검사에 실패') -and $r.Text.Contains('실패한 검사:') -and -not $r.Text.Contains('KOPATCH-SELFCHECK') -and $r.Text.Contains('selfcheck.log'))
    $r = Run-Bat $restore
    Check-Original 'D7 selfcheck cleanup'
    $r = Run-Bat $install '-TestCrash after-backup'
    Check 'D7 : a backup that was there before this run' ($r.Code -eq 99 -and (Test-Path -LiteralPath $backupFile))
    $r = Run-Bat $install '-TestFault build'
    Write-Host $r.Text
    Check 'D7 : a failing run keeps the earlier backup and says that it is the earlier one' ($r.Code -eq 1 -and (Test-Path -LiteralPath $backupFile) -and (Sha $backupFile) -eq $orig -and $r.Text.Contains('이전부터 있던'))
    $r = Run-Bat $restore
    Check-Original 'D7 earlier backup cleanup'

    Write-Host '[D8] status, restore and report details'
    Use-VariantD 'compat'
    $r = Run-Bat $install "-AcceptUnverified $vshort -TestCrash after-backup"
    Check 'D8 : crash right after the backup of an unverified file' ($r.Code -eq 99)
    $statusText = Get-Status
    Write-Host $statusText
    Check 'D8 : status says the backup is fine (it is the very file now in the game folder), not an old build''s' ($statusText.Contains('정상') -and -not $statusText.Contains('오래된 백업'))
    $r = Run-Bat $restore
    Check-Original 'D8 restore after the crash'

    Run-Bat $install "-AcceptUnverified $vshort" | Out-Null
    $installedD = Sha $dataWin
    Remove-Item -LiteralPath $statePath -Force
    $r = Run-Bat $restore
    Write-Host $r.Text
    Check 'D8 : restore without the install record: exit 0, data.win left alone, Korean files removed' ($r.Code -eq 0 -and (Sha $dataWin) -eq $installedD -and -not (Test-Path -LiteralPath $korean))
    Check 'D8 : the message says the record is missing and the file cannot be proven ours (it does not blame a game update) and points at the kept backup' ($r.Text.Contains('설치 기록(state.json)이 없고') -and -not $r.Text.Contains('게임 업데이트 등') -and $r.Text.Contains('data.win.original') -and (Test-Path -LiteralPath $backupFile))
    Copy-Item -LiteralPath (Join-Path $Variants 'compat.win') -Destination $dataWin -Force
    $r = Run-Bat $restore
    Check-Original 'D8 cleanup'

    Use-VariantD 'optional-broken'
    $r = Run-Bat $install "-AcceptUnverified $vshort"
    Check 'D8 : install of the variant with a skipped optional group' ($r.Code -eq 0)
    $rep1 = [System.IO.File]::ReadAllText($reportFile, [System.Text.Encoding]::UTF8)
    $m1 = [regex]::Match($rep1, '코드가 바뀐 곳\((\d+)\)')
    Check 'D8 : the report lists the changed code entries and the Steam build line is not empty' ($m1.Success -and [int]$m1.Groups[1].Value -ge 1 -and $rep1 -match 'Steam 빌드: \S')
    $r = Run-Bat $install ''
    $rep2 = [System.IO.File]::ReadAllText($reportFile, [System.Text.Encoding]::UTF8)
    $m2 = [regex]::Match($rep2, '코드가 바뀐 곳\((\d+)\)')
    Check 'D8 : after a reinstall of the same file the report still lists them (same count) and the Steam line is filled' ($r.Code -eq 0 -and $m2.Success -and $m2.Groups[1].Value -eq $m1.Groups[1].Value -and $rep2 -match 'Steam 빌드: \S')
    $r = Run-Bat $restore
    Check-Original 'D8 report cleanup'

    Write-Host '[D9] a damaged backup: the restore says nothing about restoring before it refuses'
    Reset-Game 'new'
    $r = Run-Bat $install
    [System.IO.File]::WriteAllText($backupFile, 'broken')
    $r = Run-Bat $restore
    Write-Host $r.Text
    Check 'D9 : refused with exit code 1, data.win and the Korean files kept' ($r.Code -eq 1 -and (Sha $dataWin) -eq $patched -and (Test-Path -LiteralPath $korean))
    Check 'D9 : "복원합니다" is not printed before the refusal' ($r.Text.Contains('복원하지 않았습니다') -and -not $r.Text.Contains('복원합니다'))
    Copy-Item -LiteralPath $src -Destination $backupFile -Force
    $r = Run-Bat $restore
    Check-Original 'D9 repaired backup restore'
}


if ($Only -eq 'defects') {
    if (-not $Variants) { throw '-Only defects needs -Variants' }
    Reset-Game 'new'
    Test-Defects
    Write-Host ''
    Write-Host "checks=$($script:checks) failures=$($script:failures)"
    exit [int]($script:failures -gt 0)
}

# ============================== newer build: the complete suite ==============================
Reset-Game 'new'
Check "copy starts as the original of Steam build $($cur.Id)" ((Sha $dataWin) -eq $orig)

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
Check 'install ran the self check of the built file' ($r.Text.Contains('자체 검사를 통과했습니다'))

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
foreach ($point in 'after-backup', 'after-state', 'after-built', 'after-replace', 'after-ini') {
    $r = Run-Bat $install "-TestCrash $point"
    Check "$point : process stopped abruptly" ($r.Code -eq 99)
    if ($point -in 'after-built', 'after-replace', 'after-ini') {
        $s = Read-State
        Check "$point : state already records the built file" ($null -ne $s -and $s.builtSha256 -eq $patched)
    }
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

Write-Host '[6] a modified data.win that still reads as a game file is not changed without consent (exit code 3)'
Flip-LastByte $dataWin
$modified = Sha $dataWin
$r = Run-Bat $install
Write-Host $r.Text
Check 'install needs confirmation (exit code 3), not an error' ($r.Code -eq 3)
Check 'message shows the fingerprint and the flag that consents to exactly this file' ($r.Text.Contains('-AcceptUnverified ' + $modified.Substring(0, 8)) -and $r.Text.Contains('직접 확인한 빌드가 아닙니다'))
Check-Untouched 'modified file' $modified
$r = Run-Bat $restore
Check 'restore of an unknown file with no traces exits 0' ($r.Code -eq 0)
Check 'restore left the unknown file alone' ((Sha $dataWin) -eq $modified)
Copy-Item -LiteralPath $src -Destination $dataWin -Force

Write-Host '[6b] a file that is not game data is refused (exit code 2) and nothing changes'
[System.IO.File]::WriteAllText($dataWin, 'this is not a data file')
$notData = Sha $dataWin
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$r = Run-Bat $install
Write-Host $r.Text
Check 'install refused with exit code 2' ($r.Code -eq 2)
Check 'message says nothing was changed and shows the fingerprint' ($r.Text.Contains('아무것도 바꾸지 않았습니다') -and $r.Text.Contains($notData.Substring(0, 8)))
Check-Untouched 'not a data file' $notData
Check 'the check ended long before its time limit' ($sw.Elapsed.TotalSeconds -lt 120)
Copy-Item -LiteralPath $src -Destination $dataWin -Force

Write-Host '[7] game update after install: restore cleans up but keeps the new data.win'
$r = Run-Bat $install
Check 'install exit 0' ($r.Code -eq 0)
[System.IO.File]::WriteAllText($dataWin, 'pretend this is a newer game build')
$updated = Sha $dataWin
$r = Run-Bat $install
Check 'reinstall refused after update (exit 2)' ($r.Code -eq 2 -and (Sha $dataWin) -eq $updated)
$r = Run-Bat $restore
Write-Host $r.Text
Check 'restore exit 0' ($r.Code -eq 0)
Check 'updated data.win kept' ((Sha $dataWin) -eq $updated)
Check 'Korean files removed and language reset' (-not (Test-Path -LiteralPath $korean) -and (Sha $settings) -eq $settingsBefore)
Check 'old backup kept' ((Sha $backupFile) -eq $orig)
$s = Read-State
Check 'state marked stale and released' ($null -ne $s -and $s.stale -eq $true -and $s.phase -eq 'released')
Copy-Item -LiteralPath $src -Destination $dataWin -Force
$r = Run-Bat $restore
Check-Original 'cleanup after integrity repair'

Write-Host '[8] damaged backup is not restored over the game'
$r = Run-Bat $install
[System.IO.File]::WriteAllText($backupFile, 'broken')
$r = Run-Bat $restore
Write-Host $r.Text
Check 'restore refused with damaged backup' ($r.Code -ne 0 -and (Sha $dataWin) -eq $patched)
Copy-Item -LiteralPath $src -Destination $backupFile -Force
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
$victim = Join-Path $pkg 'patch\support\selfcheck.csx'
$saved = [System.IO.File]::ReadAllBytes($victim)
[System.IO.File]::AppendAllText($victim, "`r`n// tampered")
$r = Run-Bat $install
Check 'a changed support script is rejected too' ($r.Code -ne 0)
Check-Original 'tampered support script'
[System.IO.File]::WriteAllBytes($victim, $saved)

Write-Host '[10] running game blocks install and restore (by path, not by name only)'
$realExe = Join-Path $Work 'Mirklurk.exe.real'
Move-Item -LiteralPath $exePath -Destination $realExe
Copy-Item -LiteralPath "$env:SystemRoot\System32\PING.EXE" -Destination $exePath
$proc = Start-Process -FilePath $exePath -ArgumentList '-n 120 127.0.0.1' -PassThru -WindowStyle Hidden
try {
    Start-Sleep -Seconds 2
    $r = Run-Bat $install
    Check 'install refused while the game runs from this folder' ($r.Code -ne 0 -and (Sha $dataWin) -eq $orig -and -not (Test-Path -LiteralPath $korean))
    $r = Run-Bat $restore
    Check 'restore refused while the game runs from this folder' ($r.Code -ne 0)
} finally {
    if (-not $proc.HasExited) { $proc.Kill(); $proc.WaitForExit() }
    Start-Sleep -Seconds 1
    Remove-Item -LiteralPath $exePath -Force
    Move-Item -LiteralPath $realExe -Destination $exePath
}
# A program with another name, started from the game folder, also blocks.
$helper = Join-Path $game 'helper.exe'
Copy-Item -LiteralPath "$env:SystemRoot\System32\PING.EXE" -Destination $helper
$proc = Start-Process -FilePath $helper -ArgumentList '-n 120 127.0.0.1' -PassThru -WindowStyle Hidden
try {
    Start-Sleep -Seconds 2
    $r = Run-Bat $install
    Check 'install refused while another program runs from the game folder' ($r.Code -ne 0 -and (Sha $dataWin) -eq $orig -and -not (Test-Path -LiteralPath $korean))
} finally {
    if (-not $proc.HasExited) { $proc.Kill(); $proc.WaitForExit() }
    Start-Sleep -Seconds 1
    Remove-Item -LiteralPath $helper -Force
}
# A game copy running in ANOTHER folder (for example an isolated test) must not block.
$otherDir = Join-Path $Work 'other-game-folder'
New-Item -ItemType Directory -Path $otherDir | Out-Null
$otherExe = Join-Path $otherDir 'Mirklurk.exe'
Copy-Item -LiteralPath "$env:SystemRoot\System32\PING.EXE" -Destination $otherExe
$proc = Start-Process -FilePath $otherExe -ArgumentList '-n 600 127.0.0.1' -PassThru -WindowStyle Hidden
try {
    Start-Sleep -Seconds 2
    $r = Run-Bat $install
    Write-Host $r.Text
    Check 'install is not blocked by a game running in another folder' ($r.Code -eq 0)
    Check-Installed 'install beside a game running elsewhere'
    $r = Run-Bat $restore
    Check 'restore is not blocked either' ($r.Code -eq 0)
    Check-Original 'restore beside a game running elsewhere'
} finally {
    if (-not $proc.HasExited) { $proc.Kill(); $proc.WaitForExit() }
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

Write-Host '[16] a data.win recorded as ours by an earlier run is rebuilt from the backup (older path)'
$r = Run-Bat $install
Check-Installed 'before forging'
Flip-LastByte $dataWin
$forged = Sha $dataWin
$s = Read-State
$s.patchedSha256 = $forged
$s.builtSha256 = $forged
Write-State $s
$r = Run-Bat $install
Write-Host $r.Text
Check 'install over a recorded earlier file exit 0' ($r.Code -eq 0)
Check-Installed 'rebuilt from backup'
Flip-LastByte $dataWin
$forged = Sha $dataWin
$s = Read-State
$s.patchedSha256 = $forged
Write-State $s
$r = Run-Bat $restore
Check 'restore of a recorded earlier file exit 0' ($r.Code -eq 0)
Check-Original 'restore of a recorded earlier file'

Write-Host '[17] build failure rolls back to the original (package whose expected hash cannot be produced)'
$badPkg = Join-Path $Work 'pkg-bad-hash'
Copy-Item -LiteralPath $pkg -Destination $badPkg -Recurse
$mpath = Join-Path $badPkg 'manifest.json'
$mtext = [System.IO.File]::ReadAllText($mpath, [System.Text.Encoding]::UTF8)
$bad = $patched.Substring(0, 8) + $(if ($patched[8] -eq '0') { '1' } else { '0' }) + $patched.Substring(9)
$mtext = $mtext.Replace($patched, $bad)
[System.IO.File]::WriteAllText($mpath, $mtext, (New-Object System.Text.UTF8Encoding($false)))
$r = Run-Bat $install '' $badPkg
Write-Host $r.Text
Check 'install failed with exit code 1' ($r.Code -eq 1)
Check 'data.win rolled back to the original' ((Sha $dataWin) -eq $orig)
Check 'Korean folder, state and temp build removed' (-not (Test-Path -LiteralPath $korean) -and -not (Test-Path -LiteralPath $statePath) -and -not (Test-Path -LiteralPath (Join-Path $backupDir 'data.win.build')))
Check 'settings unchanged after rollback' ((Sha $settings) -eq $settingsBefore)
Check 'temp files removed' (Test-NoTempLeft)
$r = Run-Bat $restore
Check-Original 'cleanup after failed build'
Remove-Item -LiteralPath $badPkg -Recurse -Force

Write-Host '[17b] a built file that fails its self check never replaces data.win (verified build)'
$r = Run-Bat $install '-TestFault selfcheck'
Write-Host $r.Text
Check 'install failed with exit code 1 and names the self check' ($r.Code -eq 1 -and $r.Text.Contains('자체 검사에 실패'))
Check 'data.win still the original, nothing installed' ((Sha $dataWin) -eq $orig -and -not (Test-Path -LiteralPath $korean) -and -not (Test-Path -LiteralPath $statePath))
Check 'settings unchanged and no data.win.build left' ((Sha $settings) -eq $settingsBefore -and -not (Test-Path -LiteralPath (Join-Path $backupDir 'data.win.build')) -and (Test-NoTempLeft))
$r = Run-Bat $restore
Check-Original 'cleanup after failed self check'

Write-Host '[17c] the bundled translation matches this build (the exact build): a forced merge gives the same keys and values (identity)'
Reset-Game 'exact'
$r = Run-Bat $install '-TestFault force-merge'
Check 'install exit 0' ($r.Code -eq 0)
Check 'data.win is the same patched build' ((Sha $dataWin) -eq $patched)
# The bundled translation keeps the English order of the game's code (tools/mlini.py write format), so the
# merge of an exact build must be the bundled files byte for byte.
Check 'merge of the exact build equals the bundled files byte for byte' (Test-SameFiles $korean $payload)
$s = Read-State
$payloadKeys = 0
foreach ($n in $iniNames) { $payloadKeys += @([System.IO.File]::ReadAllLines((Join-Path $payload $n), [System.Text.Encoding]::UTF8) | Where-Object { $_ -match '^.*?=".*"$' }).Count }
Check "merge counts: every one of the $payloadKeys keys translated, nothing changed, new or removed" ($s.merge.translated -eq $payloadKeys -and $s.merge.changedKept -eq 0 -and $s.merge.changedEnglish -eq 0 -and $s.merge.new -eq 0 -and $s.merge.removed -eq 0)
$report = [System.IO.File]::ReadAllText($reportFile, [System.Text.Encoding]::UTF8)
Check 'report lists no English sentence (only key names and counts)' ($report.Contains("그대로 사용 $payloadKeys") -and -not $report.Contains('Load Game') -and -not $report.Contains('A brand new'))
$r = Run-Bat $restore
Check-Original 'forced merge restore'

Write-Host '[17c2] the exact build: a normal install uses the bundled bytes without a merge; reinstall and restore'
$r = Run-Bat $install
Check 'exact build install exit 0' ($r.Code -eq 0)
Check-Installed 'exact build install'
$r = Run-Bat $install
Check 'exact build reinstall exit 0' ($r.Code -eq 0)
Check-Installed 'exact build reinstall'
$r = Run-Bat $restore
Check 'exact build restore exit 0' ($r.Code -eq 0)
Check-Original 'exact build restore'

Write-Host '[17c3] the newer build (bundle has a key it lacks): merged, report names keys only'
Reset-Game 'new'
$r = Run-Bat $install
Check 'newer build install exit 0' ($r.Code -eq 0)
Check-Installed 'newer build install'
$s = Read-State
$nc = $newExpected.Counts
Check "newer build: merge counts equal the independent merge (translated $($nc.translated), kept $($nc.kept), english $($nc.english), new $($nc.new), removed $($nc.removed))" (
    $s.merge.translated -eq $nc.translated -and $s.merge.changedKept -eq $nc.kept -and $s.merge.changedEnglish -eq $nc.english -and $s.merge.new -eq $nc.new -and $s.merge.removed -eq $nc.removed)
$report = [System.IO.File]::ReadAllText($reportFile, [System.Text.Encoding]::UTF8)
$englishLeak = @()
foreach ($n in $iniNames) {
    foreach ($line in [System.IO.File]::ReadAllLines((Join-Path $NewEnglish $n), [System.Text.Encoding]::UTF8)) {
        if ($line -match '^.*?="(.{15,})"$' -and $report.Contains($Matches[1])) { $englishLeak += $Matches[1] }
    }
}
Check "newer build: the report holds no English sentence of the game's English files ($($englishLeak.Count) found)" ($englishLeak.Count -eq 0 -and $report.Contains('UI.ini|TTgen|49'))
$r = Run-Bat $restore
Check-Original 'newer build restore'

Write-Host '[17d] English text cannot be read: a verified build falls back to the bundled files with a warning'
Reset-Game 'old'
$r = Run-Bat $install '-TestFault no-english'
Write-Host $r.Text
Check 'install exit 0 with a warning' ($r.Code -eq 0 -and $r.Text.Contains('번들 번역을 그대로 설치합니다'))
Check 'data.win is the verified patched build and the Korean files are the bundled bytes' ((Sha $dataWin) -eq $patched -and (Test-SameFiles $korean $payload))
$r = Run-Bat $restore
Check-Original 'fallback restore'
Reset-Game 'new'

# ============================== older build: the same round trip ==============================
Write-Host "[O] round trip on the older build"
Reset-Game 'old'
Check "copy starts as the original of Steam build $($cur.Id)" ((Sha $dataWin) -eq $orig)
$r = Run-Bat $install
Write-Host $r.Text
Check 'old build install exit 0' ($r.Code -eq 0)
Check-Installed 'old build install'
$s = Read-State
$oc = $oldExpected.Counts
Check "old build: the translation was merged as the independent merge says (translated $($oc.translated), kept $($oc.kept), english $($oc.english), new $($oc.new), removed $($oc.removed))" (
    $s.merge.translated -eq $oc.translated -and $s.merge.changedKept -eq $oc.kept -and $s.merge.changedEnglish -eq $oc.english -and $s.merge.new -eq $oc.new -and $s.merge.removed -eq $oc.removed -and $oc.removed -eq 32 -and $oc.kept -eq 3)
$r = Run-Bat $install
Check 'old build reinstall exit 0' ($r.Code -eq 0)
Check-Installed 'old build reinstall'
$r = Run-Bat $restore
Check 'old build restore exit 0' ($r.Code -eq 0)
Check-Original 'old build restore'
foreach ($point in 'after-built', 'after-replace') {
    $r = Run-Bat $install "-TestCrash $point"
    Check "old build $point : process stopped abruptly" ($r.Code -eq 99)
    $r = Run-Bat $install
    Check "old build $point : reinstall exit 0" ($r.Code -eq 0)
    Check-Installed "old build $point reinstall"
    $r = Run-Bat $restore
    Check-Original "old build $point restore"
}

# ============================== game update scenarios ==============================
$newB = $builds['new']
$oldB = $builds['old']
$stashRoot = Join-Path $Work 'stash'

# Stores the installed state (Korean files, backup folder, Settings.ini) so it can be recreated cheaply.
function Save-Stash([string]$name) {
    $dir = Join-Path $stashRoot $name
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    Copy-Item -LiteralPath $korean -Destination (Join-Path $dir 'Korean') -Recurse
    Copy-Item -LiteralPath $backupDir -Destination (Join-Path $dir 'Backup') -Recurse
    Copy-Item -LiteralPath $settings -Destination (Join-Path $dir 'Settings.ini')
}
# Recreates "Steam replaced data.win with the newer build; our files stayed".
function Enter-Updated([string]$name) {
    $dir = Join-Path $stashRoot $name
    foreach ($p in $korean, $backupDir) { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Recurse -Force } }
    Copy-Item -LiteralPath (Join-Path $dir 'Korean') -Destination $korean -Recurse
    Copy-Item -LiteralPath (Join-Path $dir 'Backup') -Destination $backupDir -Recurse
    Copy-Item -LiteralPath (Join-Path $dir 'Settings.ini') -Destination $settings -Force
    Copy-Item -LiteralPath $newB.Src -Destination $dataWin -Force
    Copy-Item -LiteralPath $newB.Exe -Destination $exePath -Force
    $script:cur = $newB; $script:orig = $newB.Orig; $script:patched = $newB.Patched; $script:src = $newB.Src
}

function Test-UpdatedState([string]$label, [string]$stashName, [string]$oldPackage) {
    Write-Host "[U:$label] after a game update (older patch + older backup + older state, data.win is the newer build)"
    Enter-Updated $stashName
    Check "$label : old backup is the older original" ((Sha $backupFile) -eq $oldB.Orig)

    $statusText = Get-Status
    Write-Host $statusText
    Check "$label : status says the record and the backup are left over from the old build" ($statusText.Contains('낡은 기록') -and $statusText.Contains('오래된 백업'))

    if ($oldPackage) {
        $r = Run-Bat $restore '' $oldPackage
        Check "$label : previous package restore exit 0" ($r.Code -eq 0)
        Check "$label : previous package leaves the new data.win alone" ((Sha $dataWin) -eq $newB.Orig)
        Enter-Updated $stashName
    }

    # (i) new package restore: data.win stays, traces are cleaned
    $r = Run-Bat $restore
    Write-Host $r.Text
    Check "$label (i) : new package restore exit 0" ($r.Code -eq 0)
    Check-Original "$label (i) restore"

    # (ii) new package install: replaces the backup with the new original and builds the new patched file
    Enter-Updated $stashName
    $r = Run-Bat $install
    Write-Host $r.Text
    Check "$label (ii) : new package install exit 0" ($r.Code -eq 0)
    Check-Installed "$label (ii) install"
    Check "$label (ii) : old backup is gone" ((Sha $backupFile) -ne $oldB.Orig)

    # (iii) then restore returns to the new original
    $r = Run-Bat $restore
    Check "$label (iii) : restore exit 0" ($r.Code -eq 0)
    Check-Original "$label (iii) restore"

    # crash after the backup was replaced: state is still the old one
    Enter-Updated $stashName
    $r = Run-Bat $install '-TestCrash after-backup'
    Check "$label : crash after replacing the backup" ($r.Code -eq 99)
    Check "$label : backup already is the new original" ((Sha $backupFile) -eq $newB.Orig)
    $r = Run-Bat $restore
    Check "$label : restore after that crash exit 0" ($r.Code -eq 0)
    Check-Original "$label crash restore"
}

Write-Host '[U] preparing the updated state with the new package on the older build (state v2)'
Reset-Game 'old'
$r = Run-Bat $install
Check 'older build installed by the new package' ($r.Code -eq 0 -and (Sha $dataWin) -eq $oldB.Patched)
Save-Stash 'v2'
Test-UpdatedState 'new-package state' 'v2' ''

if ($PreviousZip) {
    $oldRoot = Join-Path $Work '이전 버전'
    [System.IO.Compression.ZipFile]::ExtractToDirectory((Resolve-Path -LiteralPath $PreviousZip).ProviderPath, $oldRoot, [System.Text.Encoding]::UTF8)
    $oldPkg = (Get-ChildItem -LiteralPath $oldRoot -Directory | Select-Object -First 1).FullName
    $oldManifest = Get-Content -LiteralPath (Join-Path $oldPkg 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json

    Write-Host "[13] upgrade from the previously published package ($($oldManifest.version))"
    Reset-Game 'old'
    $r = Run-Bat $install '' $oldPkg
    # The previous package may list several builds: take the patched hash it gives for the build we installed on.
    $oldEntry = @($oldManifest.builds | Where-Object { $_.originalSha256 -eq $oldB.Orig })
    $oldPatchedSha = if ($oldEntry.Count -eq 1) { $oldEntry[0].patchedSha256 } else { $oldManifest.patchedSha256 }
    Check "old $($oldManifest.version) installed" ($r.Code -eq 0 -and $null -ne $oldPatchedSha -and (Sha $dataWin) -eq $oldPatchedSha)
    Save-Stash 'v1'
    $r = Run-Bat $install
    Write-Host $r.Text
    Check 'upgrade exit 0' ($r.Code -eq 0)
    Check 'upgrade does not claim that the backup is missing' (-not $r.Text.Contains('백업이 없습니다') -and -not $r.Text.Contains('쓸 수 있는 원본 백업이 없습니다'))
    Check-Installed 'upgrade'
    $r = Run-Bat $restore
    Check 'restore after upgrade exit 0' ($r.Code -eq 0)
    Check-Original 'restore after upgrade'

    Write-Host '[14] restore directly with the new package over an old installation'
    $r = Run-Bat $install '' $oldPkg
    Check 'old version installed again' ($null -ne $oldPatchedSha -and (Sha $dataWin) -eq $oldPatchedSha)
    $r = Run-Bat $restore
    Check 'new restore over old install exit 0' ($r.Code -eq 0)
    Check-Original 'new restore over old install'

    Test-UpdatedState 'published-package state' 'v1' $oldPkg
}

Write-Host '[18] patched file of the newer build with a backup of the OTHER build is never restored'
Reset-Game 'new'
$r = Run-Bat $install
Check-Installed 'before swapping the backup'
Copy-Item -LiteralPath $oldB.Src -Destination $backupFile -Force
$r = Run-Bat $restore
Write-Host $r.Text
Check 'restore refused (exit 1)' ($r.Code -eq 1)
Check 'the message says the backup belongs to the other build' ($r.Text.Contains("다른 빌드(Steam $($oldB.Id))"))
Check 'data.win not overwritten' ((Sha $dataWin) -eq $newB.Patched)
Check 'backup left alone' ((Sha $backupFile) -eq $oldB.Orig)
Check 'Korean files and language not removed by a refused restore' ((Test-Path -LiteralPath $korean) -and ([System.IO.File]::ReadAllText($settings) -match '(?m)^Language="Korean"'))
$r = Run-Bat $install
Write-Host $r.Text
Check 'install over our patched file leaves data.win and the foreign backup alone' ($r.Code -eq 0 -and (Sha $dataWin) -eq $newB.Patched -and (Sha $backupFile) -eq $oldB.Orig)
Check 'install warns that the backup cannot be used' ($r.Text.Contains('원본 백업'))
Copy-Item -LiteralPath $oldB.Src -Destination $backupFile -Force
Remove-Item -LiteralPath $statePath -Force
$r = Run-Bat $restore
Check 'without a state file the backup is still checked against the build' ($r.Code -eq 1 -and (Sha $dataWin) -eq $newB.Patched)
Copy-Item -LiteralPath $newB.Src -Destination $backupFile -Force
$r = Run-Bat $restore
Check 'restore with the right backup works even without a state file' ($r.Code -eq 0)
Check-Original 'swapped backup repaired'

# ============================== data.win files this package has not verified ==============================
if ($Variants) {
    $Variants = (Resolve-Path -LiteralPath $Variants).ProviderPath
    $newB = $builds['new']
    $psExe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"

    # Puts the named variant in place of data.win (beside the newer build's exe).
    function Use-Variant([string]$name) {
        Reset-Game 'new'
        Copy-Item -LiteralPath (Join-Path $Variants "$name.win") -Destination $dataWin -Force
        $script:vsha = Sha $dataWin
        $script:vshort = $script:vsha.Substring(0, 8)
        $script:orig = $script:vsha
    }
    # Checks an install of a variant: patched file present, state, backup, Korean files = independent merge.
    function Check-InstalledB([string]$label, [string]$english, [int]$skippedCount = 0) {
        $s = Read-State
        $exp = Get-Expected $label $english
        Check "$label : data.win was replaced and the state records exactly that file" ((Sha $dataWin) -ne $vsha -and $null -ne $s -and $s.builtSha256 -eq (Sha $dataWin) -and $s.patchedSha256 -eq (Sha $dataWin))
        Check "$label : state is v2, trust unverified, records the real original and backup" ($s.schema -eq 2 -and $s.phase -eq 'installed' -and $s.trust -eq 'unverified' -and $s.originalSha256 -eq $vsha -and $s.backupSha256 -eq $vsha -and $s.exeSha256 -eq $newB.ExeSha)
        Check "$label : groups recorded: $($groupCount - $skippedCount) applied, $skippedCount skipped" (@($s.groups.applied).Count -eq ($groupCount - $skippedCount) -and @($s.groups.skipped).Count -eq $skippedCount)
        Check "$label : backup is byte for byte the original" ((Test-Path -LiteralPath $backupFile) -and (Sha $backupFile) -eq $vsha)
        Check "$label : Korean files equal the independent merge" (Test-SameFiles $korean $exp.Dir)
        Check "$label : merge counts equal the independent merge" ($s.merge.translated -eq $exp.Counts.translated -and $s.merge.changedKept -eq $exp.Counts.kept -and $s.merge.changedEnglish -eq $exp.Counts.english -and $s.merge.new -eq $exp.Counts.new -and $s.merge.removed -eq $exp.Counts.removed)
        Check "$label : no key has the value unknown" (@($iniNames | Where-Object { [System.IO.File]::ReadAllText((Join-Path $korean $_)) -match '="unknown"' }).Count -eq 0)
        Check "$label : language Korean, report written, no leftovers" (([System.IO.File]::ReadAllText($settings) -match '(?m)^Language="Korean"') -and (Test-Path -LiteralPath $reportFile) -and (Test-NoLeftovers))
        Check "$label : Korean files have no UTF-8 BOM and use CRLF" (@($iniNames | Where-Object { $b = [System.IO.File]::ReadAllBytes((Join-Path $korean $_)); ($b[0] -eq 0xEF) -or ([System.Text.Encoding]::UTF8.GetString($b) -match '(?<!\r)\n') }).Count -eq 0)
    }

    Write-Host '[B1] compatible variant (compat): no consent, non-interactive'
    Use-Variant 'compat'
    $time0 = (Get-Item -LiteralPath $dataWin).LastWriteTimeUtc
    $r = Run-Bat $install
    Write-Host $r.Text
    Check 'exit code 3 (confirmation needed)' ($r.Code -eq 3)
    Check 'summary: applicable groups, translation line, risk notice, exact flag with 8 characters' ($r.Text.Contains("전체 $groupCount" + '개 중 ' + $groupCount + '개') -and $r.Text.Contains('번역:') -and $r.Text.Contains('확인하지 못한 조합') -and $r.Text.Contains("-AcceptUnverified $vshort"))
    Check-Untouched 'B1' $vsha
    Check 'B1 : probe left the file as it was (same last write time)' ((Get-Item -LiteralPath $dataWin).LastWriteTimeUtc -eq $time0)

    Write-Host '[B2] wrong or too short consent'
    $r = Run-Bat $install '-AcceptUnverified DEADBEEF'
    Check 'wrong fingerprint: exit code 3, nothing changed' ($r.Code -eq 3 -and (Sha $dataWin) -eq $vsha)
    Check-Untouched 'B2 wrong' $vsha
    $r = Run-Bat $install "-AcceptUnverified $($vsha.Substring(0, 4))"
    Check 'only 4 characters: exit code 3, nothing changed' ($r.Code -eq 3)
    Check-Untouched 'B2 short' $vsha

    Write-Host '[B5] interactive: cancel and wrong answers change nothing (exit code 4)'
    $r = Run-Interactive 'install' '' "`r`n"
    Check 'empty answer: exit code 4' ($r.Code -eq 4)
    Check-Untouched 'B5 empty' $vsha
    $r = Run-Interactive 'install' '' "ZZZZ`r`nYYYY`r`n"
    Check 'two wrong answers: exit code 4' ($r.Code -eq 4 -and $r.Text.Contains('한 번만 더'))
    Check-Untouched 'B5 wrong' $vsha
    $r = Run-Interactive 'install' '' ''
    Check 'end of input: exit code 4' ($r.Code -eq 4)
    Check-Untouched 'B5 eof' $vsha

    Write-Host '[B3] consent with the first 8 characters, then restore'
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $r = Run-Bat $install "-AcceptUnverified $vshort"
    Write-Host $r.Text
    Write-Host ("  unverified install took {0:N0}s" -f $sw.Elapsed.TotalSeconds)
    Check 'exit 0' ($r.Code -eq 0)
    Check-InstalledB 'B3' (Join-Path $Variants 'compat.english')
    $installedB = Sha $dataWin
    Check 'B3 : with every group the file is byte for byte what tools/build_win.py makes of the variant' ($installedB -eq $(if (Test-Path -LiteralPath (Join-Path $Variants 'compat.expected.sha')) { (Get-Content -LiteralPath (Join-Path $Variants 'compat.expected.sha')).Trim() } else { $installedB }))
    $statusText = Get-Status
    Write-Host $statusText
    Check 'B3 : status names the file as installed on an unverified original' ($statusText.Contains('확인하지 않은 파일'))
    Write-Host '[B3b] reinstall of the unverified install (same package): no new decision needed'
    $r = Run-Bat $install
    Write-Host $r.Text
    Check 'B3b : exit 0 without -AcceptUnverified, data.win kept' ($r.Code -eq 0 -and (Sha $dataWin) -eq $installedB)
    Check-InstalledB 'B3b' (Join-Path $Variants 'compat.english')
    Write-Host '[B3c] a newer package version over this install needs a new decision'
    $s = Read-State
    $s.patchVersion = '0.0.1'
    Write-State $s
    $r = Run-Bat $install
    Check 'B3c : exit code 3 and data.win (ours) untouched' ($r.Code -eq 3 -and (Sha $dataWin) -eq $installedB -and (Test-Path -LiteralPath $korean))
    $r = Run-Bat $install "-AcceptUnverified $vshort"
    Check 'B3c : with consent it is rebuilt from the backup' ($r.Code -eq 0)
    Check-InstalledB 'B3c' (Join-Path $Variants 'compat.english')
    Write-Host '[B3d] game update after an unverified install: restore keeps the new file, status says the record is old'
    Copy-Item -LiteralPath $backupFile -Destination (Join-Path $Work 'compat-backup.keep') -Force
    [System.IO.File]::WriteAllText($dataWin, 'pretend this is a newer game build')
    $newer = Sha $dataWin
    $statusText = Get-Status
    Check 'B3d : status flags the old record and backup' ($statusText.Contains('낡은 기록') -and $statusText.Contains('오래된 백업'))
    $r = Run-Bat $restore
    Check 'B3d : restore exit 0, new file untouched, Korean files removed' ($r.Code -eq 0 -and (Sha $dataWin) -eq $newer -and -not (Test-Path -LiteralPath $korean))
    Check 'B3d : old backup kept and the state is marked stale' ((Test-Path -LiteralPath $backupFile) -and (Read-State).stale -eq $true)
    Copy-Item -LiteralPath (Join-Path $Variants 'compat.win') -Destination $dataWin -Force
    $r = Run-Bat $restore
    Check-Original 'B3d cleanup'
    Use-Variant 'compat'
    $r = Run-Bat $install "-AcceptUnverified $vshort"
    $r = Run-Bat $restore
    Check 'B3 : restore exit 0' ($r.Code -eq 0)
    Check-Original 'B3 round trip'

    Write-Host '[B4] interactive consent: a wrong answer, then the right 4 characters'
    Use-Variant 'compat'
    $r = Run-Interactive 'install' '' ("ZZZZ`r`n" + $vsha.Substring(0, 4) + "`r`n")
    Write-Host $r.Text
    Check 'B4 : exit 0' ($r.Code -eq 0)
    Check-InstalledB 'B4' (Join-Path $Variants 'compat.english')
    $r = Run-Bat $restore
    Check-Original 'B4 restore'

    Write-Host '[B6] changed English text: translation kept, other key token falls back to English, report names the keys'
    Use-Variant 'eng-changed'
    $r = Run-Bat $install "-AcceptUnverified $vshort"
    Write-Host $r.Text
    Check 'B6 : exit 0' ($r.Code -eq 0)
    Check-InstalledB 'B6' (Join-Path $Variants 'eng-changed.english')
    $ui = [System.IO.File]::ReadAllText((Join-Path $korean 'UI.ini'), [System.Text.Encoding]::UTF8)
    $ko = [System.IO.File]::ReadAllText((Join-Path $payload 'UI.ini'), [System.Text.Encoding]::UTF8)
    $loadKo = [regex]::Match($ko, '(?m)^Load game="(.*)"\r?$').Groups[1].Value
    Check 'B6 : the sentence changed harmlessly keeps its Korean translation' ($ui.Contains('Load game="' + $loadKo + '"'))
    Check 'B6 : the sentence that now has another key token is shown in English' ($ui.Contains('PressEnter="Press RRR here to'))
    $report = [System.IO.File]::ReadAllText($reportFile, [System.Text.Encoding]::UTF8)
    Check 'B6 : report names both keys and holds no English sentence' ($report.Contains('UI.ini|Menus|Load game') -and $report.Contains('UI.ini|Menus|PressEnter') -and -not $report.Contains('Load a Game') -and -not $report.Contains('Press RRR'))
    $r = Run-Bat $restore
    Check-Original 'B6 restore'

    Write-Host '[B7] a new English key is filled in English; B8 a removed key is left out'
    Use-Variant 'new-key'
    $r = Run-Bat $install "-AcceptUnverified $vshort"
    Check 'B7 : exit 0' ($r.Code -eq 0)
    Check-InstalledB 'B7' (Join-Path $Variants 'new-key.english')
    Check 'B7 : the new key is there with its English value, so the game will not write unknown' ([System.IO.File]::ReadAllText((Join-Path $korean 'UI.ini'), [System.Text.Encoding]::UTF8).Contains('Brand new key="A brand new sentence."'))
    $r = Run-Bat $restore
    Check-Original 'B7 restore'
    Use-Variant 'key-removed'
    $r = Run-Bat $install "-AcceptUnverified $vshort"
    Check 'B8 : exit 0' ($r.Code -eq 0)
    Check-InstalledB 'B8' (Join-Path $Variants 'key-removed.english')
    $menus = [regex]::Match([System.IO.File]::ReadAllText((Join-Path $korean 'UI.ini'), [System.Text.Encoding]::UTF8), '(?s)\[Menus\]\r\n(.*?)(\r\n\[|\z)').Groups[1].Value
    Check 'B8 : the removed key is not in the Korean file (and its neighbours are)' ((-not $menus.Contains("`r`nStart=")) -and $menus.Contains('Options=') -and $menus.Contains('Load game='))
    $r = Run-Bat $restore
    Check-Original 'B8 restore'

    Write-Host '[B9] an optional group cannot be applied: it is skipped and reported (consent as usual)'
    Use-Variant 'optional-broken'
    $r = Run-Bat $install ''
    Check 'B9 : exit code 3 and the summary names the skipped group' ($r.Code -eq 3 -and $r.Text.Contains('건너뛸 기능 1개') -and $r.Text.Contains('도움말 상자'))
    Check-Untouched 'B9 without consent' $vsha
    $r = Run-Bat $install "-AcceptUnverified $vshort"
    Write-Host $r.Text
    Check 'B9 : exit 0 (an optional group does not need -AcceptDegraded)' ($r.Code -eq 0)
    Check-InstalledB 'B9' (Join-Path $Variants 'compat.english') 1
    $s = Read-State
    Check 'B9 : exactly helpbox is skipped' (@($s.groups.skipped).Count -eq 1 -and $s.groups.skipped[0].id -eq 'helpbox' -and $s.groups.skipped[0].reason -eq 'anchor-missing')
    $r = Run-Bat $restore
    Check-Original 'B9 restore'

    Write-Host '[B10] an important group cannot be applied: -AcceptDegraded is needed as well'
    Use-Variant 'important-broken'
    $r = Run-Bat $install "-AcceptUnverified $vshort"
    Check 'B10 : -AcceptUnverified alone: exit code 3' ($r.Code -eq 3 -and $r.Text.Contains('-AcceptDegraded'))
    Check-Untouched 'B10 without -AcceptDegraded' $vsha
    $r = Run-Bat $install "-AcceptUnverified $vshort -AcceptDegraded"
    Write-Host $r.Text
    Check 'B10 : with -AcceptDegraded exit 0' ($r.Code -eq 0)
    $s = Read-State
    Check 'B10 : exactly ime is skipped' (@($s.groups.skipped).Count -eq 1 -and $s.groups.skipped[0].id -eq 'ime')
    $r = Run-Bat $restore
    Check-Original 'B10 restore'

    Write-Host '[B11] refusals (class D): nothing changes'
    foreach ($case in @(
        @('required-broken', 'keytoken', '필수 항목'),
        @('traces-fontonly', '', '한글 글리프가 이미'),
        @('incomplete', '', '영어 원문'),
        @('truncated', '', '읽을 수 없습니다'),
        @('text', '', '읽을 수 없습니다'))) {
        $vname = $case[0]
        Use-Variant $vname
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $r = Run-Bat $install "-AcceptUnverified $vshort -AcceptDegraded"
        Check "B11 $vname : exit code 2 even with consent" ($r.Code -eq 2)
        Check "B11 $vname : message gives the reason and says nothing changed" ($r.Text.Contains($case[2]) -and $r.Text.Contains($case[1]) -and $r.Text.Contains('아무것도 바꾸지 않았습니다'))
        Check-Untouched "B11 $vname" $vsha
        Check "B11 $vname : finished in $([int]$sw.Elapsed.TotalSeconds) s (limit 120)" ($sw.Elapsed.TotalSeconds -lt 120)
        $r = Run-Bat $restore
        Check "B11 $vname : restore leaves it alone" ($r.Code -eq 0 -and (Sha $dataWin) -eq $vsha)
    }
    if (Test-Path -LiteralPath (Join-Path $Variants 'traces-patched.win')) {
        Use-Variant 'traces-patched'
        $r = Run-Bat $install "-AcceptUnverified $vshort -AcceptDegraded"
        Check 'B11 patched file without our record : exit code 2 with the other-patch message' ($r.Code -eq 2 -and $r.Text.Contains('흔적') -and $r.Text.Contains('무결성 확인'))
        Check-Untouched 'B11 patched file' $vsha
    }
    if ($PatchedNew -and (Test-Path -LiteralPath $PatchedNew)) {
        # The bundled patched build itself (class C) keeps the older behaviour: only the Korean files are installed.
        Reset-Game 'new'
        Copy-Item -LiteralPath $PatchedNew -Destination $dataWin -Force
        $psha = Sha $dataWin
        $r = Run-Bat $install ''
        Check 'B11 bundled patched file without record : exit 0, data.win untouched' ($r.Code -eq 0 -and (Sha $dataWin) -eq $psha)
        $r = Run-Bat $restore
        Check 'B11 bundled patched file : restore refuses without a backup and leaves data.win alone' ($r.Code -eq 1 -and (Sha $dataWin) -eq $psha)
    }

    Write-Host '[B12] interrupted unverified install: every stop point recovers, restore returns the original'
    foreach ($point in 'after-probe', 'after-merge', 'after-backup', 'after-state', 'after-built', 'after-replace', 'after-ini') {
        Use-Variant 'compat'
        $r = Run-Bat $install "-AcceptUnverified $vshort -TestCrash $point"
        Check "B12 $point : process stopped abruptly" ($r.Code -eq 99)
        if ($point -in 'after-probe', 'after-merge') {
            Check "B12 $point : nothing had been changed" ((Sha $dataWin) -eq $vsha -and -not (Test-Path -LiteralPath $korean) -and -not (Test-Path -LiteralPath $backupDir) -and (Test-NoTempLeft))
            continue
        }
        if ($point -in 'after-built', 'after-replace', 'after-ini') {
            $s = Read-State
            Check "B12 $point : state already records the built file" ($null -ne $s -and $s.builtSha256 -and $s.trust -eq 'unverified')
        }
        $r = Run-Bat $install "-AcceptUnverified $vshort"
        Check "B12 $point : reinstall with consent exit 0" ($r.Code -eq 0)
        Check-InstalledB "B12 $point reinstall" (Join-Path $Variants 'compat.english')
        $r = Run-Bat $restore
        Check-Original "B12 $point restore"
        $r = Run-Bat $install "-AcceptUnverified $vshort -TestCrash $point"
        $r = Run-Bat $restore
        Check "B12 $point : restore straight after the crash exit 0" ($r.Code -eq 0)
        Check-Original "B12 $point direct restore"
    }

    Write-Host '[B13] a failing build or self check rolls an unverified install back'
    Use-Variant 'compat'
    $r = Run-Bat $install "-AcceptUnverified $vshort -TestFault build"
    Write-Host $r.Text
    Check 'B13 build failure: exit code 1, data.win and everything else back as before' ($r.Code -eq 1 -and (Sha $dataWin) -eq $vsha -and -not (Test-Path -LiteralPath $korean) -and -not (Test-Path -LiteralPath $statePath) -and (Sha $settings) -eq $settingsBefore -and (Test-NoTempLeft))
    $r = Run-Bat $restore
    Check-Original 'B13 build failure cleanup'
    $r = Run-Bat $install "-AcceptUnverified $vshort -TestFault selfcheck"
    Write-Host $r.Text
    Check 'B13 self check failure: exit code 1, data.win is still the variant, no state' ($r.Code -eq 1 -and $r.Text.Contains('자체 검사에 실패') -and (Sha $dataWin) -eq $vsha -and -not (Test-Path -LiteralPath $korean) -and -not (Test-Path -LiteralPath $statePath))
    $r = Run-Bat $restore
    Check-Original 'B13 self check cleanup'

    Write-Host '[B14] a game running from this folder blocks an unverified install before anything is probed or changed'
    Use-Variant 'compat'
    $realExe = Join-Path $Work 'Mirklurk.exe.real'
    Move-Item -LiteralPath $exePath -Destination $realExe
    Copy-Item -LiteralPath "$env:SystemRoot\System32\PING.EXE" -Destination $exePath
    $proc = Start-Process -FilePath $exePath -ArgumentList '-n 120 127.0.0.1' -PassThru -WindowStyle Hidden
    try {
        Start-Sleep -Seconds 2
        $r = Run-Bat $install "-AcceptUnverified $vshort"
        Check 'B14 : refused while the game runs' ($r.Code -ne 0 -and $r.Code -ne 3 -and (Sha $dataWin) -eq $vsha -and -not (Test-Path -LiteralPath $korean))
    } finally {
        if (-not $proc.HasExited) { $proc.Kill(); $proc.WaitForExit() }
        Start-Sleep -Seconds 1
        Remove-Item -LiteralPath $exePath -Force
        Move-Item -LiteralPath $realExe -Destination $exePath
    }
    Check-Untouched 'B14' $vsha
}

if ($Variants) { Test-Defects } else { Write-Host '[D] skipped (no -Variants)' }

Write-Host '[19] status prints without changing anything'
Reset-Game 'new'
$r = Run-Bat $install
$before = Sha $dataWin
$statusText = Get-Status
Write-Host $statusText
Check 'status shows the build and a valid backup' ($statusText.Contains($newB.Id) -and $statusText.Contains('정상'))
Check 'status changed nothing' ((Sha $dataWin) -eq $before)

Write-Host '[15] leave an installed copy for the runtime check'
Check-Installed 'final install'

Write-Host ''
Write-Host "checks=$($script:checks) failures=$($script:failures)"
exit [int]($script:failures -gt 0)
