<#
Installs the AI Helper Claude Code hooks at USER level (every repo + the desktop app's Code tab).

  Windows:        powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1           install / update
                  powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1 -Check    report differences only (exit 1 = not in sync)
  macOS / Linux:  pwsh -NoProfile -File install.ps1 [-Check]       (PowerShell 7: macOS 'brew install --cask powershell')

What it does:
  1. copies the scripts + README that sit next to this file to <ClaudeDir>\hooks\ai-helper\
  2. merges the "hooks" block of settings-hooks.json into <ClaudeDir>\settings.json. Hooks whose command runs
     ai-helper-status-sync.ps1 or ai-helper-usage-sync.ps1 (from any folder, with / or \ in the path, so an older
     hand-written copy is replaced too, not doubled) are replaced; every other hook, also one that shares a group
     with ours, and every other setting is kept. A missing settings.json is created from settings-hooks.json.
  3. whatever it changes is first copied to <ClaudeDir>\backups\ai-helper-install-<time>\
Running it again when nothing differs changes nothing. An unreadable settings.json is never touched.
settings-hooks.json is a template: {{POWERSHELL}} and {{HOME}} become the command that runs the scripts on this OS
(Windows: powershell.exe + $env:USERPROFILE, as before; macOS/Linux: the absolute path of pwsh, quoted for the shell, + $HOME:
an agent started from Finder / the Dock has no Homebrew in its PATH, so a bare pwsh would never start).
Works on Windows PowerShell 5.1 (what a fresh Windows has, and what the Windows hook commands run) and on PowerShell 7
on Windows, macOS and Linux. Keep this file ASCII.
#>
param(
  [string]$ClaudeDir = (Join-Path $(if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }) '.claude'),
  [switch]$Check
)

