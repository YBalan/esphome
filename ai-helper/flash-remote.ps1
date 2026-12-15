<#
Flashes the remote semaphore (semaphore-remote-device.yaml) from a PC that has the board plugged in by USB.
Do not run this file directly: double-click flash-remote.bat.

What it does, so you do not have to:
  1. finds Python and installs ESPHome for your user if it is missing (pip install --user esphome)
  2. asks for the broker address and the DEVICE user name and password, makes up the secret topic base and writes
     secrets.yaml next to this file (git-ignored). Run again: it offers to keep what is there.
  3. builds the firmware (the first build downloads the toolchain, 10-20 minutes; later ones take a minute) and
     flashes the board on its COM port
  4. prints the topic base: the install on the agent machine asks for it (also copied to the clipboard)
Needs Windows PowerShell 5.1 and Python 3.10+ (https://www.python.org/downloads/ or: winget install Python.Python.3.13).
Keep this file ASCII.
#>
param(
  [string]$Broker,
  [string]$Username,
  [securestring]$Password,
  [string]$Port,                 # COM port; found by itself when omitted
  [string]$Python,               # python.exe to use; found by itself when omitted
  [switch]$CompileOnly           # build, do not flash (for checking)
)

# 'Continue', not 'Stop': in Windows PowerShell 5.1 any stderr line of a native program (python's "No module named
# esphome", pip warnings) becomes a terminating error under 'Stop'. Every command below is checked by its exit code.
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot
$secretsFile = Join-Path $PSScriptRoot 'secrets.yaml'
$yaml = 'semaphore-remote-device.yaml'

function Stop-Here([string]$message) { Write-Host ''; Write-Host "STOP: $message" -ForegroundColor Red; exit 1 }

# ---- 1. Python + ESPHome -------------------------------------------------------------------------------------
$py = @()
if ($Python) { $py = @($Python) }
elseif (Get-Command py -ErrorAction SilentlyContinue) { $py = @('py', '-3') }
elseif (Get-Command python -ErrorAction SilentlyContinue) { $py = @('python') }
else { Stop-Here "Python is not installed. Install it (https://www.python.org/downloads/ - tick 'Add python.exe to PATH', or run: winget install Python.Python.3.13), then double-click flash-remote.bat again." }
$pyArgs = @($py | Select-Object -Skip 1)
& $py[0] @pyArgs -c "import sys; sys.exit(0 if sys.version_info >= (3,10) else 1)" 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { Stop-Here 'Python 3.10 or newer is needed.' }

& $py[0] @pyArgs -m esphome version 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) {
  Write-Host 'Installing ESPHome (one time, a few minutes) ...'
  # --user installs for your account only (no admin rights); inside a virtual environment that option is not allowed
  $inVenv = (& $py[0] @pyArgs -c "import sys; print(int(sys.prefix != sys.base_prefix))" 2>&1 | Out-String).Trim() -eq '1'
  $pipArgs = @('-m', 'pip', 'install', '--upgrade', 'esphome')
  if (-not $inVenv) { $pipArgs = @('-m', 'pip', 'install', '--user', '--upgrade', 'esphome') }
  & $py[0] @pyArgs @pipArgs
  if ($LASTEXITCODE -ne 0) { Stop-Here 'pip could not install ESPHome (see the messages above).' }
  & $py[0] @pyArgs -m esphome version 2>&1 | Out-Null
  if ($LASTEXITCODE -ne 0) { Stop-Here 'ESPHome was installed but Python cannot start it. Close this window and run flash-remote.bat again.' }
}
Write-Host ('ESPHome ' + ((& $py[0] @pyArgs -m esphome version 2>&1) -join ' '))

