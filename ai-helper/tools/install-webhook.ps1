#!/usr/bin/env pwsh
<#
Installs the AI Helper hooks for a computer that talks to the WiFi semaphore over HTTP (the webhook of
semaphore-webhook-device.yaml / ai-helper-device.yaml: the board is on your network, nothing is plugged into this computer):
the hooks of your coding agents, the address of the semaphore, the "http" transport, and a test that shows the light.

  Windows:        install-webhook.bat   (in the zip; asks for the address; or: powershell -NoProfile -ExecutionPolicy Bypass -File install-webhook.ps1)
  macOS / Linux:  pwsh -NoProfile -File install-webhook.ps1        (PowerShell 7: macOS 'brew install --cask powershell')

  install-webhook.ps1                          asks for the address of the semaphore; Claude Code and Copilot hooks, and
                                               the Codex hooks when this computer has Codex
  install-webhook.ps1 -Address 192.168.1.50    no question (an IP address or a name: ai-semaphore.local, with :port if it is not 80)
  install-webhook.ps1 claude                   only the Claude Code hooks (Devin reads the same ~/.claude hooks); also copilot, codex, or a list
  install-webhook.ps1 codex                    only the OpenAI Codex hooks
  -Transport both                              the hooks update the WiFi semaphore AND a USB one (default: http = WiFi only)
  -NoTest                                      do not look for the semaphore first and do not blink it afterwards (it is then
                                               installed even when the semaphore is off or not reachable from here)
  -NoTransportEnv                              do not touch AI_HELPER_TRANSPORT / ~/.ai-helper/transport (scripted setups, tests)
  -TransportVariable <name>                    set another user variable than AI_HELPER_TRANSPORT (for tests)

What it does (it asks the semaphore first: a wrong address stops it before anything is changed):
  1. looks for the semaphore at the address: GET http://<address>/button/webhook_idle must answer
  2. installs the hooks of the chosen agents (the same installers install-usb runs)
  3. writes the address to ~/.ai-helper/webhook (the hooks read it on every run, so it also applies to sessions that are
     already open; AI_HELPER_WEBHOOK_HOST in the environment wins)
  4. selects the transport: AI_HELPER_TRANSPORT=http for your user (Windows) or the first line of ~/.ai-helper/transport
  5. shows Reasoning for 2 seconds and then Idle on the semaphore
