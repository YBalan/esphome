<#
Installs the AI Helper GitHub Copilot hooks at USER level (Copilot CLI + the Copilot desktop app).

  Windows:        powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1           install / update
                  powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1 -Check    report differences only (exit 1 = not in sync)
  macOS / Linux:  pwsh -NoProfile -File install.ps1 [-Check]       (PowerShell 7: macOS 'brew install --cask powershell')
  Uninstall:      install.ps1 -Uninstall [-Check]     take the AI Helper out again (see "Uninstall" below); tools/uninstall.ps1 does it for every agent

What it does:
  1. writes ai-helper.json to <CopilotDir>\hooks\ai-helper.json (Copilot loads every *.json in that directory). The {{PWSH}}
     placeholder of its "bash" commands becomes the absolute path of PowerShell 7, quoted for the shell (macOS/Linux): an
     agent started from Finder / the Dock has no Homebrew in its PATH, so a bare pwsh would never start
  2. copies ai-helper-status-sync.ps1 and ai-helper-usb.ps1 from ..\claude-hooks\ (the shared scripts) and this folder's README
     to <CopilotDir>\hooks\ai-helper\ (a subdirectory; only top-level *.json files are read as hook configs)
  3. whatever it changes is first copied to <CopilotDir>\backups\ai-helper-install-<time>\
<CopilotDir> is $env:COPILOT_HOME when set, otherwise ~\.copilot (where Copilot looks for user-level hooks).
Running it again when nothing differs changes nothing. The usage-sync script is NOT installed: it reports the
Claude plan and does nothing in a Copilot session anyway.
Uninstall (-Uninstall): removes ONLY what the install added: the three files in <CopilotDir>\hooks\ai-helper\ (any other file
  you put there stays, and so does the folder) and the entries of <CopilotDir>\hooks\ai-helper.json whose powershell / bash
  command runs ai-helper-status-sync.ps1. The file goes when nothing else is in it; when someone added a hook of their own to
  it, that hook is kept and the file is rewritten without ours. Every other *.json file in hooks\ is never touched. The files are
  first copied to <CopilotDir>\backups\ai-helper-uninstall-<time>\, and a rewritten file is read back and compared (the old file
  is put back on a difference). An unreadable ai-helper.json stops it before anything is changed. With -Check it only lists what
  it would remove: exit 0 = nothing of ours is installed, exit 3 = there is something to remove. Safe to run again.