# ---- 2. secrets.yaml -----------------------------------------------------------------------------------------
function Read-Secret([string]$name) {
  if (-not (Test-Path $secretsFile)) { return $null }
  $m = Select-String -Path $secretsFile -Pattern ('^{0}:\s*(.+?)\s*$' -f $name) | Select-Object -First 1
  if (-not $m) { return $null }
  return $m.Matches[0].Groups[1].Value.Trim().Trim('"').Trim("'")
}
function ConvertTo-YamlText([string]$s) { return "'" + ($s -replace "'", "''") + "'" }

# Logs in to the broker with these details; returns $null when it works, else a message. Run BEFORE secrets.yaml is
# written and before the long build, so a mistyped address is caught in seconds, not after the flash.
. (Join-Path $PSScriptRoot 'claude-hooks\ai-helper-usb.ps1')
function Test-BrokerLogin([string]$brokerHost, [string]$user, [string]$pass) {
  Write-Host "Checking the login at $brokerHost ..."
  $cfg = @{ host = $brokerHost; wss = $false; port = 8883; path = '/mqtt'; username = $user; password = $pass; base = 'x/check' }
  $r = Connect-AiHelperMqtt $cfg 8000
  if (-not $r.ok) { return $r.detail }
  try { & $r.channel.close } catch {}
  return $null
}

$keep = $false
$oldHost = Read-Secret 'mqtt_broker'; $oldUser = Read-Secret 'mqtt_username'; $oldBase = Read-Secret 'mqtt_base'; $oldPass = Read-Secret 'mqtt_password'
if ($oldHost -and $oldHost -notmatch 'x{4,}|change-me' -and $oldBase -and $oldBase -notmatch 'change-me' -and
    $oldPass -and $oldPass -notmatch 'change-me|PUT-THE' -and -not $Broker) {
  Write-Host ''
  Write-Host "secrets.yaml already has: broker $oldHost, user $oldUser, topic base $oldBase"
  $answer = Read-Host 'Use these again? [Y/n]'
  $keep = ($answer -eq '' -or $answer -match '^[Yy]')
  if ($keep) {
    $problem = Test-BrokerLogin $oldHost $oldUser $oldPass
    if ($problem) { Write-Host "These details do not work ($problem). Please enter them again." -ForegroundColor Yellow; $keep = $false }
  }
}
if (-not $keep) {
  Write-Host ''
  if (-not $Broker)   { $Broker = Read-Host 'Broker address (copy it exactly from the EMQX page, looks like <id>.<region>.emqxsl.com)' }
  if (-not $Username) { $Username = Read-Host "Name of the DEVICE user you created on the broker (e.g. semaphore)" }
  if (-not $Password) { $Password = Read-Host 'Password of that user' -AsSecureString }
  $Broker = $Broker.Trim() -replace '^(mqtts?|ssl|tls|https?)://', '' -replace '[:/].*$', ''
  if ($Broker -notmatch '^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$') { Stop-Here "'$Broker' is not a broker address." }
  $plain = (New-Object System.Net.NetworkCredential('', $Password)).Password
  if (-not $Username -or -not $plain) { Stop-Here 'User name and password are required.' }
  if ($plain -match '[\r\n]') { Stop-Here 'The password must be on one line.' }

  $problem = Test-BrokerLogin $Broker $Username $plain
  if ($problem) { Stop-Here "Cannot log in to the broker: $problem. Check the address (copy it exactly from the EMQX page), the user name and the password, then run flash-remote.bat again. Nothing was changed." }
  Write-Host 'Broker login works.'

  $chars = 'abcdefghijklmnopqrstuvwxyz0123456789'.ToCharArray()
  $bytes = New-Object byte[] 24
  $rng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider; $rng.GetBytes($bytes); $rng.Dispose()
  $base = 'ai-helper/' + (-join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] }))

  $text = "# Written by flash-remote.ps1. Git-ignored. Holds the DEVICE's broker password: do not share this file.`r`n" +
          "mqtt_broker: $(ConvertTo-YamlText $Broker)`r`nmqtt_username: $(ConvertTo-YamlText $Username)`r`n" +
          "mqtt_password: $(ConvertTo-YamlText $plain)`r`nmqtt_base: $(ConvertTo-YamlText $base)`r`n"
  [IO.File]::WriteAllText($secretsFile, $text, (New-Object System.Text.UTF8Encoding($false)))
  Write-Host 'secrets.yaml written.'
  $oldBase = $base
}

