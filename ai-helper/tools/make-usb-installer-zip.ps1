<#
Builds the zip that installs the AI Helper hooks on another PC that only uses the USB semaphore (ESP32-C3 on a
COM port): ai-helper\dist\ai-helper-usb-only.zip. VS Code task: "AI Helper: zip USB-only installer".

  powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\tools\make-usb-installer-zip.ps1 [-OutFile <path.zip>]
  ... -Remote     the package for a machine WITHOUT the semaphore (AWS WorkSpace, remote box): install-remote.bat, which
                  points the hooks at an MQTT broker (ai-helper\dist\ai-helper-remote.zip); see remote\README.md

The zip has one folder, ai-helper-usb-only\, with install-usb-only.bat, set-idle.bat, claude-hooks\ (everything in the folder:
the scripts, settings-hooks.json, install.ps1, README), copilot-hooks\, codex-hooks\ and a short README.txt. On the other PC:
extract it anywhere and double-click install-usb-only.bat. Nothing else is needed (no git, no VS Code, no ESPHome).
Entries use forward slashes and the .bat gets Windows line endings whatever the working tree has.
Works on Windows PowerShell 5.1. Keep this file ASCII.
#>
param(
  [string]$OutFile,
  [switch]$Remote
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$root = Split-Path -Parent $PSScriptRoot                 # ...\ai-helper
$top  = if ($Remote) { 'ai-helper-remote' } else { 'ai-helper-usb-only' }
if (-not $OutFile) { $OutFile = Join-Path $root "dist\$top.zip" }

# ---- what goes in --------------------------------------------------------------------------------------------
$items = New-Object System.Collections.Generic.List[object]
if ($Remote) {
  $items.Add(@{ from = (Join-Path $root 'install-remote.bat'); name = 'install-remote.bat' })
  $items.Add(@{ from = (Join-Path $root 'install-remote.ps1'); name = 'install-remote.ps1' })
  $items.Add(@{ from = (Join-Path $root 'diagnose-remote.bat'); name = 'diagnose-remote.bat' })
  $items.Add(@{ from = (Join-Path $root 'diagnose-remote.ps1'); name = 'diagnose-remote.ps1' })
  $items.Add(@{ from = (Join-Path $root 'install-remote.sh'); name = 'install-remote.sh' })
  $items.Add(@{ from = (Join-Path $root 'diagnose-remote.sh'); name = 'diagnose-remote.sh' })
  $items.Add(@{ from = (Join-Path $root 'remote\README.md'); name = 'remote/README.md' })
} else {
  $items.Add(@{ from = (Join-Path $root 'install-usb-only.bat'); name = 'install-usb-only.bat' })
  $items.Add(@{ from = (Join-Path $root 'install-usb-only.sh'); name = 'install-usb-only.sh' })
}
$items.Add(@{ from = (Join-Path $root 'set-idle.bat'); name = 'set-idle.bat' })
$items.Add(@{ from = (Join-Path $root 'set-idle.sh'); name = 'set-idle.sh' })
foreach ($dir in 'claude-hooks', 'copilot-hooks', 'codex-hooks') {
  $base = Join-Path $root $dir
  if (-not (Test-Path $base)) { throw "Missing folder: $base" }
  Get-ChildItem -Path $base -File -Recurse | ForEach-Object {
    $rel = ($_.FullName.Substring($root.Length).TrimStart('\')) -replace '\\', '/'
    $items.Add(@{ from = $_.FullName; name = $rel })
  }
}
foreach ($i in $items) { if (-not (Test-Path $i.from)) { throw "Missing file: $($i.from)" } }

# the files the two installers refuse to run without
$required = @($(if ($Remote) { 'install-remote.bat', 'install-remote.ps1' } else { 'install-usb-only.bat' })) + @(
  'set-idle.bat',
  'claude-hooks/install.ps1', 'claude-hooks/settings-hooks.json', 'claude-hooks/ai-helper-status-sync.ps1',
  'claude-hooks/ai-helper-usage-sync.ps1', 'claude-hooks/ai-helper-usb.ps1',
  'copilot-hooks/install.ps1', 'copilot-hooks/ai-helper.json',
  'codex-hooks/install.ps1', 'codex-hooks/hooks.template.json')
foreach ($need in $required) {
  if (-not ($items | Where-Object { $_.name -eq $need })) { throw "Not in the package: $need" }
}

$readme = if ($Remote) { @"
AI Helper - hooks for a machine WITHOUT the semaphore (AWS WorkSpace, remote dev box)
Built $(Get-Date -Format 'yyyy-MM-dd HH:mm') on $env:COMPUTERNAME

The semaphore (ESP32-C3 flashed with semaphore-remote-device.yaml) sits on a desk with WiFi and listens to an MQTT
broker; the hooks on this machine publish to the same broker. Full guide: remote\README.md.

1. Extract this zip to any folder.
2. Double-click install-remote.bat. It asks for the broker host, the PUBLISH-ONLY user name and password and the
   topic base, installs the Claude Code and GitHub Copilot hooks, switches them to the mqtt transport and makes a
   test (the light shows Reasoning for 3 seconds, then Idle).
     install-remote.bat claude       only the Claude Code hooks   (also: copilot)
     install-remote.bat uninstall    back to the default transport
   If the light does not react: double-click diagnose-remote.bat; it finds where the chain breaks.
3. Restart Claude Code and Copilot sessions: hooks are read when a session starts.

macOS / Linux: install PowerShell 7 once (macOS: brew install powershell), then in a terminal in this folder run
  ./install-remote.sh      (if it is not executable: sh install-remote.sh)    diagnose: ./diagnose-remote.sh
"@ } else { @"
AI Helper - install for the USB semaphore only (ESP32-C3 on a COM port)
Built $(Get-Date -Format 'yyyy-MM-dd HH:mm') on $env:COMPUTERNAME

1. Extract this zip to any folder. Keep claude-hooks, copilot-hooks and codex-hooks next to install-usb-only.bat.
2. Plug the ESP32-C3 semaphore into a USB port. Windows 10/11 needs no driver for it.
3. Double-click install-usb-only.bat. It installs the Claude Code and GitHub Copilot hooks for your user,
   sets AI_HELPER_TRANSPORT=usb (the hooks use the COM port only, never the WiFi webhook) and pings the
   board to show that it was found.
     install-usb-only.bat claude     only the Claude Code hooks
     install-usb-only.bat copilot    only the Copilot hooks
     install-usb-only.bat codex      only the OpenAI Codex hooks (not in the default; afterwards run /hooks in
                                     Codex and trust the AI Helper hooks)
4. Restart Claude Code and Copilot, and VS Code if you start them from it.

Turning the light off without Home Assistant or the web page:
  - Done goes back to Idle by itself after 10 minutes (the board's "Done Auto Idle" setting, 0 = never).
  - Starting and closing a Claude Code or Copilot session sets Idle.
  - Double-click set-idle.bat (copy it to the Desktop if you like) to set Idle right now, e.g. after you
    interrupted Claude Code with Ctrl+C, which runs no hook and leaves the light on Reasoning.

Needs Windows PowerShell 5.1 (part of Windows 10/11). Hooks you already have are kept: the installer merges its
hooks into your Claude settings.json (and adds its own file next to your Copilot hook files) and only replaces
older copies of its own scripts. It is safe to run again; what it replaces is first copied to %USERPROFILE%\.claude\backups and %USERPROFILE%\.copilot\backups.
To go back to the WiFi webhook: reg delete HKCU\Environment /v AI_HELPER_TRANSPORT /f

macOS / Linux (the semaphore plugged into that computer): install PowerShell 7 once (macOS: brew install powershell),
then in a terminal in this folder run  ./install-usb-only.sh  (not executable? sh install-usb-only.sh). set-idle.sh = set-idle.bat.
To go back to the WiFi webhook: delete ~/.ai-helper/transport
"@ }
$readme = $readme -replace "`r?`n", "`r`n"

# ---- write the zip -------------------------------------------------------------------------------------------
$outDir = Split-Path -Parent $OutFile
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }
if (Test-Path $OutFile) { [IO.File]::Delete($OutFile) }

function Add-Text($zip, [string]$name, [string]$text, [int]$UnixMode = 0) {
  $entry  = $zip.CreateEntry($name, [IO.Compression.CompressionLevel]::Optimal)
  if ($UnixMode) { $entry.ExternalAttributes = ($UnixMode -shl 16) }   # e.g. 0x81ED = -rwxr-xr-x for unzip on macOS/Linux
  $writer = New-Object IO.StreamWriter($entry.Open(), (New-Object System.Text.UTF8Encoding($false)))
  try { $writer.Write($text) } finally { $writer.Dispose() }
}

$zip = [IO.Compression.ZipFile]::Open($OutFile, [IO.Compression.ZipArchiveMode]::Create)
try {
  foreach ($i in $items) {
    $entryName = "$top/$($i.name)"
    if ($i.name -like '*.bat') {                         # cmd needs CRLF, whatever git checked out
      Add-Text $zip $entryName (([IO.File]::ReadAllText($i.from)) -replace "`r?`n", "`r`n")
    } elseif ($i.name -like '*.sh') {                    # sh needs LF and the executable bit (0755), whatever git checked out
      Add-Text $zip $entryName (([IO.File]::ReadAllText($i.from)) -replace "`r?`n", "`n") 0x81ED
    } else {
      [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $i.from, $entryName, [IO.Compression.CompressionLevel]::Optimal)
    }
  }
  Add-Text $zip "$top/README.txt" $readme
} finally { $zip.Dispose() }

# ---- read it back --------------------------------------------------------------------------------------------
$check = [IO.Compression.ZipFile]::OpenRead($OutFile)
try {
  $names = @($check.Entries | ForEach-Object { $_.FullName })
  foreach ($need in ($required + 'README.txt')) {
    if ($names -notcontains "$top/$need") { throw "The zip is missing $need" }
  }
  $names | ForEach-Object { Write-Host "  $_" }
} finally { $check.Dispose() }

$size = [Math]::Round((Get-Item $OutFile).Length / 1KB, 1)
Write-Host ''
Write-Host "Wrote $OutFile ($size KB, $($names.Count) files)"
Write-Host ('Copy it to the other PC, extract it, double-click ' + $(if ($Remote) { 'install-remote.bat.' } else { 'install-usb-only.bat.' }))
