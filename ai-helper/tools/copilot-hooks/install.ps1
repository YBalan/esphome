<#
Installs the AI Helper GitHub Copilot hooks at USER level (Copilot CLI + the Copilot desktop app).

  Windows:        powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1           install / update
                  powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1 -Check    report differences only (exit 1 = not in sync)
  macOS / Linux:  pwsh -NoProfile -File install.ps1 [-Check]       (PowerShell 7: macOS 'brew install --cask powershell')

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
Works on Windows PowerShell 5.1 (what a fresh Windows has) and on PowerShell 7 (Windows, macOS, Linux). The hook definition has a
"powershell" command for Windows and a "bash" command (the absolute path of pwsh) for macOS/Linux. Keep this file ASCII.
#>
param(
  [string]$CopilotDir = $(if ($env:COPILOT_HOME) { $env:COPILOT_HOME } else { Join-Path $(if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }) '.copilot' }),
  [switch]$Check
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