$ErrorActionPreference = 'Stop'
$src          = $PSScriptRoot
$hooksDir     = Join-Path (Join-Path $ClaudeDir 'hooks') 'ai-helper'
$settingsPath = Join-Path $ClaudeDir 'settings.json'
$snippetPath  = Join-Path $src 'settings-hooks.json'
$files        = 'ai-helper-status-sync.ps1', 'ai-helper-usage-sync.ps1', 'ai-helper-usb.ps1', 'README.md'
$ownedScript  = 'ai-helper-(status|usage)-sync\.ps1'     # a hook running one of our scripts is ours, wherever it lives
$backupDir    = Join-Path (Join-Path $ClaudeDir 'backups') ('ai-helper-install-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
$utf8NoBom    = New-Object System.Text.UTF8Encoding($false)
$todo         = New-Object System.Collections.Generic.List[string]

function Read-Text([string]$path) { ([IO.File]::ReadAllText($path)) -replace "`r`n", "`n" }

# The hook command line of this OS. Windows keeps powershell.exe (5.1 is always there); elsewhere PowerShell 7 is pwsh,
# by its ABSOLUTE path: an agent started from Finder / the Dock / a desktop launcher does not get the shell's PATH
# (Homebrew's /opt/homebrew/bin is not in it), so a bare pwsh would install fine and then no hook would ever start.
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows

# macOS / Linux: where PowerShell 7 is. The PATH entry (a stable symlink) wins over the real, possibly versioned file
# (snap and Homebrew move that on every upgrade); then the usual install places; last, the pwsh running this installer.
function Get-PwshPath {
  $cmd = Get-Command pwsh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($cmd -and ([string]$cmd.Source).StartsWith('/')) { return [string]$cmd.Source }
  foreach ($c in '/opt/homebrew/bin/pwsh', '/usr/local/bin/pwsh', '/usr/local/microsoft/powershell/7/pwsh', '/usr/bin/pwsh', '/snap/bin/pwsh') {
    if (Test-Path -LiteralPath $c) { return $c }
  }
  return (Get-Process -Id $PID).Path
}
# one word for a POSIX shell (sh, bash, zsh): single quotes, an embedded ' becomes '\''
function ConvertTo-ShellWord([string]$s) { return "'" + $s.Replace("'", "'\''") + "'" }
# text that goes inside a JSON string
function ConvertTo-JsonText([string]$s) { return $s.Replace('\', '\\').Replace('"', '\"') }

function Get-SnippetText {
  $text = Get-Content -Raw -Encoding UTF8 $snippetPath
  if ($onWindows) { $ps = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -Command'; $home_ = '$env:USERPROFILE' }
  else { $ps = (ConvertTo-ShellWord (Get-PwshPath)) + ' -NoProfile -Command'; $home_ = '$HOME' }
  return $text.Replace('{{POWERSHELL}}', (ConvertTo-JsonText $ps)).Replace('{{HOME}}', $home_)
}

function Backup([string]$path, [string]$relative) {
  if (-not (Test-Path $path)) { return }
  $to = Join-Path $backupDir $relative
  New-Item -ItemType Directory -Force -Path (Split-Path $to) | Out-Null
  Copy-Item $path $to -Force
}

function Test-OwnedHook($hook) { return ([string]$hook.command -match $ownedScript) }

function Test-Owned($group) {
  foreach ($h in @($group.hooks)) { if (Test-OwnedHook $h) { return $true } }
  return $false
}

# Windows PowerShell 5.1 writes ' & < > as ' & < >: valid JSON but unreadable. Undo that.
function ConvertTo-ReadableJson($object) {
  $json = $object | ConvertTo-Json -Depth 20
  $json = [regex]::Replace($json, '(?<!\\)\\u0027', "'")
  $json = [regex]::Replace($json, '(?<!\\)\\u0026', '&')
  $json = [regex]::Replace($json, '(?<!\\)\\u003c', '<')
  [regex]::Replace($json, '(?<!\\)\\u003e', '>')
}

# ---- 1. scripts + README -------------------------------------------------------------------------------------
$copy = @()
foreach ($f in $files) {
  $from = Join-Path $src $f
  $to   = Join-Path $hooksDir $f
  if (-not (Test-Path $from)) { throw "Missing next to install.ps1: $f" }
  if (-not (Test-Path $to)) { $todo.Add("add     hooks/ai-helper/$f"); $copy += $f }
  elseif ((Read-Text $from).TrimEnd() -cne (Read-Text $to).TrimEnd()) { $todo.Add("update  hooks/ai-helper/$f"); $copy += $f }
}

# ---- 2. settings.json ----------------------------------------------------------------------------------------
$snippetText = Get-SnippetText
$snippet = $snippetText | ConvertFrom-Json
if (-not $snippet.hooks) { throw "settings-hooks.json has no ""hooks"" block" }

$createSettings = -not (Test-Path $settingsPath)
$settingsText   = $null
if ($createSettings) {
  $settingsText = $snippetText
  $todo.Add('add     settings.json (new file, hooks only)')
} else {
  try { $current = (Get-Content -Raw -Encoding UTF8 $settingsPath) | ConvertFrom-Json }
  catch { throw "$settingsPath is not valid JSON, not touching it: $($_.Exception.Message)" }
  if ($null -eq $current) { $current = New-Object psobject }

  $before = $current | ConvertTo-Json -Depth 20 -Compress
  $merged = $before | ConvertFrom-Json                       # private copy to edit
  if (-not $merged.PSObject.Properties['hooks'] -or $null -eq $merged.hooks) {
    $merged | Add-Member -Force -NotePropertyName hooks -NotePropertyValue (New-Object psobject)
  }

  # replace our hooks (an event keeps its position), keep everything that is not ours: a group that holds only our
  # hooks goes, in a group that also holds someone else's hook only ours is taken out
  foreach ($name in @($merged.hooks.PSObject.Properties | ForEach-Object { $_.Name })) {
    $kept = @()
    foreach ($g in @($merged.hooks.$name)) {
      if (-not (Test-Owned $g)) { $kept += $g; continue }
      $rest = @(@($g.hooks) | Where-Object { -not (Test-OwnedHook $_) })
      if ($rest.Count -gt 0) { $g.hooks = [object[]]$rest; $kept += $g }
    }
    if ($snippet.hooks.PSObject.Properties[$name]) { $merged.hooks.$name = [object[]]($kept + @($snippet.hooks.$name)) }
    elseif ($kept.Count -eq 0) { $merged.hooks.PSObject.Properties.Remove($name) }
    else { $merged.hooks.$name = [object[]]$kept }
  }
  foreach ($p in $snippet.hooks.PSObject.Properties) {
    if (-not $merged.hooks.PSObject.Properties[$p.Name]) {
      Add-Member -InputObject $merged.hooks -NotePropertyName $p.Name -NotePropertyValue ([object[]]@($p.Value))
    }
  }

  if (($merged | ConvertTo-Json -Depth 20 -Compress) -cne $before) {
    $todo.Add('update  settings.json (hooks block)')
    $settingsText = ConvertTo-ReadableJson $merged
  }
}

# ---- report / apply ------------------------------------------------------------------------------------------
if ($todo.Count -eq 0) { Write-Host "Already in sync: $ClaudeDir"; exit 0 }
if ($Check) { $todo | ForEach-Object { Write-Host "differs: $_" }; exit 1 }

foreach ($f in $copy) { Backup (Join-Path $hooksDir $f) (Join-Path (Join-Path 'hooks' 'ai-helper') $f) }
if ($settingsText) { Backup $settingsPath 'settings.json' }

New-Item -ItemType Directory -Force -Path $hooksDir | Out-Null
foreach ($f in $copy) { Copy-Item (Join-Path $src $f) (Join-Path $hooksDir $f) -Force }

if ($settingsText) {
  New-Item -ItemType Directory -Force -Path $ClaudeDir | Out-Null
  [IO.File]::WriteAllText($settingsPath, $settingsText, $utf8NoBom)
  # read it back: every event of the snippet must now have one of our groups, otherwise put the old file back
  $ok = $true
  try {
    $written = (Get-Content -Raw -Encoding UTF8 $settingsPath) | ConvertFrom-Json
    foreach ($p in $snippet.hooks.PSObject.Properties) {
      $mine = @(@($written.hooks.($p.Name)) | Where-Object { $_ -and (Test-Owned $_) })
      if ($mine.Count -ne @($p.Value).Count) { $ok = $false }
    }
  } catch { $ok = $false }
  if (-not $ok) {
    $old = Join-Path $backupDir 'settings.json'
    if (Test-Path $old) { Copy-Item $old $settingsPath -Force }
    throw 'settings.json did not read back correctly; the previous file was restored.'
  }
}

$todo | ForEach-Object { Write-Host "done: $_" }
if (Test-Path $backupDir) { Write-Host "previous versions: $backupDir" }
Write-Host 'Restart Claude Code sessions: hooks are read when a session starts.'
exit 0