# ---- 3. build + flash ----------------------------------------------------------------------------------------
if (-not $Port -and -not $CompileOnly) {
  $dev = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -match '^USB\\VID_303A&PID_1001&MI_00' -and $_.FriendlyName -match '\((COM\d+)\)' })
  if ($dev.Count -eq 1) { $Port = [regex]::Match($dev[0].FriendlyName, 'COM\d+').Value }
  elseif ($dev.Count -gt 1) { Write-Host 'More than one ESP32 board is plugged in; ESPHome will ask which one.' }
  else { Stop-Here 'No ESP32-C3 board found on USB. Plug it in (a data cable, not charge-only) and run this again.' }
}

Write-Host ''
Write-Host 'Building the firmware. The first time this downloads the toolchain and takes 10-20 minutes; do not close the window.'
$esphomeArgs = @('-m', 'esphome', $(if ($CompileOnly) { 'compile' } else { 'run' }), $yaml)
if (-not $CompileOnly) { $esphomeArgs += '--no-logs'; if ($Port) { $esphomeArgs += @('--device', $Port) } }
& $py[0] @pyArgs @esphomeArgs
if ($LASTEXITCODE -ne 0) { Stop-Here 'The build or the flash failed (see the messages above). If it says the port is busy, close any program that uses the semaphore COM port and try again.' }

# ---- did the board come up? ---------------------------------------------------------------------------------
$check = @{ host = (Read-Secret 'mqtt_broker'); wss = $false; port = 8883; path = '/mqtt'; username = (Read-Secret 'mqtt_username')
            password = (Read-Secret 'mqtt_password'); base = (Read-Secret 'mqtt_base') }
if (-not $CompileOnly) {
  Write-Host ''
  Write-Host 'Waiting for the semaphore to connect to the broker (up to 60 seconds) ...'
  $state = 'unknown'
  for ($i = 0; $i -lt 6 -and $state -ne 'online'; $i++) {
    Start-Sleep -Seconds 5
    $state = (Get-AiHelperMqttDeviceState $check 8000).state
  }
  if ($state -eq 'online') { Write-Host 'The semaphore is ONLINE on the broker.' -ForegroundColor Green }
  else { Write-Host 'The semaphore is not on the broker yet. If it has no WiFi, connect it now (guide, step 3); it connects by itself afterwards.' -ForegroundColor Yellow }
}

# ---- 4. what to do next --------------------------------------------------------------------------------------
Write-Host ''
Write-Host '=============================================================='
Write-Host $(if ($CompileOnly) { 'Build finished (compile only, nothing flashed). For the real thing: double-click flash-remote.bat.' } else { 'The semaphore is flashed.' })
if (-not $CompileOnly) {
  Write-Host 'NEXT 1: if the semaphore is not on your WiFi yet, connect it (guide, step 3): on your phone join the network'
  Write-Host '        AP-AI-Sem-USB (password: password), pick your own 2.4 GHz WiFi on the page that opens and enter its password.'
  Write-Host 'NEXT 2: on the machine that runs your coding agents (the WorkSpace) run install-remote.bat.'
}
Write-Host 'install-remote.bat asks for:'
Write-Host "  broker address : $(Read-Secret 'mqtt_broker')"
Write-Host '  user / password: the HOOKS user you created on the broker (not the device one)'
Write-Host "  topic base     : $oldBase"
Write-Host '=============================================================='
if (-not $CompileOnly) { try { Set-Clipboard -Value $oldBase; Write-Host '(the topic base is copied to the clipboard)' } catch {} }
exit 0
