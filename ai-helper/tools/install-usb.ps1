#!/usr/bin/env pwsh
<#
Installs the AI Helper hooks for a computer that talks only to the USB semaphore (the ESP32-C3 plugged into this
computer): the hooks of your coding agents, the "usb" transport, and a ping that shows the board was found.

  Windows:        install-usb.bat   (in the zip; or: powershell -NoProfile -ExecutionPolicy Bypass -File install-usb.ps1)
  macOS / Linux:  pwsh -NoProfile -File install-usb.ps1        (PowerShell 7: macOS 'brew install --cask powershell')

  install-usb.ps1                      Claude Code and Copilot hooks, and the Codex hooks when this computer has Codex
  install-usb.ps1 claude               only the Claude Code hooks (Devin reads the same ~/.claude hooks)
  install-usb.ps1 copilot              only the Copilot hooks
  install-usb.ps1 codex                only the OpenAI Codex hooks
  install-usb.ps1 claude,copilot,codex  any list

It also selects the USB-only transport (AI_HELPER_TRANSPORT=usb for your user on Windows, the first line of
~/.ai-helper/transport elsewhere), so the hooks use the COM port / serial device only and never the WiFi webhook (if
the board is unplugged nothing is sent). For a machine WITHOUT the semaphore use install-mqtt.ps1 instead.
Runs on Windows PowerShell 5.1 and PowerShell 7 (Windows, macOS, Linux). Keep this file ASCII.
#>
param(
  [Parameter(Position = 0)][string[]]$Agents = @('claude', 'copilot'),
  [switch]$NoTransportEnv         # do not touch AI_HELPER_TRANSPORT / ~/.ai-helper/transport (for scripted setups and tests)
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows
$helper = Join-Path (Join-Path $here 'claude-hooks') 'ai-helper-usb.ps1'
# the PowerShell that runs the hook installers: Windows PowerShell 5.1 on Windows (as the hooks do), else this pwsh
$psHost = if ($onWindows) { 'powershell.exe' } else { (Get-Process -Id $PID).Path }
$psArgs = if ($onWindows) { @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File') } else { @('-NoProfile', '-File') }

$Agents = @($Agents | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
# Without a list of agents: Claude Code and Copilot, and Codex when this computer has it (a list you give stays as it is)
$codexAuto = $false
if ((-not $PSBoundParameters.ContainsKey('Agents') -or $Agents -contains 'all')) {
  $codexGiven = $Agents -contains 'codex' -and $PSBoundParameters.ContainsKey('Agents')
  $Agents = @('claude', 'copilot')
  $codex = Join-Path (Join-Path $here 'codex-hooks') 'install.ps1'
  if ($codexGiven) { $Agents += 'codex' }
  elseif (Test-Path -LiteralPath $codex) {
    $why = & $psHost @psArgs $codex -Detect
    if ($LASTEXITCODE -eq 0) {
      $Agents += 'codex'; $codexAuto = $true
      Write-Host "Codex found ($why): its hooks are installed too. To leave it out, name the agents: claude,copilot"
    }
  }
}
foreach ($a in $Agents) { if ($a -notin @('claude', 'copilot', 'codex')) { throw "Unknown agent '$a'. Use: install-usb.ps1 [claude|copilot|codex]" } }
if (-not (Test-Path -LiteralPath $helper)) { throw 'claude-hooks/ai-helper-usb.ps1 is not next to this script. Keep the whole folder together.' }

$failed = $false
$codexSkipped = $false
foreach ($a in $Agents) {
  $installer = Join-Path (Join-Path $here "$a-hooks") 'install.ps1'
  Write-Host ''
  Write-Host "=== $a hooks"
  if (-not (Test-Path -LiteralPath $installer)) { Write-Host "$a-hooks/install.ps1 is not next to this script. Keep the whole folder together."; $failed = $true; break }
  & $psHost @psArgs $installer
  if ($LASTEXITCODE -ne 0) {
    if ($a -eq 'codex' -and $codexAuto) { $codexSkipped = $true; continue }   # nobody asked for it: do not stop the rest
    $failed = $true; break
  }
}

if (-not $failed) { . $helper }
if (-not $failed -and -not $NoTransportEnv) {
  Write-Host ''
  Write-Host '=== Transport: USB only'
  try {
    if ($onWindows) {
      [Environment]::SetEnvironmentVariable('AI_HELPER_TRANSPORT', 'usb', 'User')
      Write-Host 'AI_HELPER_TRANSPORT=usb is set for your user.'
    } else {
      $dir = Get-AiHelperDataDir
      New-Item -ItemType Directory -Force -Path $dir | Out-Null
      Set-AiHelperPrivateFile $dir $true
      $file = Join-Path $dir 'transport'
      [IO.File]::WriteAllText($file, "usb`n", (New-Object System.Text.UTF8Encoding($false)))
      Write-Host "The usb transport is selected ($file)."
    }
  } catch {
    Write-Host ("Could not select the usb transport: " + $_.Exception.Message)
    if ($onWindows) { Write-Host 'Run in a command prompt:  setx AI_HELPER_TRANSPORT usb' }
    $failed = $true
  }
}

if (-not $failed) {
  Write-Host ''
  Write-Host '=== Looking for the USB semaphore'
  $r = Send-AiHelperUsb -Lines 'ping'
  if ($r.ok) { Write-Host ('The USB semaphore answered on ' + $r.detail) }
  else { Write-Host ('No answer from the USB semaphore: ' + $r.detail + '. Plug the ESP32-C3 in (and close any program that has its serial port open), then run this check again.') }
}

Write-Host ''
if ($failed) { Write-Host 'Something failed, see the messages above.'; exit 1 }
Write-Host 'Done. Restart your agents (and VS Code if you start them from it): the hooks and the transport setting are read when a session starts.'
if ($codexSkipped) { Write-Host 'WARNING: the Codex hooks were NOT installed (see above); everything else was. Fix that and run this again with: codex' }
elseif ($Agents -contains 'codex') { Write-Host 'For Codex: quit it completely and start it again, then trust the AI Helper hooks (desktop app: Settings > Hooks; CLI: /hooks).' }
exit 0
