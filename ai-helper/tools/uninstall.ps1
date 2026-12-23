#!/usr/bin/env pwsh
<#
Takes the AI Helper hooks out of this computer again (for your user): the hooks of the coding agents, the transport setting,
the MQTT settings, the address of the WiFi semaphore, the hook logs and the Claude desktop watcher. It removes ONLY what install-usb / install-mqtt /
install-webhook / the agent installers added; hooks and
settings of other tools stay, also in the same files.

  Windows:        uninstall.bat   (in the zip; or: powershell -NoProfile -ExecutionPolicy Bypass -File uninstall.ps1)
  macOS / Linux:  uninstall.command (macOS zip), or: pwsh -NoProfile -File uninstall.ps1      (PowerShell 7)

  uninstall.ps1                        every agent (claude, copilot, codex), asks first
  uninstall.ps1 claude                 only the Claude Code hooks (Devin reads the same ~/.claude hooks); also copilot, codex, a list
  uninstall.ps1 -Check                 list what would be removed, change nothing (exit 0 = nothing of ours is installed, 3 = there is something)
  uninstall.ps1 -Yes                   do not ask (needed when there is no console to ask on)
  uninstall.ps1 -KeepSettings          keep the transport setting, the MQTT settings and the semaphore's address (e.g. to install again without retyping them)

