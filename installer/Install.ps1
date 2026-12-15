<#
  Dawnwalker Haptics installer.
  Finds The Blood of Dawnwalker (Steam) and SimHub, installs UE4SS (downloaded from the
  official UE4SS GitHub release) with its config for this game, the DawnwalkerHaptics game mod
  and the SimHub plugin, and points the plugin at the game.

  Install.bat runs this. Options:
    -Uninstall          remove the mod and plugin (asks before removing UE4SS)
    -GameDir <path>     game folder (the one containing "Dawnwalker"), if not found automatically
    -SimHubDir <path>   SimHub folder, if not found automatically
    -NoPause            don't wait for a key at the end
#>
param(
    [switch]$Uninstall,
    [string]$GameDir,
    [string]$SimHubDir,
    [switch]$NoPause
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$SteamAppId   = '3751260'
$UE4SSVersion = 'v4.0.0'
$UE4SSZipUrl  = "https://github.com/UE4SS-RE/RE-UE4SS/releases/download/$UE4SSVersion/UE4SS_$UE4SSVersion.zip"
$UE4SSCfgUrl  = "https://github.com/UE4SS-RE/RE-UE4SS/releases/download/$UE4SSVersion/zCustomGameConfigs.zip"
$GameCfgName  = 'TheBloodOfDawnwalker'
$ModName      = 'DawnwalkerHaptics'
# UE4SS built-in mods that crash this game (or aren't needed): switched off
$BuiltinsOff  = @('CheatManagerEnablerMod', 'ConsoleCommandsMod', 'ConsoleEnablerMod', 'BPML_GenericFunctions', 'BPModLoaderMod', 'SplitScreenMod', 'LineTraceMod')

$Root = Split-Path -Parent $PSScriptRoot      # release folder (has files\ and installer\)
$Files = Join-Path $Root 'files'

function Say([string]$msg, [string]$color = 'Gray') { Write-Host $msg -ForegroundColor $color }
function Ok([string]$msg)   { Say "  OK  $msg" 'Green' }
function Warn([string]$msg) { Say "  !   $msg" 'Yellow' }
function Fail([string]$msg) { Say "  X   $msg" 'Red'; Finish 1 }
function Finish([int]$code) {
    if (-not $NoPause) { Write-Host ''; Read-Host 'Press Enter to close' | Out-Null }
    exit $code
}

# ---------------------------------------------------------------- admin when needed
function Test-Writable([string]$dir) {
    try {
        $probe = Join-Path $dir ('.dwh_write_test_' + [guid]::NewGuid().ToString('N'))
        [IO.File]::WriteAllText($probe, 'x'); Remove-Item $probe -Force
        return $true
    } catch { return $false }
}

function Restart-Elevated {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($isAdmin) { Fail 'Cannot write to the SimHub or game folder even as administrator.' }
    Say 'Administrator rights are needed to write to the SimHub or game folder. Asking Windows...' 'Yellow'
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    if ($Uninstall) { $argList += '-Uninstall' }
    if ($GameDir)   { $argList += @('-GameDir', "`"$GameDir`"") }
    if ($SimHubDir) { $argList += @('-SimHubDir', "`"$SimHubDir`"") }
    if ($NoPause)   { $argList += '-NoPause' }
    try { Start-Process powershell -Verb RunAs -ArgumentList $argList | Out-Null } catch { Fail 'Administrator rights were refused.' }
    exit 0
}

# ---------------------------------------------------------------- find the game
function Get-SteamLibraries {
    $steam = $null
    foreach ($k in 'HKCU:\Software\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam') {
        $p = Get-ItemProperty $k -ErrorAction SilentlyContinue
        if ($p.SteamPath)   { $steam = $p.SteamPath;   break }
        if ($p.InstallPath) { $steam = $p.InstallPath; break }
    }
    $libs = New-Object System.Collections.Generic.List[string]
    if ($steam) {
        $steam = $steam -replace '/', '\'
        $libs.Add($steam)
        $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
        if (Test-Path $vdf) {
            foreach ($m in [regex]::Matches((Get-Content $vdf -Raw), '"path"\s+"([^"]+)"')) {
                $libs.Add(($m.Groups[1].Value -replace '\\\\', '\'))
            }
        }
    }
    return $libs | Select-Object -Unique
}

function Find-Game {
    foreach ($lib in Get-SteamLibraries) {
        $acf = Join-Path $lib "steamapps\appmanifest_$SteamAppId.acf"
        if (Test-Path $acf) {
            $m = [regex]::Match((Get-Content $acf -Raw), '"installdir"\s+"([^"]+)"')
            if ($m.Success) {
                $dir = Join-Path $lib ("steamapps\common\" + $m.Groups[1].Value)
                if (Test-Path (Join-Path $dir 'Dawnwalker\Binaries\Win64')) { return $dir }
            }
        }
    }
    return $null
}

function Find-SimHub {
    $cands = New-Object System.Collections.Generic.List[string]
    $p = Get-ItemProperty 'HKCU:\Software\SimHub' -ErrorAction SilentlyContinue
    if ($p.InstallDirectory) { $cands.Add($p.InstallDirectory) }
    foreach ($k in 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*') {
        Get-ItemProperty $k -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -like 'SimHub version*' -and $_.InstallLocation } |
            ForEach-Object { $cands.Add($_.InstallLocation) }
    }
    $cands.Add("${env:ProgramFiles(x86)}\SimHub")
    foreach ($c in $cands) { if ($c -and (Test-Path (Join-Path $c 'SimHubWPF.exe'))) { return $c.TrimEnd('\') } }
    return $null
}

# ---------------------------------------------------------------- mods.txt
function Set-ModLine([string]$modsTxt, [string]$name, [int]$value) {
    $lines = New-Object System.Collections.Generic.List[string]
    if (Test-Path $modsTxt) { foreach ($l in [IO.File]::ReadAllLines($modsTxt)) { $lines.Add($l) } }
    $pattern = '^\s*' + [regex]::Escape($name) + '\s*:\s*\d+\s*$'
    $found = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match $pattern) { $lines[$i] = "$name : $value"; $found = $true }
    }
    if (-not $found -and $value -eq 1) {
        # new mods go above the built-in Keybinds block, which must stay last
        $at = -1
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match '^\s*;\s*Built-in keybinds' -or $lines[$i] -match '^\s*Keybinds\s*:') { $at = $i; break }
        }
        if ($at -ge 0) { $lines.Insert($at, "$name : $value"); $lines.Insert($at + 1, '') }
        else { $lines.Add("$name : $value") }
    }
    if (-not $found -and $value -eq 0) { return }
    [IO.File]::WriteAllLines($modsTxt, $lines, (New-Object Text.UTF8Encoding($false)))
}

function Remove-ModLine([string]$modsTxt, [string]$name) {
    if (-not (Test-Path $modsTxt)) { return }
    $pattern = '^\s*' + [regex]::Escape($name) + '\s*:'
    $lines = [IO.File]::ReadAllLines($modsTxt) | Where-Object { $_ -notmatch $pattern }
    [IO.File]::WriteAllLines($modsTxt, [string[]]$lines, (New-Object Text.UTF8Encoding($false)))
}

# ---------------------------------------------------------------- start
Get-ChildItem -Path $Root -Recurse -File -ErrorAction SilentlyContinue | Unblock-File -ErrorAction SilentlyContinue

Say ''
Say ('Dawnwalker Haptics ' + $(if ($Uninstall) { 'uninstaller' } else { 'installer' })) 'Cyan'
Say ''

if (-not $GameDir) { $GameDir = Find-Game }
if (-not $GameDir) {
    Warn 'Could not find The Blood of Dawnwalker in your Steam libraries.'
    $GameDir = (Read-Host 'Paste the game folder (the one that contains the "Dawnwalker" folder)').Trim('"', ' ')
}
$Win64 = Join-Path $GameDir 'Dawnwalker\Binaries\Win64'
if (-not (Test-Path $Win64)) { Fail "Not a Blood of Dawnwalker folder: $GameDir" }
Ok "Game: $GameDir"

if (-not $SimHubDir) { $SimHubDir = Find-SimHub }
if (-not $SimHubDir) {
    Warn 'Could not find SimHub.'
    $SimHubDir = (Read-Host 'Paste the SimHub folder (the one that contains SimHubWPF.exe)').Trim('"', ' ')
}
if (-not (Test-Path (Join-Path $SimHubDir 'SimHubWPF.exe'))) { Fail "Not a SimHub folder: $SimHubDir" }
Ok "SimHub: $SimHubDir"

# both programs must be closed: they lock the files we replace
foreach ($proc in @(@{ Name = 'Dawnwalker'; Label = 'The Blood of Dawnwalker' }, @{ Name = 'SimHubWPF'; Label = 'SimHub' })) {
    while (Get-Process -Name $proc.Name -ErrorAction SilentlyContinue) {
        Warn "$($proc.Label) is running. Close it, then press Enter (or type Q to quit)."
        if ((Read-Host) -match '^[qQ]') { Finish 1 }
    }
}

if (-not (Test-Writable $SimHubDir) -or -not (Test-Writable $Win64)) { Restart-Elevated }

$Ue4ssDir = Join-Path $Win64 'ue4ss'
$ModsDir  = Join-Path $Ue4ssDir 'Mods'
$ModsTxt  = Join-Path $ModsDir 'mods.txt'
$PluginDll = Join-Path $SimHubDir 'DawnwalkerHaptics.dll'
$PluginJson = Join-Path $SimHubDir 'PluginsData\DawnwalkerHaptics.json'

# ================================================================ uninstall
if ($Uninstall) {
    $modDir = Join-Path $ModsDir $ModName
    if (Test-Path $modDir) { Remove-Item $modDir -Recurse -Force; Ok 'Removed the game mod' }
    Remove-ModLine $ModsTxt $ModName
    if (Test-Path $PluginDll) { Remove-Item $PluginDll -Force; Ok 'Removed the SimHub plugin' }
    if (Test-Path (Join-Path $Ue4ssDir 'UE4SS.dll')) {
        $a = Read-Host 'Also remove UE4SS from the game? Other UE4SS mods would stop working. (y/N)'
        if ($a -match '^[yY]') {
            Remove-Item (Join-Path $Win64 'dwmapi.dll') -Force -ErrorAction SilentlyContinue
            Remove-Item $Ue4ssDir -Recurse -Force
            Ok 'Removed UE4SS'
        }
    }
    Say ''
    Say 'Done. Your SimHub settings for the plugin were kept (PluginsData\DawnwalkerHaptics.json).' 'Cyan'
    Finish 0
}

# ================================================================ install
$need = @((Join-Path $Files "$ModName\Scripts\main.lua"), (Join-Path $Files 'SimHub\DawnwalkerHaptics.dll'))
foreach ($f in $need) { if (-not (Test-Path $f)) { Fail "Missing file in the download: $f  (extract the whole zip first)" } }

# ---- UE4SS
$tmp = Join-Path $env:TEMP ('DawnwalkerHaptics_' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $tmp | Out-Null
try {
    if (Test-Path (Join-Path $Ue4ssDir 'UE4SS.dll')) {
        Ok 'UE4SS is already installed: keeping it'
    } else {
        Say "  ..  Downloading UE4SS $UE4SSVersion from github.com/UE4SS-RE ..."
        $zip = Join-Path $tmp 'ue4ss.zip'; $cfg = Join-Path $tmp 'cfg.zip'
        try {
            Invoke-WebRequest -Uri $UE4SSZipUrl -OutFile $zip -UseBasicParsing
            Invoke-WebRequest -Uri $UE4SSCfgUrl -OutFile $cfg -UseBasicParsing
        } catch { Fail "Download failed: $($_.Exception.Message)  Check your internet connection and run again." }
        Expand-Archive $zip (Join-Path $tmp 'ue4ss') -Force
        Expand-Archive $cfg (Join-Path $tmp 'cfg') -Force
        $src = Join-Path $tmp 'ue4ss'
        if (-not (Test-Path (Join-Path $src 'dwmapi.dll')) -or -not (Test-Path (Join-Path $src 'ue4ss\UE4SS.dll'))) { Fail 'The UE4SS download does not look right (dwmapi.dll / UE4SS.dll missing).' }

        $existing = Join-Path $Win64 'dwmapi.dll'
        if (Test-Path $existing) {
            Copy-Item $existing "$existing.before-ue4ss" -Force
            Warn "Another dwmapi.dll was in the game folder: saved as dwmapi.dll.before-ue4ss"
        }
        Copy-Item (Join-Path $src 'dwmapi.dll') $Win64 -Force
        Copy-Item (Join-Path $src 'ue4ss') $Win64 -Recurse -Force
        Ok "Installed UE4SS $UE4SSVersion"

        $gameCfg = Join-Path $tmp "cfg\$GameCfgName"
        if (Test-Path $gameCfg) {
            Copy-Item (Join-Path $gameCfg '*') $Ue4ssDir -Recurse -Force
            Ok "Applied UE4SS's settings for $GameCfgName"
        } else {
            Warn "UE4SS's game config for $GameCfgName was not in the download; UE4SS may still work."
        }
    }
} finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

# ---- game mod
$modDst = Join-Path $ModsDir $ModName
New-Item -ItemType Directory (Join-Path $modDst 'Scripts') -Force | Out-Null
Copy-Item (Join-Path $Files "$ModName\Scripts\main.lua") (Join-Path $modDst 'Scripts\main.lua') -Force
Ok 'Installed the game mod'

foreach ($b in $BuiltinsOff) { Set-ModLine $ModsTxt $b 0 }
Set-ModLine $ModsTxt $ModName 1
Ok "mods.txt: $ModName on, UE4SS's cheat/console mods off (they crash this game)"

# ---- SimHub plugin
Copy-Item (Join-Path $Files 'SimHub\DawnwalkerHaptics.dll') $PluginDll -Force
Ok 'Installed the SimHub plugin'

$eventFile = Join-Path $modDst 'haptics.txt'
New-Item -ItemType Directory (Split-Path $PluginJson) -Force | Out-Null
if (Test-Path $PluginJson) {
    $json = Get-Content $PluginJson -Raw | ConvertFrom-Json
    if ($json.PSObject.Properties.Name -contains 'EventFile') { $json.EventFile = $eventFile }
    else { $json | Add-Member -NotePropertyName EventFile -NotePropertyValue $eventFile }
    [IO.File]::WriteAllText($PluginJson, ($json | ConvertTo-Json -Depth 20), (New-Object Text.UTF8Encoding($false)))
    Ok 'Plugin settings kept; pointed at this game folder'
} else {
    [IO.File]::WriteAllText($PluginJson, (@{ EventFile = $eventFile } | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
    Ok 'Plugin pointed at this game folder (your shakers are copied from ShakeIt when SimHub starts)'
}

# ---- other mods known to crash after game patches
foreach ($f in 'TheBloodOfDawnwalkerCore.dll', 'TheBloodOfDawnwalkerCore.asi') {
    if (Test-Path (Join-Path $Win64 $f)) {
        Warn "$f (a camera/FOV fix) is in the game folder. Old versions crash the current game patch; update or remove it if the game crashes."
    }
}

Say ''
Say 'Done. Next:' 'Cyan'
Say '  1. Start SimHub. If it asks, enable "Dawnwalker Haptics" (left menu); press the Test buttons.'
Say '  2. Start the game. In game, F8 sends one of each effect to your shakers.'
Finish 0
