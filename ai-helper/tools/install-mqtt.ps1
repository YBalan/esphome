<#
Sets up the AI Helper hooks on a machine that has NO semaphore but runs coding agents (an AWS WorkSpace, a remote dev
box): the hooks publish every status to an MQTT broker, and a semaphore flashed with semaphore-mqtt-device.yaml
(subscribed to the same topic base) shows it. Per user, no admin rights, nothing runs in the background.

  Windows:        install-mqtt.bat   (in the zip; asks for the broker, user name, password and topic base)
  macOS / Linux:  pwsh -NoProfile -File install-mqtt.ps1   (the same questions; PowerShell 7: macOS 'brew install --cask powershell')
  or directly:    powershell -NoProfile -ExecutionPolicy Bypass -File install-mqtt.ps1 -Broker host -Username hooks -Base ai-helper/xyz   (Windows)
                  pwsh -NoProfile -File install-mqtt.ps1 -Broker host -Username hooks -Base ai-helper/xyz                          (macOS/Linux)
        [-Agents claude,copilot,codex] [-Port 8883] [-Transport tls|wss] [-NoTest]
  install-mqtt.ps1 claude               only Claude Code (Devin reads the same ~/.claude hooks); also copilot, codex, or a list
  install-mqtt.ps1 uninstall            back to the default transport (the hook scripts stay installed)
  -NoHooks / -NoTransportEnv: write only the MQTT settings / do not touch AI_HELPER_TRANSPORT (for scripted setups)
  ... -File install-mqtt.ps1 -Uninstall              back to the default transport (the hook scripts stay installed)

What it does (it logs in to the broker first: a wrong address, user name or password stops it before anything is
changed; -NoTest skips that check):
  1. installs the hooks of the chosen agents (the same installers install-usb runs; default: claude, copilot, and codex
     when this computer has Codex)
  2. writes ~/.ai-helper/mqtt.json; on Windows the password is encrypted with DPAPI for this user (it cannot be read on
     another PC or by another user), on macOS/Linux the file is mode 600 (only you can read it)
  3. selects the mqtt transport: AI_HELPER_TRANSPORT=mqtt for your user (Windows) or ~/.ai-helper/transport (macOS/Linux)
  4. checks the broker port (8883 TLS; if that is blocked it tries MQTT over WebSocket on 8084, then 8884), then publishes
     Reasoning for 3 seconds and Idle, so you can watch the light