Works on Windows PowerShell 5.1 (what a fresh Windows has) and on PowerShell 7 (Windows, macOS, Linux). The hook definition has a
"powershell" command for Windows and a "bash" command (the absolute path of pwsh) for macOS/Linux. Keep this file ASCII.
#>
param(
  [string]$CopilotDir = $(if ($env:COPILOT_HOME) { $env:COPILOT_HOME } else { Join-Path $(if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }) '.copilot' }),
  [switch]$Check,
  [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$src         = $PSScriptRoot
$claudeHooks = Join-Path (Split-Path -Parent $src) 'claude-hooks'
$hooksDir    = Join-Path $CopilotDir 'hooks'
$scriptDir   = Join-Path $hooksDir 'ai-helper'
$backupDir   = Join-Path (Join-Path $CopilotDir 'backups') ('ai-helper-install-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
$todo        = New-Object System.Collections.Generic.List[string]
$utf8NoBom   = New-Object System.Text.UTF8Encoding($false)

function Read-Text([string]$path) { ([IO.File]::ReadAllText($path)) -replace "`r`n", "`n" }

# The "bash" commands (macOS / Linux) start PowerShell 7 by its ABSOLUTE path, which the installer puts in for {{PWSH}}: an
# agent started from Finder / the Dock / a desktop launcher does not get the shell's PATH (Homebrew's /opt/homebrew/bin is not
# in it), so a bare pwsh would install fine and then no hook would ever start. Windows runs the "powershell" commands
# and never the bash ones, so there {{PWSH}} stays a plain pwsh.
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

# ---- uninstall: take out what this installer put in, nothing else -----------------------------------------------
if ($Uninstall) {
  $backupDir = Join-Path (Join-Path $CopilotDir 'backups') ('ai-helper-uninstall-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
  $ownedScript = 'ai-helper-(status|usage)-sync\.ps1'        # a hook running one of our scripts is ours, wherever it lives
  $definitionPath = Join-Path $hooksDir 'ai-helper.json'
  $files = 'ai-helper-status-sync.ps1', 'ai-helper-usb.ps1', 'README.md'        # what the install copies to hooks/ai-helper
  function Test-OwnedEntry($h) { return ([string]$h.powershell -match $ownedScript) -or ([string]$h.bash -match $ownedScript) -or ([string]$h.command -match $ownedScript) }
  function Remove-EmptyDir([string]$dir) {
    if ((Test-Path -LiteralPath $dir) -and @(Get-ChildItem -LiteralPath $dir -Force).Count -eq 0) { Remove-Item -LiteralPath $dir -Force }
  }
  # Windows PowerShell 5.1 writes ' & < > as \u0027 \u0026 \u003c \u003e: valid JSON but unreadable. Undo that.
  function ConvertTo-ReadableJson($object) {
    $json = $object | ConvertTo-Json -Depth 20
    $json = [regex]::Replace($json, '(?<!\\)\\u0027', "'")
    $json = [regex]::Replace($json, '(?<!\\)\\u0026', '&')
    $json = [regex]::Replace($json, '(?<!\\)\\u003c', '<')
    [regex]::Replace($json, '(?<!\\)\\u003e', '>')
  }

  # plan first: nothing is changed until everything that has to be read has been read
  $present = @($files | Where-Object { Test-Path -LiteralPath (Join-Path $scriptDir $_) })
  $merged = $null; $newDefinition = $null; $deleteDefinition = $false; $removed = 0; $foreign = 0
  if (Test-Path -LiteralPath $definitionPath) {
    try { $current = (Get-Content -Raw -Encoding UTF8 $definitionPath) | ConvertFrom-Json }
    catch { throw "$definitionPath is not valid JSON, not touching it (nothing was changed): $($_.Exception.Message)" }
    if ($null -ne $current -and $current.PSObject.Properties['hooks'] -and $null -ne $current.hooks) {
      $merged = ($current | ConvertTo-Json -Depth 20 -Compress) | ConvertFrom-Json          # private copy to edit
      foreach ($name in @($merged.hooks.PSObject.Properties | ForEach-Object { $_.Name })) {
        $all = @(@($merged.hooks.$name) | Where-Object { $_ })
        $kept = @($all | Where-Object { -not (Test-OwnedEntry $_) })
        $removed += $all.Count - $kept.Count
        $foreign += $kept.Count
        if ($kept.Count -eq 0) { $merged.hooks.PSObject.Properties.Remove($name) } else { $merged.hooks.$name = [object[]]$kept }
      }
      if ($removed -gt 0) {
        if (@($merged.hooks.PSObject.Properties).Count -eq 0) { $deleteDefinition = $true } else { $newDefinition = ConvertTo-ReadableJson $merged }
      }
    }
  }

  $todo = New-Object System.Collections.Generic.List[string]
  if ($deleteDefinition) { $todo.Add("remove  hooks/ai-helper.json ($removed hook(s), nothing else was in it)") }
  elseif ($removed -gt 0) { $todo.Add("remove  $removed hook(s) of the AI Helper from hooks/ai-helper.json (kept: $foreign hook(s) of other tools)") }
  foreach ($f in $present) { $todo.Add("remove  hooks/ai-helper/$f") }
  if ($todo.Count -eq 0) { Write-Host "Nothing of the AI Helper in $CopilotDir"; exit 0 }
  if ($Check) { $todo | ForEach-Object { Write-Host "would:   $_" }; exit 3 }

  # the hook definition first (and checked): when it fails the scripts are still there and the old hooks keep working
  if ($newDefinition -or $deleteDefinition) {
    $backup = Join-Path $backupDir 'hooks/ai-helper.json'
    New-Item -ItemType Directory -Force -Path (Split-Path $backup) | Out-Null
    Copy-Item $definitionPath $backup -Force
  }
  foreach ($f in $present) {
    $backup = Join-Path $backupDir "hooks/ai-helper/$f"
    New-Item -ItemType Directory -Force -Path (Split-Path $backup) | Out-Null
    Copy-Item (Join-Path $scriptDir $f) $backup -Force
  }
  if ($newDefinition) {
    [IO.File]::WriteAllText($definitionPath, $newDefinition, $utf8NoBom)
    $ok = $true
    try {
      $written = (Get-Content -Raw -Encoding UTF8 $definitionPath) | ConvertFrom-Json
      if (($written | ConvertTo-Json -Depth 20 -Compress) -cne ($merged | ConvertTo-Json -Depth 20 -Compress)) { $ok = $false }
      foreach ($p in $written.hooks.PSObject.Properties) { foreach ($h in @($p.Value)) { if ($h -and (Test-OwnedEntry $h)) { $ok = $false } } }
    } catch { $ok = $false }
    if (-not $ok) {
      Copy-Item (Join-Path $backupDir 'hooks/ai-helper.json') $definitionPath -Force
      throw 'hooks/ai-helper.json did not read back as expected; the previous file was restored and nothing was removed.'
    }
  } elseif ($deleteDefinition) {
    Remove-Item -LiteralPath $definitionPath -Force
  }
  foreach ($f in $present) { Remove-Item -LiteralPath (Join-Path $scriptDir $f) -Force }
  Remove-EmptyDir $scriptDir
  Remove-EmptyDir $hooksDir

  $todo | ForEach-Object { Write-Host "done: $_" }
  if (Test-Path -LiteralPath $scriptDir) { Write-Host "kept: $scriptDir (it holds files that are not the AI Helper's)" }
  if (Test-Path -LiteralPath $backupDir) { Write-Host "previous versions: $backupDir" }
  Write-Host 'Restart Copilot sessions: hooks are read when a session starts.'
  exit 0
}

# never install a hook definition that does not parse (or that still has a placeholder in it)
$definition = Join-Path $src 'ai-helper.json'
$pwshWord = if ($onWindows) { 'pwsh' } else { ConvertTo-ShellWord (Get-PwshPath) }
$definitionText = (Get-Content -Raw -Encoding UTF8 $definition).Replace('{{PWSH}}', (ConvertTo-JsonText $pwshWord))
if ($definitionText.Contains('{{')) { throw 'ai-helper.json has a placeholder other than {{PWSH}}' }
$parsed = $definitionText | ConvertFrom-Json
if ($parsed.version -ne 1 -or -not $parsed.hooks) { throw 'ai-helper.json must have version 1 and a "hooks" block' }

$map = @(
  @{ from = $definition; text = $definitionText;                   to = (Join-Path $hooksDir 'ai-helper.json');             rel = 'hooks/ai-helper.json' },
  @{ from = (Join-Path $claudeHooks 'ai-helper-status-sync.ps1');  to = (Join-Path $scriptDir 'ai-helper-status-sync.ps1'); rel = 'hooks/ai-helper/ai-helper-status-sync.ps1' },
  @{ from = (Join-Path $claudeHooks 'ai-helper-usb.ps1');          to = (Join-Path $scriptDir 'ai-helper-usb.ps1');         rel = 'hooks/ai-helper/ai-helper-usb.ps1' },
  @{ from = (Join-Path $src 'README.md');                         to = (Join-Path $scriptDir 'README.md');                 rel = 'hooks/ai-helper/README.md' }
)

$changes = @()
foreach ($m in $map) {
  if (-not (Test-Path $m.from)) { throw "Missing source file: $($m.from)" }
  $want = if ($m.text) { $m.text -replace "`r`n", "`n" } else { Read-Text $m.from }    # the definition: as rendered for this OS
  if (-not (Test-Path $m.to)) { $todo.Add("add     $($m.rel)"); $changes += , $m }
  elseif ($want.TrimEnd() -cne (Read-Text $m.to).TrimEnd()) { $todo.Add("update  $($m.rel)"); $changes += , $m }
}

if ($todo.Count -eq 0) { Write-Host "Already in sync: $CopilotDir"; exit 0 }
if ($Check) { $todo | ForEach-Object { Write-Host "differs: $_" }; exit 1 }

foreach ($m in $changes) {
  if (Test-Path $m.to) {
    $backup = Join-Path $backupDir $m.rel
    New-Item -ItemType Directory -Force -Path (Split-Path $backup) | Out-Null
    Copy-Item $m.to $backup -Force
  }
  New-Item -ItemType Directory -Force -Path (Split-Path $m.to) | Out-Null
  if ($m.text) { [IO.File]::WriteAllText($m.to, $m.text, $utf8NoBom) } else { Copy-Item $m.from $m.to -Force }
}

$todo | ForEach-Object { Write-Host "done: $_" }
if (Test-Path $backupDir) { Write-Host "previous versions: $backupDir" }
Write-Host 'Restart Copilot sessions: hooks are read when a session starts.'
exit 0
