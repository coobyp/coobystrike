@echo off
rem CoobyStrike for friends. Keep this one file and double-click it to play: it gets the newest version,
rem asks your name and drops you into cooby's War server. Windows 10 or 11, nothing to install.
rem The game goes in %LOCALAPPDATA%\CoobyStrikePlay (about 160 MB the first time, about 50 MB per update).
title CoobyStrike
set "CS_FILE=%~f0"
set "CS_UPDATE="
rem The game itself opens this file again, with options, when the server moved to a newer version.
if not "%~1"=="" set "CS_UPDATE=1"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$t=[IO.File]::ReadAllText($env:CS_FILE); & ([scriptblock]::Create($t.Substring($t.IndexOf('#PS'+'BEGIN'))))"
if errorlevel 1 if not defined CS_UPDATE pause
exit /b

#PSBEGIN
$ErrorActionPreference = 'Stop'
$src = 'https://war.coobyp.com/launcher'      # the pack the live War server runs (tools/web-deploy.sh)
$rel = 'https://github.com/coobyp/coobystrike/releases/latest/download/manifest.json'   # has the engine
$dir = Join-Path $env:LOCALAPPDATA 'CoobyStrikePlay'
$exe = "$dir\CoobyStrike.exe"; $pck = "$dir\CoobyStrike.pck"
$update = [bool]$env:CS_UPDATE
if ($env:CS_TEST_SRC) { $src = $env:CS_TEST_SRC }   # tests
New-Item -ItemType Directory -Force $dir | Out-Null

function Get-Json($url) {
    $t = & curl.exe -fsSL --retry 2 --connect-timeout 15 "$url`?t=$([DateTime]::UtcNow.Ticks)"
    if ($LASTEXITCODE -ne 0) { throw "Can't reach the CoobyStrike server. Check your internet, or ask cooby if it's down." }
    ($t -join "`n") | ConvertFrom-Json
}
function Read-Text($path) { if (Test-Path $path) { (Get-Content $path -Raw -Encoding UTF8).Trim() } else { '' } }
function Get-Checked($url, $sha, $to) {   # download, check, then swap in; "<file>.sha" remembers what we have
    if ((Test-Path $to) -and (Read-Text "$to.sha") -eq $sha) { return }
    $part = "$to.part"
    & curl.exe -fL --retry 3 --connect-timeout 15 -# -o $part $url
    if ($LASTEXITCODE -ne 0) { throw 'The download broke off. Run this file again.' }
    if ((Get-FileHash $part -Algorithm SHA256).Hash -ne $sha) { Remove-Item $part; throw 'The download came out damaged. Run this file again.' }
    for ($i = 0; ; $i++) {   # a game that just asked for the update may still be closing
        try { Move-Item $part $to -Force; break }
        catch { if ($i -ge 20) { throw 'CoobyStrike is still open. Close it and run this file again.' }; Start-Sleep -Milliseconds 500 }
    }
    [IO.File]::WriteAllText("$to.sha", $sha)
}

try {
    $nameFile = "$dir\name.txt"
    $name = Read-Text $nameFile
    if (-not $update) {
        Write-Host "`n  COOBYSTRIKE`n" -ForegroundColor Magenta
        do {
            $typed = Read-Host $(if ($name) { "  Your name (Enter for $name)" } else { '  Your name' })
            $typed = ($typed -replace '["\\%\p{C}]', '').Trim()
            if ($typed) { $name = $typed.Substring(0, [Math]::Min(24, $typed.Length)).Trim() }
        } until ($name)
        [IO.File]::WriteAllText($nameFile, $name)
        Write-Host "`n  Checking for updates..."
    }
    $have = Read-Text "$dir\version.txt"
    $m = Get-Json "$src/manifest.json"
    # The server restarts on a new version a moment before its files are up: wait for them.
    for ($i = 0; $update -and $m.version -eq $have -and $i -lt 30; $i++) { Start-Sleep 3; $m = Get-Json "$src/manifest.json" }
    $stuck = $update -and $m.version -eq $have
    if ((Read-Text "$dir\engine.txt") -ne $m.engine -or -not (Test-Path $exe)) {
        $r = (Get-Json $rel).runtime
        if ($r.engine -ne $m.engine) { throw "The new game engine isn't out yet. Try again in a bit, or tell cooby." }
        Write-Host '  Getting the game engine (only this once)...'
        Get-Checked $r.url $r.sha256 $exe
        [IO.File]::WriteAllText("$dir\engine.txt", $m.engine)
    }
    if ($m.version -ne $have) { Write-Host "  Getting CoobyStrike $($m.version)..." }
    Get-Checked "$src/$($m.pack)" $m.sha256 $pck
    [IO.File]::WriteAllText("$dir\version.txt", $m.version)
    Write-Host "  Starting CoobyStrike $($m.version). Have fun, $name."
    $join = if ($m.join) { $m.join } else { 'wss://war.coobyp.com/ws' }
    $a = "-- --connect=$join `"--name=$name`" `"--launcher=$env:CS_FILE`""
    if ($stuck) { $a += ' --relaunched' }   # nothing newer to get: don't come back here in a loop
    if ($env:CS_TEST_ARGS) { $a = $env:CS_TEST_ARGS.Replace('--ARGS--', $a) }
    Start-Process $exe -ArgumentList $a -WorkingDirectory $dir
    exit 0
} catch {
    Write-Host "`n  $($_.Exception.Message)`n" -ForegroundColor Red
    exit 1
}
