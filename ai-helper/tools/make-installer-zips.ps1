<#
Builds the install packages of the AI Helper hooks, one zip per platform, in ai-helper\dist\:
  ai-helper-win.zip     Windows 10/11 (Windows PowerShell 5.1, nothing to install)   double-click the .bat files
  ai-helper-mac.zip     macOS (needs PowerShell 7: brew install --cask powershell)   double-click the .command files
  ai-helper-linux.zip   Linux (needs PowerShell 7)                                   run the scripts in tools/ with pwsh

VS Code task: "AI Helper: build install zips (win, mac, linux)".
  powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\tools\make-installer-zips.ps1 [-Platform all|win|mac|linux] [-OutDir <folder>]
  pwsh -NoProfile -File ai-helper/tools/make-installer-zips.ps1

Every zip holds ONE folder (ai-helper-<platform>\) that has the layout of the repo's ai-helper\ folder where it matters:
  README.txt, the launchers (install-usb, install-mqtt, install-webhook, diagnose-mqtt, set-idle, uninstall), mqtt\README.md and
  tools\ with the six scripts plus claude-hooks\, copilot-hooks\ and codex-hooks\ (Devin uses the Claude hooks). The three roles are in every zip:
  install-usb   the semaphore is plugged into THIS computer (COM port / serial device, no network)
  install-mqtt  the semaphore is elsewhere: the hooks publish to an MQTT broker (AWS WorkSpace, remote dev box)
  install-webhook  the semaphore is on the same network (WiFi): the hooks call its HTTP webhook (address asked once)
  uninstall     takes the hooks out again, and only ours (hooks of other tools stay, also in the same files)
The launchers are generated here (a few lines each, they only start the PowerShell script of the same name), so the repo
holds one implementation, the .ps1 files. Nothing else is needed on the other computer: no git, VS Code or ESPHome.