Use the PUBLISH-ONLY credential of the broker here, not the device's.
Runs on Windows PowerShell 5.1 and PowerShell 7 (Windows, macOS, Linux). Keep this file ASCII.
#>
param(
  [Parameter(Position = 0)][string[]]$Agents = @('claude', 'copilot'),
  [string]$Broker,
  [string]$Username,
  [string]$Base,
  [int]$Port = 0,
  [ValidateSet('', 'tls', 'wss')][string]$Transport = '',
  [securestring]$Password,
  [switch]$NoHooks,
  [switch]$NoTransportEnv,
  [switch]$NoTest,
  [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows
$homeDir = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
$configDir = Join-Path $homeDir '.ai-helper'
$configFile = Join-Path $configDir 'mqtt.json'
$transportFile = Join-Path $configDir 'transport'
$helper = Join-Path (Join-Path $here 'claude-hooks') 'ai-helper-usb.ps1'
# the PowerShell that runs the hook installers: Windows PowerShell 5.1 on Windows (as the hooks do), else this pwsh
$psHost = if ($onWindows) { 'powershell.exe' } else { (Get-Process -Id $PID).Path }
$psArgs = if ($onWindows) { @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File') } else { @('-NoProfile', '-File') }

$Agents = @($Agents | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
if ($Agents -contains 'uninstall') { $Uninstall = $true }

if ($Uninstall) {
  if ($onWindows) { [Environment]::SetEnvironmentVariable('AI_HELPER_TRANSPORT', $null, 'User') }
  Remove-Item $transportFile -Force -ErrorAction SilentlyContinue
  Remove-Item $configFile -Force -ErrorAction SilentlyContinue
  Write-Host 'Transport setting and MQTT settings removed. The hooks stay installed and fall back to the default (usb, then the WiFi webhook).'
  exit 0
}

# Without a list of agents: Claude Code and Copilot, and Codex when this computer has it (a list you give stays as it is)
$codexAuto = $false
if ((-not $PSBoundParameters.ContainsKey('Agents') -or $Agents -contains 'all')) {
  $codexGiven = $Agents -contains 'codex' -and $PSBoundParameters.ContainsKey('Agents')
  $Agents = @('claude', 'copilot')
  $codex = Join-Path (Join-Path $here 'codex-hooks') 'install.ps1'
  if ($codexGiven) { $Agents += 'codex' }
  elseif (-not $NoHooks -and (Test-Path -LiteralPath $codex)) {
    $why = & $psHost @psArgs $codex -Detect
    if ($LASTEXITCODE -eq 0) {
      $Agents += 'codex'; $codexAuto = $true
      Write-Host "Codex found ($why): its hooks are installed too. To leave it out, name the agents: claude,copilot"
    }
  }
}
foreach ($a in $Agents) { if ($a -notin @('claude', 'copilot', 'codex')) { throw "Unknown agent '$a' (claude, copilot, codex)" } }

if (-not $Broker)   { $Broker = Read-Host 'MQTT broker address (copy it exactly from the EMQX page, <id>.<region>.emqxsl.com)' }
if (-not $Username) { $Username = Read-Host 'MQTT user name (the publish-only one)' }
if (-not $Base)     { $Base = Read-Host 'Topic base (the mqtt_base of the semaphore, e.g. ai-helper/3f9a...)' }
$secure = $Password
if (-not $secure) { $secure = Read-Host 'MQTT password' -AsSecureString }
$Broker = $Broker.Trim() -replace '^(mqtts?|ssl|tls|https?)://', '' -replace '[:/].*$', ''
$Base = $Base.Trim().Trim('/')
if ($Broker -notmatch '^[A-Za-z0-9.-]+$') { throw "Not a host name: $Broker" }
if ($Base -notmatch '^[A-Za-z0-9/_-]{8,80}$') { throw 'The topic base must be 8-80 characters: letters, digits, / _ -' }
if (-not (Test-Path $helper)) { throw 'claude-hooks/ai-helper-usb.ps1 is not next to this script. Keep the whole folder together.' }

function Test-Port([string]$hostName, [int]$port) {
  $tcp = New-Object System.Net.Sockets.TcpClient
  try {
    $ar = $tcp.BeginConnect($hostName, $port, $null, $null)
    if (-not $ar.AsyncWaitHandle.WaitOne(4000)) { return $false }
    $tcp.EndConnect($ar); return $true
  } catch { return $false } finally { $tcp.Close() }
}

# transport: explicit choice, else 8883 if reachable, else WebSocket (8084 is EMQX's port, 8884 other brokers')
$wssPort = 0
if (-not $Transport) {
  Write-Host "Checking $Broker ..."
  if (Test-Port $Broker 8883) { $Transport = 'tls' }
  elseif (Test-Port $Broker 8084) { $Transport = 'wss'; $wssPort = 8084; Write-Host 'Port 8883 is blocked here; using MQTT over WebSocket (8084).' }
  elseif (Test-Port $Broker 8884) { $Transport = 'wss'; $wssPort = 8884; Write-Host 'Port 8883 is blocked here; using MQTT over WebSocket (8884).' }
  else { $Transport = 'tls'; Write-Host "WARNING: none of the ports 8883, 8084, 8884 of $Broker is reachable from this machine (firewall, proxy, wrong host?). Continuing; the test below will say more." }
}
if ($Port -eq 0) { $Port = if ($wssPort) { $wssPort } elseif ($Transport -eq 'wss') { 8084 } else { 8883 } }

. $helper

# 0. log in with these details BEFORE anything is installed or written: a typo must not leave a half-configured machine
$plainPassword = (New-Object System.Net.NetworkCredential('', $secure)).Password
if (-not $NoTest) {
  $candidate = @{ host = $Broker; wss = ($Transport -eq 'wss'); port = $Port; path = '/mqtt'; username = $Username; password = $plainPassword; base = $Base }
  $login = Connect-AiHelperMqtt $candidate 8000
  if (-not $login.ok) {
    Write-Host ''
    Write-Host ("STOP: cannot log in to the broker: " + $login.detail) -ForegroundColor Red
    Write-Host 'Check the address (copy it exactly from the EMQX page), the user name and the password, then run this again. Nothing was installed or changed.'
    exit 1
  }
  try { & $login.channel.close } catch {}
  Write-Host 'Broker login works.'
}

# 1. hooks
$codexSkipped = $false
foreach ($a in $(if ($NoHooks) { @() } else { $Agents })) {
  Write-Host ""
  Write-Host "=== $a hooks"
  & $psHost @psArgs (Join-Path (Join-Path $here "$a-hooks") 'install.ps1')
  if ($LASTEXITCODE -ne 0) {
    if ($a -eq 'codex' -and $codexAuto) { $codexSkipped = $true; continue }   # nobody asked for it: do not stop the rest
    throw "$a hook installer failed"
  }
}

# 2. settings (password encrypted for this user with DPAPI, via .NET: see ConvertTo-AiHelperProtectedText)
New-Item -ItemType Directory -Force -Path $configDir | Out-Null
Set-AiHelperPrivateFile $configDir $true     # throws when it cannot: no password is written then
$settings = [ordered]@{ host = $Broker; port = $Port; username = $Username; password = (ConvertTo-AiHelperProtectedText $plainPassword); base = $Base }
if ($Transport -eq 'wss') { $settings.transport = 'wss' }
# macOS/Linux: the (empty) file is made private first, the password is written into it afterwards
if (-not $onWindows) { [IO.File]::WriteAllText($configFile, '', (New-Object System.Text.UTF8Encoding($false))); Set-AiHelperPrivateFile $configFile }
[IO.File]::WriteAllText($configFile, ($settings | ConvertTo-Json), (New-Object System.Text.UTF8Encoding($false)))
Write-Host ""
if ($onWindows) { Write-Host "MQTT settings written to $configFile (password encrypted for $env:USERNAME)." }
else { Write-Host "MQTT settings written to $configFile (readable only by you: mode 600)." }

# 2b. is the semaphore itself on the broker under this topic base?
$cfgCheck = Get-AiHelperMqttConfig
if (-not $NoTest -and $cfgCheck) {
  $dev = Get-AiHelperMqttDeviceState $cfgCheck 8000
  if ($dev.state -eq 'online') { Write-Host 'The semaphore is ONLINE on this topic base.' -ForegroundColor Green }
  elseif ($dev.state -eq 'offline') { Write-Host 'WARNING: the semaphore is registered but OFFLINE (no power, or no WiFi). Power it and connect it to WiFi (guide, step 3).' -ForegroundColor Yellow }
  else { Write-Host ('NOTE: could not confirm that the semaphore is online (' + $dev.detail + '). If the light does not react, check that its topic base is exactly this one and that it is on WiFi.') -ForegroundColor Yellow }
}

# 3. transport
if (-not $NoTransportEnv) {
  if ($onWindows) {
    [Environment]::SetEnvironmentVariable('AI_HELPER_TRANSPORT', 'mqtt', 'User')
    Write-Host 'AI_HELPER_TRANSPORT=mqtt is set for your user.'
  } else {
    [IO.File]::WriteAllText($transportFile, "mqtt`n", (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "The mqtt transport is selected ($transportFile)."
  }
}

# 4. test
if (-not $NoTest) {
  Write-Host ""
  Write-Host 'Test: the semaphore should show Reasoning for 3 seconds, then Idle.'
  $a = Send-AiHelperMqtt -Lines 'reasoning' -TimeoutMs 8000 -Force
  if ($a.ok) {
    Start-Sleep -Seconds 3
    $b = Send-AiHelperMqtt -Lines 'idle' -TimeoutMs 8000 -Force
  }
  if ($a.ok -and $b.ok) { Write-Host 'Published to the broker. If the light did not change: is the semaphore flashed with semaphore-mqtt-device.yaml, on WiFi, and using the same topic base?' }
  elseif (-not $a.ok) { Write-Host ("FAILED: " + $a.detail) } else { Write-Host ("FAILED: " + $b.detail) }
}

Write-Host ""
Write-Host 'Restart Claude Code / Copilot sessions on this machine: hooks and the transport setting are read when a session starts.'
if ($codexSkipped) { Write-Host 'WARNING: the Codex hooks were NOT installed (see above); everything else was. Fix that and run this again with: codex' }
elseif (-not $NoHooks -and $Agents -contains 'codex') { Write-Host 'For Codex: quit it completely and start it again, then trust the AI Helper hooks (desktop app: Settings > Hooks; CLI: /hooks).' }
exit 0