What it does, per agent (the agent's install.ps1 -Uninstall; see there): removes the scripts the install copied and the hooks
whose command runs ai-helper-status-sync.ps1 / ai-helper-usage-sync.ps1. Every other hook (also one in the same group), every other
event and every other setting stays; an emptied group / event / file goes. What it changes is first copied to
<agent folder>\backups\ai-helper-uninstall-<time>\ (~\.claude, ~\.copilot, ~\.codex), so it can be put back by hand.
Then the settings the agents share, but only when no other agent of ours is left installed (uninstalling just "claude" while
Copilot still has its hooks keeps them, because those hooks use them):
  - the transport setting, only when it is what the installers set (usb or mqtt; http or both when install-webhook wrote
    ~/.ai-helper/webhook): AI_HELPER_TRANSPORT of your user (Windows) and ~/.ai-helper/transport. A value you chose yourself
    (http or both without that file, auto) is left alone.
  - ~/.ai-helper/webhook (the address of the WiFi semaphore, from install-webhook)
  - ~/.ai-helper/mqtt.json (the broker address, user name and password) and the hook log and caches (%TEMP%\ai-helper-status-hooks on
    Windows, ~/.ai-helper/state elsewhere); ~/.ai-helper itself when it is empty afterwards. Not backed up: it holds a password.
It never touches AI_HELPER_USB_SERIAL / AI_HELPER_MQTT_CONFIG / AI_HELPER_WEBHOOK_HOST (yours), the unzipped package, or the agents' own settings.
Restart your agents afterwards: they read hooks when a session starts. Safe to run again.
Exit codes: 0 done (or nothing to do), 1 something failed (the message says what; nothing is half removed: each file is changed
only after the next one was read), 2 no console to ask on and no -Yes, 3 -Check found something to remove.
-NoTransportEnv: do not touch the AI_HELPER_TRANSPORT user variable. -TransportVariable: another variable name (for tests).
Runs on Windows PowerShell 5.1 and PowerShell 7 (Windows, macOS, Linux). Keep this file ASCII.
#>
param(
  [Parameter(Position = 0)][string[]]$Agents = @('all'),
  [switch]$Check,
  [switch]$Yes,
  [switch]$KeepSettings,
  [switch]$NoTransportEnv,
  [string]$TransportVariable = 'AI_HELPER_TRANSPORT'
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows
$homeDir = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
$dataDir = Join-Path $homeDir '.ai-helper'
$known = @('claude', 'copilot', 'codex')
# the PowerShell that runs the agent installers: Windows PowerShell 5.1 on Windows (as the hooks do), else this pwsh
$psHost = if ($onWindows) { 'powershell.exe' } else { (Get-Process -Id $PID).Path }
$psArgs = if ($onWindows) { @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File') } else { @('-NoProfile', '-File') }
$ownedScript = 'ai-helper-(status|usage)-sync\.ps1'

$Agents = @($Agents | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
if ($Agents.Count -eq 0 -or $Agents -contains 'all') { $Agents = $known }
foreach ($a in $Agents) { if ($a -notin $known) { throw "Unknown agent '$a'. Use: uninstall.ps1 [claude|copilot|codex]  (or none for all)" } }

# where each agent keeps its hooks (the same rules as its installer) and the file that holds its hook definitions
function Get-AgentDir([string]$agent) {
  if ($agent -eq 'claude') { return (Join-Path $homeDir '.claude') }
  if ($agent -eq 'copilot') { if ($env:COPILOT_HOME) { return $env:COPILOT_HOME } else { return (Join-Path $homeDir '.copilot') } }
  if ($env:CODEX_HOME) { return $env:CODEX_HOME } else { return (Join-Path $homeDir '.codex') }
}
function Get-AgentConfig([string]$agent) {
  $d = Get-AgentDir $agent
  if ($agent -eq 'claude') { return (Join-Path $d 'settings.json') }
  if ($agent -eq 'copilot') { return (Join-Path (Join-Path $d 'hooks') 'ai-helper.json') }
  return (Join-Path $d 'hooks.json')
}
# is there anything of ours for this agent: its scripts, or a hook in its config that runs them
function Test-AgentInstalled([string]$agent) {
  $d = Get-AgentDir $agent
  if (Test-Path -LiteralPath (Join-Path (Join-Path (Join-Path $d 'hooks') 'ai-helper') 'ai-helper-status-sync.ps1')) { return $true }
  $cfg = Get-AgentConfig $agent
  if (Test-Path -LiteralPath $cfg) { try { return ([IO.File]::ReadAllText($cfg) -match $ownedScript) } catch { return $false } }
  return $false
}

Write-Host ('AI Helper uninstall for ' + $(if ($onWindows) { $env:USERNAME } else { [Environment]::UserName }) + ' (' + ($Agents -join ', ') + ')' + $(if ($Check) { ' - check only, nothing is changed' } else { '' }))

if (-not $Check -and -not $Yes) {
  if ([Console]::IsInputRedirected) {
    Write-Host 'There is no console to ask on. Run it again with -Yes to remove without asking (or -Check to see what it would do).'
    exit 2
  }
  Write-Host ''
  Write-Host 'This removes the AI Helper hooks and settings. Hooks and settings of other tools are kept; what is changed is backed up first.'
  $answer = Read-Host "Remove the AI Helper hooks of $($Agents -join ', ')? [y/N]"
  if ($answer -notmatch '^\s*(y|yes)\s*$') { Write-Host 'Nothing was changed.'; exit 0 }
}

$script:wouldRemove = $false
function Write-Change([string]$text) {
  if ($Check) { Write-Host "would:   $text"; $script:wouldRemove = $true } else { Write-Host "done: $text" }
}

$failed = $false

# ---- 0. the Claude desktop window watcher (install-desktop-watcher): it sends through the Claude hook script, so it goes with it
$watcher = Join-Path $here 'install-desktop-watcher.ps1'
if (($Agents -contains 'claude') -and (Test-Path -LiteralPath $watcher)) {
  Write-Host ''
  Write-Host '=== Claude desktop watcher'
  $extra = @('-Uninstall')
  if ($Check) { $extra += '-Check' }
  & $psHost @psArgs $watcher @extra
  if ($Check -and $LASTEXITCODE -eq 3) { $script:wouldRemove = $true }
  elseif ($LASTEXITCODE -ne 0) { Write-Host 'The desktop watcher could not be removed, see above.'; exit 1 }
}

$devinWatcher = Join-Path $here 'uninstall-devin-watcher.ps1'
if (($Agents -contains 'claude') -and (Test-Path -LiteralPath $devinWatcher)) {
  Write-Host ''
  Write-Host '=== Devin desktop watcher'
  $extra = @()
  if ($Check) { $extra += '-Check' }
  & $psHost @psArgs $devinWatcher @extra
  if ($Check -and $LASTEXITCODE -eq 3) { $script:wouldRemove = $true }
  elseif ($LASTEXITCODE -ne 0) { Write-Host 'The Devin watcher could not be removed, see above.'; exit 1 }
}

# ---- 1. the agents --------------------------------------------------------------------------------------------------
foreach ($a in $Agents) {
  Write-Host ''
  Write-Host "=== $a hooks"
  $installer = Join-Path (Join-Path $here "$a-hooks") 'install.ps1'
  if (-not (Test-Path -LiteralPath $installer)) { Write-Host "$a-hooks/install.ps1 is not next to this script. Keep the whole folder together."; $failed = $true; break }
  $extra = @('-Uninstall')                 # built as an array on purpose: an "if" that returns a one-element array hands back a bare string
  if ($Check) { $extra += '-Check' }
  & $psHost @psArgs $installer @extra
  $rc = $LASTEXITCODE
  if ($Check -and $rc -eq 3) { $script:wouldRemove = $true }
  elseif ($rc -ne 0) { $failed = $true; break }
}
if ($failed) {
  Write-Host ''
  Write-Host 'Something failed, see the messages above. The transport setting and the MQTT settings were left as they are.'
  exit 1
}

# ---- 2. what the agents share, when no other agent of ours is left ------------------------------------------------------
Write-Host ''
Write-Host '=== settings and logs'
$remaining = @($known | Where-Object { $_ -notin $Agents -and (Test-AgentInstalled $_) })
if ($remaining.Count -gt 0) {
  Write-Host ('kept: the transport setting, the MQTT settings, the semaphore address and the logs: the hooks of ' + ($remaining -join ', ') + ' still use them (uninstall them too to remove these).')
} elseif ($KeepSettings) {
  Write-Host 'kept: the transport setting, the MQTT settings and the semaphore address (-KeepSettings).'
} else {
  # the transport, only the values the installers set: usb or mqtt, and http or both when install-webhook wrote the semaphore's
  # address (that file proves it ran). Anything else was chosen by the user.
  $webhookFile = Join-Path $dataDir 'webhook'
  $webhookInstalled = Test-Path -LiteralPath $webhookFile
  function Test-OurTransport([string]$value) {
    $v = $value.Trim().ToLowerInvariant()
    return (($v -in @('usb', 'mqtt')) -or ($webhookInstalled -and ($v -in @('http', 'both'))))
  }

  if ($onWindows -and -not $NoTransportEnv) {
    $v = [string][Environment]::GetEnvironmentVariable($TransportVariable, 'User')
    if ($v.Trim()) {
      if (Test-OurTransport $v) {
        Write-Change "remove $TransportVariable=$($v.Trim()) (variable of your user)"
        if (-not $Check) { [Environment]::SetEnvironmentVariable($TransportVariable, $null, 'User') }
      } else { Write-Host "kept: $TransportVariable=$($v.Trim()) is your own choice, not the installers'." }
    }
  }
  $transportFile = Join-Path $dataDir 'transport'
  if (Test-Path -LiteralPath $transportFile) {
    $line = [string](Get-Content -LiteralPath $transportFile -TotalCount 1)
    if (Test-OurTransport $line) {
      Write-Change "remove $transportFile ($($line.Trim()))"
      if (-not $Check) { Remove-Item -LiteralPath $transportFile -Force }
    } else { Write-Host "kept: $transportFile says '$($line.Trim())': your own choice, not the installers'." }
  }

  if ($webhookInstalled) {
    $address = [string](Get-Content -LiteralPath $webhookFile -TotalCount 1)
    Write-Change "remove $webhookFile (the address of the WiFi semaphore, $($address.Trim()), from install-webhook)"
    if (-not $Check) { Remove-Item -LiteralPath $webhookFile -Force }
  }

  $mqttFile = Join-Path $dataDir 'mqtt.json'
  if (Test-Path -LiteralPath $mqttFile) {
    Write-Change "remove $mqttFile (the broker address and login of install-mqtt)"
    if (-not $Check) { Remove-Item -LiteralPath $mqttFile -Force }
  }

  # the hook log and caches: %TEMP%\ai-helper-status-hooks (an agent may have its own temp folder, e.g. Devin Desktop's ...\Temp\1)
  $stateDirs = New-Object System.Collections.Generic.List[string]
  if ($onWindows) {
    $roots = @($env:TEMP, [IO.Path]::GetTempPath())
    if ($env:LOCALAPPDATA) { $roots += (Join-Path $env:LOCALAPPDATA 'Temp'); $roots += (Join-Path (Join-Path $env:LOCALAPPDATA 'Temp') '1') }
    $seen = @{}
    foreach ($r in $roots) {
      if (-not $r) { continue }
      $d = Join-Path $r 'ai-helper-status-hooks'
      $key = $d.TrimEnd('\', '/').ToLowerInvariant()
      if (-not $seen.ContainsKey($key)) { $seen[$key] = $true; $stateDirs.Add($d) }
    }
  } else { $stateDirs.Add((Join-Path $dataDir 'state')) }
  foreach ($d in $stateDirs) {
    if (Test-Path -LiteralPath $d) {
      Write-Change "remove $d (hook log and caches)"
      if (-not $Check) { Remove-Item -LiteralPath $d -Recurse -Force }
    }
  }
  if ((Test-Path -LiteralPath $dataDir) -and -not $Check -and @(Get-ChildItem -LiteralPath $dataDir -Force).Count -eq 0) {
    Remove-Item -LiteralPath $dataDir -Force
    Write-Host "done: remove $dataDir (it was empty)"
  }
  if ((Test-Path -LiteralPath $dataDir) -and -not $Check) { Write-Host "kept: $dataDir (it holds files that are not the AI Helper's: $((Get-ChildItem -LiteralPath $dataDir -Force | ForEach-Object { $_.Name }) -join ', '))" }
}

# settings that are the user's own: say they are still there
$own = @()
foreach ($n in 'AI_HELPER_USB_SERIAL', 'AI_HELPER_MQTT_CONFIG', 'AI_HELPER_WEBHOOK_HOST') {
  $set = [string][Environment]::GetEnvironmentVariable($n)
  if (-not $set -and $onWindows) { $set = [string][Environment]::GetEnvironmentVariable($n, 'User') }
  if ($set) { $own += $n }
}
if ($own.Count -gt 0) { Write-Host ('note: ' + ($own -join ', ') + ' is set in your environment: yours, not removed.') }

Write-Host ''
if ($Check) {
  if ($script:wouldRemove) { Write-Host 'Check done: the lines above would be removed.'; exit 3 }
  Write-Host 'Check done: nothing of the AI Helper is installed for this user.'
  exit 0
}
Write-Host 'Done. Restart your agents (and VS Code if you start them from it): hooks are read when a session starts.'
Write-Host 'What was changed is copied to <agent folder>\backups\ai-helper-uninstall-<time>\ (.claude, .copilot, .codex). The unzipped package itself is not removed.'
exit 0
