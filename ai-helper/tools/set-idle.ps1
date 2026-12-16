#!/usr/bin/env pwsh
<#
Puts the AI Helper semaphore back to Idle: no Home Assistant, no web page.

  Windows:        set-idle.bat in the zip (or: powershell -NoProfile -ExecutionPolicy Bypass -File set-idle.ps1)
  macOS / Linux:  pwsh -NoProfile -File set-idle.ps1        (macOS: 'brew install --cask powershell')

It runs the status script that the hook installers put in your home directory (~/.claude, ~/.copilot or ~/.codex under
hooks/ai-helper/), or the copy next to this file when no hooks are installed yet, so it goes the same way as the hooks
do (AI_HELPER_TRANSPORT: the COM port / serial device, the WiFi webhook or the MQTT broker). Use it e.g. after you
interrupted an agent with Ctrl+C: no hook runs then, so the light stays on Reasoning.
Exit code 0 = the command was sent, 2 = it was not, 1 = no status script was found.
Runs on Windows PowerShell 5.1 and PowerShell 7 (Windows, macOS, Linux). Keep this file ASCII.
#>
$ErrorActionPreference = 'Stop'
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows
$homeDir = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
$relative = 'hooks/ai-helper/ai-helper-status-sync.ps1'
$codexDir = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $homeDir '.codex' }
$copilotDir = if ($env:COPILOT_HOME) { $env:COPILOT_HOME } else { Join-Path $homeDir '.copilot' }
$candidates = @(
  (Join-Path (Join-Path $homeDir '.claude') $relative),
  (Join-Path $copilotDir $relative),
  (Join-Path $codexDir $relative),
  (Join-Path $PSScriptRoot 'claude-hooks/ai-helper-status-sync.ps1')
)
$status = $candidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $status) {
  Write-Host 'The hook scripts are not installed. Run install-usb (or install-mqtt) first.'
  exit 1
}

# -PayloadJson '{}' matters: without a payload the status script waits for hook input on stdin, which in a console
# window means forever (a blank window).
& $status -Mode idle -Force -PayloadJson '{}'

# the same log folder the status script uses: %TEMP% on Windows, ~/.ai-helper/state elsewhere
$logDir = if ($onWindows) { if ($env:TEMP) { $env:TEMP } else { [IO.Path]::GetTempPath() } } else { Join-Path (Join-Path $homeDir '.ai-helper') 'state' }
$log = Join-Path (Join-Path $logDir 'ai-helper-status-hooks') 'hook.log'
$last = if (Test-Path -LiteralPath $log) { [string](Get-Content -LiteralPath $log -Tail 1) } else { '' }
if ($last -match 'result=sent') { Write-Host 'Idle sent.'; exit 0 }
Write-Host ("The semaphore did not get the command: $last")
Write-Host 'Is it plugged in (and no other program using its COM port / serial device), or is the broker / WiFi webhook reachable?'
exit 2
