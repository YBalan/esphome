<#
Builds the zip that installs the AI Helper hooks on another PC that only uses the USB semaphore (ESP32-C3 on a
COM port): ai-helper\dist\ai-helper-usb-only.zip. VS Code task: "AI Helper: zip USB-only installer".

  powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\tools\make-usb-installer-zip.ps1 [-OutFile <path.zip>]

The zip has one folder, ai-helper-usb-only\, with install-usb-only.bat, set-idle.bat, claude-hooks\ (everything in the folder:
the scripts, settings-hooks.json, install.ps1, README), copilot-hooks\, codex-hooks\ and a short README.txt. On the other PC:
extract it anywhere and double-click install-usb-only.bat. Nothing else is needed (no git, no VS Code, no ESPHome).
Entries use forward slashes and the .bat gets Windows line endings whatever the working tree has.
Works on Windows PowerShell 5.1. Keep this file ASCII.
#>
param(
  [string]$OutFile
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$root = Split-Path -Parent $PSScriptRoot                 # ...\ai-helper
if (-not $OutFile) { $OutFile = Join-Path $root 'dist\ai-helper-usb-only.zip' }
$top  = 'ai-helper-usb-only'

# ---- what goes in --------------------------------------------------------------------------------------------
$items = New-Object System.Collections.Generic.List[object]
$items.Add(@{ from = (Join-Path $root 'install-usb-only.bat'); name = 'install-usb-only.bat' })
$items.Add(@{ from = (Join-Path $root 'set-idle.bat'); name = 'set-idle.bat' })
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
$required = 'install-usb-only.bat', 'set-idle.bat',
  'claude-hooks/install.ps1', 'claude-hooks/settings-hooks.json', 'claude-hooks/ai-helper-status-sync.ps1',
  'claude-hooks/ai-helper-usage-sync.ps1', 'claude-hooks/ai-helper-usb.ps1',
  'copilot-hooks/install.ps1', 'copilot-hooks/ai-helper.json',
  'codex-hooks/install.ps1', 'codex-hooks/hooks.template.json'
foreach ($need in $required) {
  if (-not ($items | Where-Object { $_.name -eq $need })) { throw "Not in the package: $need" }
}

$readme = @"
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
"@
$readme = $readme -replace "`r?`n", "`r`n"

# ---- write the zip -------------------------------------------------------------------------------------------
$outDir = Split-Path -Parent $OutFile
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }
if (Test-Path $OutFile) { [IO.File]::Delete($OutFile) }

function Add-Text($zip, [string]$name, [string]$text) {
  $entry  = $zip.CreateEntry($name, [IO.Compression.CompressionLevel]::Optimal)
  $writer = New-Object IO.StreamWriter($entry.Open(), (New-Object System.Text.UTF8Encoding($false)))
  try { $writer.Write($text) } finally { $writer.Dispose() }
}

$zip = [IO.Compression.ZipFile]::Open($OutFile, [IO.Compression.ZipArchiveMode]::Create)
try {
  foreach ($i in $items) {
    $entryName = "$top/$($i.name)"
    if ($i.name -like '*.bat') {                         # cmd needs CRLF, whatever git checked out
      Add-Text $zip $entryName (([IO.File]::ReadAllText($i.from)) -replace "`r?`n", "`r`n")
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
Write-Host 'Copy it to the other PC, extract it, double-click install-usb-only.bat.'