To take it out again: uninstall (it removes the address and the transport setting it wrote, and only ours of the hooks).
The address of the USB semaphore needs none of this: use install-usb. The one of an MQTT semaphore: install-mqtt.
Runs on Windows PowerShell 5.1 and PowerShell 7 (Windows, macOS, Linux). Keep this file ASCII.
#>
param(
  [Parameter(Position = 0)][string[]]$Agents = @('claude', 'copilot'),
  [string]$Address,
  [ValidateSet('http', 'both')][string]$Transport = 'http',
  [switch]$NoTest,
  [switch]$NoTransportEnv,
  [string]$TransportVariable = 'AI_HELPER_TRANSPORT'
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows
$helper = Join-Path (Join-Path $here 'claude-hooks') 'ai-helper-usb.ps1'
# the PowerShell that runs the hook installers: Windows PowerShell 5.1 on Windows (as the hooks do), else this pwsh
$psHost = if ($onWindows) { 'powershell.exe' } else { (Get-Process -Id $PID).Path }
$psArgs = if ($onWindows) { @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File') } else { @('-NoProfile', '-File') }

$Agents = @($Agents | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
foreach ($a in $Agents) { if ($a -notin @('claude', 'copilot', 'codex', 'all')) { throw "Unknown agent '$a'. Use: install-webhook.ps1 [claude|copilot|codex]" } }
if (-not (Test-Path -LiteralPath $helper)) { throw 'claude-hooks/ai-helper-usb.ps1 is not next to this script. Keep the whole folder together.' }
. $helper

# ---- the address ------------------------------------------------------------------------------------------------------
# the one that is already stored, offered as the answer to just press Enter on
$stored = $null
try {
  $file = Join-Path (Get-AiHelperDataDir) 'webhook'
  if (Test-Path -LiteralPath $file) { $stored = ConvertTo-AiHelperWebhookHost ([string](Get-Content -LiteralPath $file -TotalCount 1)) }
} catch {}

if (-not $Address) {
  if ([Console]::IsInputRedirected) {
    Write-Host 'There is no console to ask the address of the semaphore on. Run it again with -Address <ip or name>, e.g. -Address 192.168.1.50'
    exit 2
  }
  Write-Host 'The semaphore is on your network: its IP address is in your router (look for "ai-semaphore"), or open its web page'
  Write-Host 'http://ai-semaphore.local/ . A name such as ai-semaphore.local works too, an IP address is the most reliable.'
  $prompt = 'Address of the semaphore' + $(if ($stored) { " [$stored]" } else { '' })
  $Address = Read-Host $prompt
  if (-not $Address -and $stored) { $Address = $stored }
}
$target = ConvertTo-AiHelperWebhookHost $Address
if (-not $target) {
  Write-Host ("Not an address: '$Address'. Use an IP address or a host name, with :port if it is not 80 (192.168.1.50, ai-semaphore.local, 192.168.1.50:8080).")
  exit 1
}

# ---- talking to the semaphore -----------------------------------------------------------------------------------------
function Test-Semaphore([string]$hostPort) {
  try {
    $r = Invoke-WebRequest -Uri "http://$hostPort/button/webhook_idle" -Method Get -TimeoutSec 5 -UseBasicParsing
    return @{ ok = $true; detail = "HTTP $([int]$r.StatusCode)" }
  } catch {
    $code = 0
    try { if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode } } catch {}
    if ($code -gt 0) { return @{ ok = $false; detail = "a web server answers (HTTP $code) but it has no button webhook_idle: is this the semaphore (flashed from semaphore-webhook-device.yaml or ai-helper-device.yaml)?" } }
    return @{ ok = $false; detail = $_.Exception.Message }
  }
}
function Send-Status([string]$hostPort, [string]$name) {
  try {
    Invoke-WebRequest -Uri "http://$hostPort/button/webhook_$name/press" -Method Post -Body '' -TimeoutSec 5 -UseBasicParsing | Out-Null
    return $true
  } catch { return $false }
}

if (-not $NoTest) {
  Write-Host ''
  Write-Host "=== Looking for the semaphore at http://$target/"
  $t = Test-Semaphore $target
  if (-not $t.ok) {
    Write-Host ''
    Write-Host ("STOP: no answer from the semaphore at $target : " + $t.detail) -ForegroundColor Red
    Write-Host "Is it powered and on the same network as this computer (does http://$target/ open in a browser)? Is the address right? Nothing was installed or changed. To install anyway, run this again with -NoTest."
    exit 1
  }
  Write-Host "The semaphore answered ($($t.detail))."
}

# ---- 1. hooks ---------------------------------------------------------------------------------------------------------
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

# ---- 2. the address ---------------------------------------------------------------------------------------------------
if (-not $failed) {
  Write-Host ''
  Write-Host '=== Address of the semaphore'
  try {
    $dir = Get-AiHelperDataDir
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    Set-AiHelperPrivateFile $dir $true
    $file = Join-Path $dir 'webhook'
    [IO.File]::WriteAllText($file, "$target`n", (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "The hooks send to http://$target/ ($file)."
    $envHost = [string]$env:AI_HELPER_WEBHOOK_HOST
    if ($onWindows -and -not $envHost) { try { $envHost = [string][Environment]::GetEnvironmentVariable('AI_HELPER_WEBHOOK_HOST', 'User') } catch {} }
    if ($envHost.Trim() -and $envHost.Trim() -ne $target) {
      Write-Host ("NOTE: AI_HELPER_WEBHOOK_HOST=$($envHost.Trim()) is set in your environment and wins over this address. Remove that variable to use $target.")
    }
  } catch {
    Write-Host ('Could not write the address: ' + $_.Exception.Message)
    $failed = $true
  }
}

# ---- 3. the transport -------------------------------------------------------------------------------------------------
if (-not $failed -and -not $NoTransportEnv) {
  Write-Host ''
  Write-Host "=== Transport: $Transport"
  try {
    if ($onWindows) {
      [Environment]::SetEnvironmentVariable($TransportVariable, $Transport, 'User')
      Write-Host "$TransportVariable=$Transport is set for your user."
    } else {
      $dir = Get-AiHelperDataDir
      $file = Join-Path $dir 'transport'
      [IO.File]::WriteAllText($file, "$Transport`n", (New-Object System.Text.UTF8Encoding($false)))
      Write-Host "The $Transport transport is selected ($file)."
    }
  } catch {
    Write-Host ("Could not select the $Transport transport: " + $_.Exception.Message)
    if ($onWindows) { Write-Host "Run in a command prompt:  setx $TransportVariable $Transport" }
    $failed = $true
  }
}

# ---- 4. watch the light -----------------------------------------------------------------------------------------------
if (-not $failed -and -not $NoTest) {
  Write-Host ''
  Write-Host '=== Test: the semaphore should show Reasoning for 2 seconds, then Idle.'
  if (Send-Status $target 'reasoning') {
    Start-Sleep -Seconds 2
    if (Send-Status $target 'idle') { Write-Host 'Done: both commands were accepted.' } else { Write-Host 'WARNING: Idle was not accepted; the light may stay on Reasoning (run set-idle).' }
  } else {
    Write-Host 'WARNING: the semaphore did not accept Reasoning, although it answered a moment ago.'
  }
}

Write-Host ''
if ($failed) { Write-Host 'Something failed, see the messages above.'; exit 1 }
Write-Host 'Done. Restart your agents (and VS Code if you start them from it): the hooks and the transport setting are read when a session starts.'
if ($codexSkipped) { Write-Host 'WARNING: the Codex hooks were NOT installed (see above); everything else was. Fix that and run this again with: codex' }
elseif ($Agents -contains 'codex') { Write-Host 'For Codex: quit it completely and start it again, then trust the AI Helper hooks (desktop app: Settings > Hooks; CLI: /hooks).' }
exit 0