Line endings are set per platform whatever the working tree has (CRLF for Windows, LF for macOS/Linux). The macOS/Linux zips
also carry Unix permissions (scripts executable) and are marked as made on Unix, because unzip and macOS' Archive Utility
ignore the permissions of an entry that a Windows tool wrote.
Works on Windows PowerShell 5.1 and PowerShell 7. Keep this file ASCII.
#>
param(
  [ValidateSet('all', 'win', 'mac', 'linux')][string]$Platform = 'all',
  [string]$OutDir
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$root = Split-Path -Parent $PSScriptRoot                 # ...\ai-helper
if (-not $OutDir) { $OutDir = Join-Path $root 'dist' }
$built = Get-Date -Format 'yyyy-MM-dd HH:mm'

# ---- what goes in (names are relative to ai-helper/, with forward slashes) ---------------------------------------
$scripts = 'install-usb', 'install-mqtt', 'install-webhook', 'diagnose-mqtt', 'set-idle', 'uninstall', 'install-desktop-watcher', 'uninstall-desktop-watcher', 'install-devin-watcher', 'uninstall-devin-watcher'
$items = New-Object System.Collections.Generic.List[object]
foreach ($s in $scripts) { $items.Add(@{ from = (Join-Path $root "tools/$s.ps1"); name = "tools/$s.ps1"; script = $true }) }
foreach ($dir in 'claude-hooks', 'copilot-hooks', 'codex-hooks', 'claude-desktop-watcher') {
  $base = Join-Path (Join-Path $root 'tools') $dir
  if (-not (Test-Path $base)) { throw "Missing folder: $base" }
  Get-ChildItem -Path $base -File -Recurse | ForEach-Object {
    $rel = ($_.FullName.Substring($root.Length).TrimStart('\', '/')) -replace '\\', '/'
    $items.Add(@{ from = $_.FullName; name = $rel; script = $false })
  }
}
$items.Add(@{ from = (Join-Path $root 'mqtt/README.md'); name = 'mqtt/README.md'; script = $false })
foreach ($i in $items) { if (-not (Test-Path $i.from)) { throw "Missing file: $($i.from)" } }

# the files the installers refuse to run without
$required = @(
  'tools/install-usb.ps1', 'tools/install-mqtt.ps1', 'tools/install-webhook.ps1', 'tools/diagnose-mqtt.ps1', 'tools/set-idle.ps1', 'tools/uninstall.ps1',
  'tools/claude-hooks/install.ps1', 'tools/claude-hooks/settings-hooks.json', 'tools/claude-hooks/ai-helper-status-sync.ps1',
  'tools/claude-hooks/ai-helper-usage-sync.ps1', 'tools/claude-hooks/ai-helper-usb.ps1',
  'tools/copilot-hooks/install.ps1', 'tools/copilot-hooks/ai-helper.json',
  'tools/codex-hooks/install.ps1', 'tools/codex-hooks/hooks.template.json',
  'tools/install-desktop-watcher.ps1', 'tools/uninstall-desktop-watcher.ps1', 'tools/install-devin-watcher.ps1', 'tools/uninstall-devin-watcher.ps1', 'tools/claude-desktop-watcher/ai-helper-desktop-watch.ps1',
  'tools/claude-desktop-watcher/ai-helper-buttons-mac.swift', 'tools/claude-desktop-watcher/ai-helper-buttons-linux.py',
  'mqtt/README.md')
foreach ($need in $required) {
  if (-not ($items | Where-Object { $_.name -eq $need })) { throw "Not in the package: $need" }
}

# ---- launchers (generated) -----------------------------------------------------------------------------------
$launcherText = @{
  'install-devin-watcher' = 'Optional, experimental: a window watcher for Devin Desktop. The hooks already cover local Devin.'
  'uninstall-devin-watcher' = 'Removes only the Devin Desktop watcher; the hooks stay.'
  'uninstall-desktop-watcher' = 'Removes only the Claude desktop watcher; the hooks stay.'
  'install-desktop-watcher' = 'Optional: makes the semaphore follow the Claude desktop app (Chat and Projects). Run it after one of the other installs.'
  'install-usb'   = 'Installs the AI Helper hooks for the USB semaphore plugged into this computer.'
  'install-mqtt'  = 'Installs the AI Helper hooks for a computer WITHOUT the semaphore (they publish to an MQTT broker).'
  'install-webhook' = 'Installs the AI Helper hooks for the WiFi semaphore on your network (they call its HTTP webhook; asks for its address).'
  'diagnose-mqtt' = 'Finds where the chain breaks when the semaphore does not react (settings, hooks, broker, semaphore).'
  'set-idle'      = 'Puts the semaphore back to Idle (e.g. after Ctrl+C in an agent, which runs no hook).'
  'uninstall'     = 'Removes the AI Helper hooks again (only ours: hooks of other tools stay) and asks before it changes anything.'
}

function New-BatLauncher([string]$name) {
  $lines = @('@echo off', "rem $($launcherText[$name])", ("rem Starts tools\$name.ps1 with Windows PowerShell; extra arguments are passed on."), 'setlocal',
    ("powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"%~dp0tools\$name.ps1`" %*"),
    'set "RC=%errorlevel%"')
  if ($name -eq 'set-idle') {
    # a double-click that worked closes itself after a moment; a failure stays on screen
    $lines += 'if "%RC%"=="0" (timeout /t 2 /nobreak >nul) else (echo. & pause)'
  } else {
    $lines += 'echo.', 'pause'
  }
  $lines += 'endlocal & exit /b %RC%'
  return ($lines -join "`n") + "`n"
}

function New-CommandLauncher([string]$name) {
  return @"
#!/bin/sh
# $($launcherText[$name])
# Starts tools/$name.ps1 with PowerShell 7; extra arguments are passed on.
cd "`$(dirname "`$0")" || exit 1
PATH="`$PATH:/opt/homebrew/bin:/usr/local/bin:/usr/local/microsoft/powershell/7:/snap/bin"
if ! command -v pwsh >/dev/null 2>&1; then
  echo "PowerShell 7 (pwsh) is needed. Install it once:"
  echo "  macOS:  brew install --cask powershell"
  echo "  Linux:  https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-linux"
  echo "Then run this again."
  RC=1
else
  pwsh -NoProfile -File "tools/$name.ps1" "`$@"
  RC=`$?
fi
# a double-clicked Terminal window: keep the messages readable
if [ -t 0 ] && [ "`$#" -eq 0 ]; then
  echo
  printf 'Press Return to close. '
  read -r _
fi
exit "`$RC"
"@ + "`n"
}

# ---- README.txt per platform ---------------------------------------------------------------------------------
function New-Readme([string]$platform) {
  $ps7 = @"
PowerShell 7 is needed once (the hooks are PowerShell scripts, as on Windows):
  macOS:  brew install --cask powershell      (Homebrew: https://brew.sh)
  Linux:  https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-linux
"@
  $tail = @"

LOCAL MODE ONLY: the light follows Claude and Devin only when they run on a computer where the hooks are installed. Cloud
sessions (web, phone, the desktop app's Chat and Projects) run no hooks. For the Claude desktop app you can optionally run
install-desktop-watcher; no other installer installs it. For Devin Desktop there is an experimental install-devin-watcher
(how to set its button names: the comment at the top of tools/claude-desktop-watcher/ai-helper-desktop-watch.ps1).

Turning the light off without Home Assistant or the web page:
  - Done goes back to Idle by itself after 10 minutes (the board's "Done Auto Idle" setting, 0 = never).
  - Starting and closing an agent session sets Idle.
  - set-idle sets Idle right now, e.g. after you interrupted an agent with Ctrl+C, which runs no hook.
Hooks you already have are kept: the installers merge theirs into your agent settings and only replace older copies of
their own scripts. It is safe to run them again; what is replaced is first copied to ~/.claude/backups, ~/.copilot/backups
and ~/.codex/backups. Agents: Claude Code (Devin reads the same hooks) and GitHub Copilot, plus OpenAI Codex when this computer
has it (to choose yourself, name them: claude, copilot, codex).
Codex only: quit it completely and start it again, then trust the AI Helper hooks (desktop app: Settings > Hooks; CLI: /hooks).
Taking the hooks out again removes ONLY the AI Helper's: every other hook (also one in the same file or group) and every other
setting stays, and what is changed is copied to <agent folder>/backups/ai-helper-uninstall-<time> first. -Check shows what would go.
"@
  switch ($platform) {
    'win' { return @"
AI Helper - hooks for Windows (the semaphore shows what your coding agent is doing)
Built $built

Extract this zip to any folder, keep the folders next to the .bat files, then pick ONE of these:

A. The semaphore (ESP32-C3) is plugged into THIS PC
   1. Plug it into a USB port. Windows 10/11 needs no driver for it.
   2. Double-click install-usb.bat. It installs the Claude Code and GitHub Copilot hooks for your user (and the
      OpenAI Codex hooks when this PC has Codex), sets AI_HELPER_TRANSPORT=usb (the COM port only, never the WiFi
      webhook) and pings the board.
        install-usb.bat claude     only Claude Code (also: copilot, codex, or a list: claude,copilot)
   3. Restart your agents, and VS Code if you start them from it.

B. The semaphore is somewhere else; this PC is an AWS WorkSpace or a remote dev box
   1. Double-click install-mqtt.bat. It asks for the broker, the PUBLISH-ONLY user name and password and the topic
      base, installs the hooks, switches them to the mqtt transport and tests (Reasoning for 3 seconds, then Idle).
        install-mqtt.bat claude       only Claude Code (also: copilot, codex)
        install-mqtt.bat uninstall    back to the default transport
   2. If the light does not react: double-click diagnose-mqtt.bat; it finds where the chain breaks.
   3. Restart your agents. The full guide (broker, flashing the semaphore) is mqtt\README.md.

C. The semaphore is on your WiFi / network (the one with the web page and the webhook; this PC reaches it directly)
   1. Find its IP address (your router's device list, "ai-semaphore"; or open http://ai-semaphore.local/).
   2. Double-click install-webhook.bat. It asks for the address, checks that the semaphore answers, installs the hooks,
      sets AI_HELPER_TRANSPORT=http (WiFi only), and shows Reasoning for 2 seconds, then Idle.
        install-webhook.bat -Address 192.168.1.50       no question (also: ai-semaphore.local, 192.168.1.50:8080)
        install-webhook.bat -Address 192.168.1.50 claude    only Claude Code (also: copilot, codex)
        install-webhook.bat -Transport both              WiFi AND a USB semaphore on the same desk
   3. Restart your agents.

D. Remove the hooks again
   Double-click uninstall.bat. It lists what it will remove and asks first; hooks of other tools stay.
        uninstall.bat -Check      only list what would be removed (changes nothing)
        uninstall.bat claude      only Claude Code (also: copilot, codex); -Yes does not ask; -KeepSettings keeps the broker settings
   Restart your agents afterwards.
$tail
Claude desktop app (Chat and Projects run no hooks): after A, B or C double-click install-desktop-watcher.bat.
   uninstall.bat removes it too; only the watcher: uninstall-desktop-watcher.bat

Needs Windows PowerShell 5.1 (part of Windows 10/11); nothing to install.
Back to the default transport (USB first, the WiFi webhook when there is no USB board): reg delete HKCU\Environment /v AI_HELPER_TRANSPORT /f
"@ }
    'mac' { return @"
AI Helper - hooks for macOS (the semaphore shows what your coding agent is doing)
Built $built

$ps7
Unzip, keep the folders next to the .command files, then pick ONE of these:

A. The semaphore (ESP32-C3) is plugged into THIS Mac (no driver needed; allow the accessory if macOS asks)
   Double-click install-usb.command. It installs the Claude Code and GitHub Copilot hooks for your user (and the
   Codex hooks when this Mac has Codex), selects the usb transport (~/.ai-helper/transport) and pings the board.
   Or in Terminal:   sh install-usb.command            sh install-usb.command claude,codex

B. The semaphore is somewhere else (this Mac reaches it through an MQTT broker)
   Double-click install-mqtt.command; it asks for the broker, the PUBLISH-ONLY user name and password and the topic
   base. Then diagnose-mqtt.command if the light does not react. Full guide: mqtt/README.md.
   Or in Terminal:   sh install-mqtt.command            sh install-mqtt.command uninstall

C. The semaphore is on your WiFi / network (the one with the web page and the webhook; this Mac reaches it directly)
   Find its IP address (your router's device list, "ai-semaphore"; or open http://ai-semaphore.local/), then double-click
   install-webhook.command: it asks for the address, checks that the semaphore answers, installs the hooks, selects the
   http transport (WiFi only) and shows Reasoning for 2 seconds, then Idle.
   Or in Terminal:   sh install-webhook.command -Address 192.168.1.50       sh install-webhook.command -Address ai-semaphore.local claude
   (-Transport both: WiFi and a USB semaphore on the same desk.)

D. Remove the hooks again
   Double-click uninstall.command. It lists what it will remove and asks first; hooks of other tools stay.
   Or in Terminal:   sh uninstall.command -Check        (only list)       sh uninstall.command claude       sh uninstall.command -Yes

Claude desktop app (Chat and Projects run no hooks): after A, B or C double-click install-desktop-watcher.command
(needs the Xcode command line tools: xcode-select --install). Then allow it in System Settings > Privacy & Security >
Accessibility (the entry macOS asks about: pwsh or ai-helper-buttons-mac).
uninstall.command removes it too; only the watcher: sh uninstall-desktop-watcher.command

macOS may refuse a downloaded .command ("unidentified developer"): right-click it, choose Open, or use the sh form above.
Restart your agents afterwards.
$tail
Back to the default transport (USB first, the WiFi webhook without a USB board): delete ~/.ai-helper/transport
"@ }
    default { return @"
AI Helper - hooks for Linux (the semaphore shows what your coding agent is doing)
Built $built

$ps7
Unzip, keep the folders together, then in a terminal in this folder pick ONE of these:

A. The semaphore (ESP32-C3) is plugged into THIS computer
   pwsh -NoProfile -File tools/install-usb.ps1                 Claude Code and GitHub Copilot hooks (Codex too if found)
   pwsh -NoProfile -File tools/install-usb.ps1 claude,codex    a choice (claude, copilot, codex)
   Your user needs access to /dev/ttyACM* (usually: sudo usermod -aG dialout `$USER, then log in again).

B. The semaphore is somewhere else (this machine reaches it through an MQTT broker)
   pwsh -NoProfile -File tools/install-mqtt.ps1                asks for the broker, the PUBLISH-ONLY user name and password, the topic base
   pwsh -NoProfile -File tools/install-mqtt.ps1 uninstall      back to the default transport
   pwsh -NoProfile -File tools/diagnose-mqtt.ps1               when the light does not react
   Full guide: mqtt/README.md.

C. The semaphore is on your WiFi / network (the one with the web page and the webhook; this machine reaches it directly)
   pwsh -NoProfile -File tools/install-webhook.ps1                          asks for its address (router's device list, "ai-semaphore")
   pwsh -NoProfile -File tools/install-webhook.ps1 -Address 192.168.1.50    no question; also ai-semaphore.local, 192.168.1.50:8080
   It checks that the semaphore answers, installs the hooks, selects the http transport (WiFi only; -Transport both adds a
   USB semaphore) and shows Reasoning for 2 seconds, then Idle. A choice of agents: ... -Address 192.168.1.50 claude,codex

D. Remove the hooks again (asks first; hooks of other tools stay)
   pwsh -NoProfile -File tools/uninstall.ps1 -Check            only list what would be removed (changes nothing)
   pwsh -NoProfile -File tools/uninstall.ps1                   all agents (or: claude, copilot, codex; -Yes does not ask)

Claude desktop app, beta (Chat and Projects run no hooks): after A, B or C:
   sudo apt install python3-gi gir1.2-atspi-2.0
   pwsh -NoProfile -File tools/install-desktop-watcher.ps1                then quit Claude completely and start it again
   pwsh -NoProfile -File tools/uninstall-desktop-watcher.ps1              (only the watcher; tools/uninstall.ps1 removes it too)

The scripts are executable and start with a pwsh shebang, so ./tools/install-usb.ps1 works too.
Restart your agents afterwards.
$tail
Set Idle now: pwsh -NoProfile -File tools/set-idle.ps1       Back to the default transport (USB first, the WiFi webhook without a USB board): delete ~/.ai-helper/transport
"@ }
  }
}

# ---- zip writing ---------------------------------------------------------------------------------------------
function ConvertTo-LineEnding([byte[]]$bytes, [string]$eol) {
  $latin1 = [Text.Encoding]::GetEncoding(28591)            # 1:1 bytes <-> chars: only the line ends change
  $text = $latin1.GetString($bytes) -replace "`r?`n", $(if ($eol -eq 'crlf') { "`r`n" } else { "`n" })
  return , $latin1.GetBytes($text)
}

function Add-Entry($zip, [string]$name, [byte[]]$bytes, [int]$unixMode) {
  $entry = $zip.CreateEntry($name, [IO.Compression.CompressionLevel]::Optimal)
  if ($unixMode) { $entry.ExternalAttributes = ($unixMode -shl 16) }   # 0x81ED = -rwxr-xr-x, 0x81A4 = -rw-r--r--
  $stream = $entry.Open()
  try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
}

# A Windows tool writes "made on FAT" (0) into every entry; unzip and Archive Utility then ignore the Unix permissions.
# Walk the central directory and change the host byte of every entry to 3 (Unix).
function Set-ZipMadeOnUnix([string]$path) {
  $b = [IO.File]::ReadAllBytes($path)
  $eocd = -1
  for ($p = $b.Length - 22; $p -ge [Math]::Max(0, $b.Length - 65557); $p--) {
    if ($b[$p] -eq 0x50 -and $b[$p + 1] -eq 0x4B -and $b[$p + 2] -eq 5 -and $b[$p + 3] -eq 6) { $eocd = $p; break }
  }
  if ($eocd -lt 0) { throw "No end-of-central-directory record in $path" }
  $count = [BitConverter]::ToUInt16($b, $eocd + 10)
  $pos = [int][BitConverter]::ToUInt32($b, $eocd + 16)
  for ($n = 0; $n -lt $count; $n++) {
    if ($b[$pos] -ne 0x50 -or $b[$pos + 1] -ne 0x4B -or $b[$pos + 2] -ne 1 -or $b[$pos + 3] -ne 2) { throw "Bad central directory entry $n in $path" }
    $b[$pos + 5] = 3
    $pos += 46 + [BitConverter]::ToUInt16($b, $pos + 28) + [BitConverter]::ToUInt16($b, $pos + 30) + [BitConverter]::ToUInt16($b, $pos + 32)
  }
  [IO.File]::WriteAllBytes($path, $b)
}

function New-PlatformZip([string]$platform) {
  $top = "ai-helper-$platform"
  $outFile = Join-Path $OutDir "$top.zip"
  $eol = if ($platform -eq 'win') { 'crlf' } else { 'lf' }
  $unix = $platform -ne 'win'
  $utf8 = New-Object System.Text.UTF8Encoding($false)
  if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Force -Path $OutDir | Out-Null }
  if (Test-Path $outFile) { [IO.File]::Delete($outFile) }

  $launchers = @()
  if ($platform -ne 'linux') {
    $ext = if ($platform -eq 'win') { 'bat' } else { 'command' }
    foreach ($s in $scripts) { $launchers += , @{ name = "$s.$ext"; text = $(if ($platform -eq 'win') { New-BatLauncher $s } else { New-CommandLauncher $s }) } }
  }
  $names = New-Object System.Collections.Generic.List[string]
  $zip = [IO.Compression.ZipFile]::Open($outFile, [IO.Compression.ZipArchiveMode]::Create)
  try {
    foreach ($i in $items) {
      $bytes = ConvertTo-LineEnding ([IO.File]::ReadAllBytes($i.from)) $eol
      $mode = if (-not $unix) { 0 } elseif ($i.script) { 0x81ED } else { 0x81A4 }
      Add-Entry $zip "$top/$($i.name)" $bytes $mode
      $names.Add($i.name)
    }
    foreach ($l in $launchers) {
      $bytes = ConvertTo-LineEnding ($utf8.GetBytes($l.text)) $eol
      Add-Entry $zip "$top/$($l.name)" $bytes $(if ($unix) { 0x81ED } else { 0 })
      $names.Add($l.name)
    }
    Add-Entry $zip "$top/README.txt" (ConvertTo-LineEnding ($utf8.GetBytes((New-Readme $platform))) $eol) $(if ($unix) { 0x81A4 } else { 0 })
    $names.Add('README.txt')
  } finally { $zip.Dispose() }
  if ($unix) { Set-ZipMadeOnUnix $outFile }

  # read it back
  $check = [IO.Compression.ZipFile]::OpenRead($outFile)
  try {
    $got = @($check.Entries | ForEach-Object { $_.FullName })
    foreach ($need in ($required + 'README.txt')) { if ($got -notcontains "$top/$need") { throw "$top.zip is missing $need" } }
    foreach ($l in $launchers) { if ($got -notcontains "$top/$($l.name)") { throw "$top.zip is missing $($l.name)" } }
  } finally { $check.Dispose() }
  $size = [Math]::Round((Get-Item $outFile).Length / 1KB, 1)
  Write-Host ("  {0}  ({1} KB, {2} files{3})" -f $outFile, $size, $names.Count, $(if ($launchers.Count) { ', launchers: ' + (($launchers | ForEach-Object { $_.name }) -join ' ') } else { ', no launchers: run tools/*.ps1 with pwsh' }))
}

$platforms = if ($Platform -eq 'all') { @('win', 'mac', 'linux') } else { @($Platform) }
Write-Host 'Built:'
foreach ($p in $platforms) { New-PlatformZip $p }
Write-Host ''
Write-Host 'Copy the zip of the other computer there, extract it and follow README.txt (no git, VS Code or ESPHome needed).'
