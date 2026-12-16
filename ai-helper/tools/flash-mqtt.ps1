<#
Flashes the remote semaphore (semaphore-mqtt-device.yaml) from a PC that has the board plugged in by USB.
Run it from VS Code (task "AI Helper: flash MQTT semaphore") or: powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper/tools/flash-mqtt.ps1

What it does, so you do not have to:
  1. finds Python and installs ESPHome for your user if it is missing (pip install --user esphome); an ESPHome older than
     2026.11 is upgraded after asking, because the firmware's MQTT/TLS settings need 2026.11
  2. asks for the broker address and the DEVICE user name and password, makes up the secret topic base and a password
     for firmware updates over WiFi, and writes them into ai-helper/secrets.yaml (git-ignored; other entries of
     an existing file are kept). Run again: it offers to keep what is there, and a topic base that exists is never changed.
  3. builds the firmware (the first build downloads the toolchain, 10-20 minutes; later ones take a minute) and
     flashes the board on its COM port
  4. prints the topic base: the install on the agent machine asks for it (also copied to the clipboard)
Needs Windows PowerShell 5.1 and Python 3.12+ (https://www.python.org/downloads/ or: winget install Python.Python.3.13).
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
$root = Split-Path -Parent $PSScriptRoot          # ai-helper/: the YAML files and secrets.yaml live here, ESPHome runs from here
Set-Location $root
$secretsFile = Join-Path $root 'secrets.yaml'
$yaml = 'semaphore-mqtt-device.yaml'

function Stop-Here([string]$message) { Write-Host ''; Write-Host "STOP: $message" -ForegroundColor Red; exit 1 }

# ---- 1. Python + ESPHome -------------------------------------------------------------------------------------
$py = @()
if ($Python) { $py = @($Python) }
elseif (Get-Command py -ErrorAction SilentlyContinue) { $py = @('py', '-3') }
elseif (Get-Command python -ErrorAction SilentlyContinue) { $py = @('python') }
else { Stop-Here "Python is not installed. Install it (https://www.python.org/downloads/ - tick 'Add python.exe to PATH', or run: winget install Python.Python.3.13), then run flash-mqtt again." }
$pyArgs = @($py | Select-Object -Skip 1)
& $py[0] @pyArgs -c "import sys; sys.exit(0 if sys.version_info >= (3,12) else 1)" 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { Stop-Here 'Python 3.12 or newer is needed (ESPHome requires it). Install it (https://www.python.org/downloads/ or: winget install Python.Python.3.13), then run flash-mqtt again.' }

# The MQTT settings of the firmware (verify_ssl: TLS checked against ESP-IDF's certificate bundle) need ESPHome 2026.11 or newer;
# an older one stops at "[verify_ssl] is an invalid option for [mqtt]". See ai-helper-mqtt.yaml.
$minEsphome = [version]'2026.11.0'

# "Version: 2026.12.0" (also 2026.12.0b3, 2026.12.0-dev): the first three numbers; $null when ESPHome does not start.
function Get-EsphomeVersion {
  $text = (& $py[0] @pyArgs -m esphome version 2>&1 | Out-String)
  if ($text -match 'Version:\s*(\d+)\.(\d+)\.(\d+)') { return [version]('{0}.{1}.{2}' -f $Matches[1], $Matches[2], $Matches[3]) }
  return $null
}

# pip install (or upgrade) ESPHome for this user; $true when pip succeeded. pip's output goes to the console with Out-Host:
# anything else a function writes to the pipeline becomes part of its return value, and a non-empty array is always "true".
function Install-Esphome {
  # --user installs for your account only (no admin rights); inside a virtual environment that option is not allowed
  $inVenv = (& $py[0] @pyArgs -c "import sys; print(int(sys.prefix != sys.base_prefix))" 2>&1 | Out-String).Trim() -eq '1'
  $pipArgs = @('-m', 'pip', 'install', '--upgrade', 'esphome')
  if (-not $inVenv) { $pipArgs = @('-m', 'pip', 'install', '--user', '--upgrade', 'esphome') }
  & $py[0] @pyArgs @pipArgs | Out-Host
  return ($LASTEXITCODE -eq 0)
}

$esphomeVersion = Get-EsphomeVersion
if (-not $esphomeVersion) {
  Write-Host 'Installing ESPHome (one time, a few minutes) ...'
  if (-not (Install-Esphome)) { Stop-Here 'pip could not install ESPHome (see the messages above).' }
  $esphomeVersion = Get-EsphomeVersion
  if (-not $esphomeVersion) { Stop-Here 'ESPHome was installed but Python cannot start it. Close this window and run flash-mqtt again.' }
}
if ($esphomeVersion -lt $minEsphome) {
  Write-Host ''
  Write-Host "ESPHome $esphomeVersion is installed, but this firmware needs $minEsphome or newer (older versions cannot check the broker's TLS certificate)." -ForegroundColor Yellow
  Write-Host 'Upgrading replaces ESPHome for your user account, so your other ESPHome projects will use the new version too.'
  $answer = Read-Host 'Upgrade ESPHome now? [Y/n]'
  if ($answer -ne '' -and $answer -notmatch '^[Yy]') {
    Stop-Here "ESPHome $minEsphome or newer is needed. Run  python -m pip install --upgrade esphome  (or use a virtual environment), then run flash-mqtt again."
  }
  Write-Host 'Upgrading ESPHome (a few minutes) ...'
  if (-not (Install-Esphome)) { Stop-Here 'pip could not upgrade ESPHome (see the messages above).' }
  $esphomeVersion = Get-EsphomeVersion
  if (-not $esphomeVersion -or $esphomeVersion -lt $minEsphome) {
    Stop-Here "ESPHome is still older than $minEsphome after the upgrade (found: $esphomeVersion). Close this window, open a new one and run flash-mqtt again."
  }
}
Write-Host "ESPHome $esphomeVersion"

# ---- 2. secrets.yaml -----------------------------------------------------------------------------------------
# Value of a top-level "name: value" line of secrets.yaml: single-quoted ('' is a quote), double-quoted or plain, with an
# end-of-line "# comment" dropped. The file is UTF-8 (Select-String would read it as ANSI in Windows PowerShell 5.1).
function Read-Secret([string]$name) {
  if (-not (Test-Path -LiteralPath $secretsFile)) { return $null }
  $m = Select-String -LiteralPath $secretsFile -Encoding UTF8 -Pattern ('^{0}:\s*(.+?)\s*$' -f [regex]::Escape($name)) | Select-Object -First 1
  if (-not $m) { return $null }
  $raw = $m.Matches[0].Groups[1].Value
  if ($raw -match "^'((?:[^']|'')*)'\s*(?:#.*)?$") { return $Matches[1].Replace("''", "'") }
  if ($raw -match '^"((?:[^"\\]|\\.)*)"\s*(?:#.*)?$') { return ($Matches[1] -replace '\\(["\\])', '$1') }
  return ($raw -replace '\s+#.*$', '').Trim()
}
function ConvertTo-YamlText([string]$s) { return "'" + ($s -replace "'", "''") + "'" }

# Random text of letters and digits (not guessable: bytes from the system generator).
function New-RandomText([int]$length) {
  $chars = 'abcdefghijklmnopqrstuvwxyz0123456789'.ToCharArray()
  $bytes = New-Object byte[] $length
  $rng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider; $rng.GetBytes($bytes); $rng.Dispose()
  return (-join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] }))
}

# Writes the given entries into secrets.yaml without touching anything else in it: an entry that is there is replaced in
# place, a new one is added at the end, and every other line (other secrets, comments) stays as it is.
function Set-Secrets([System.Collections.Specialized.OrderedDictionary]$values) {
  $nl = "`r`n"
  $lines = New-Object System.Collections.Generic.List[string]
  if (Test-Path -LiteralPath $secretsFile) {
    $existing = [IO.File]::ReadAllText($secretsFile, (New-Object System.Text.UTF8Encoding($false)))
    if ($existing -notmatch "`r`n" -and $existing -match "`n") { $nl = "`n" }
    $lines.AddRange([string[]]@($existing -split '\r?\n'))
    if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') { $lines.RemoveAt($lines.Count - 1) }
  } else {
    $lines.Add("# Written by flash-mqtt.ps1. Git-ignored. Holds the DEVICE's broker password: do not share this file.")
  }
  foreach ($k in $values.Keys) {
    $entry = '{0}: {1}' -f $k, (ConvertTo-YamlText ([string]$values[$k]))
    $at = -1
    for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match ('^{0}:' -f [regex]::Escape($k))) { $at = $i; break } }
    if ($at -ge 0) { $lines[$at] = $entry } else { $lines.Add($entry) }
  }
  [IO.File]::WriteAllText($secretsFile, (($lines -join $nl) + $nl), (New-Object System.Text.UTF8Encoding($false)))
}

# Logs in to the broker with these details; returns $null when it works, else a message. Run BEFORE secrets.yaml is
# written and before the long build, so a mistyped address is caught in seconds, not after the flash.
. (Join-Path $PSScriptRoot 'claude-hooks/ai-helper-usb.ps1')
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
$oldOta = Read-Secret 'ota_password'
$baseOk = { param($b) $b -and $b -match '^[A-Za-z0-9/_-]{8,80}$' -and $b -notmatch 'change-me' }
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
# Firmware updates over WiFi need a password (see semaphore-mqtt-device.yaml): make one if the file has none yet.
if ($keep -and (-not $oldOta -or $oldOta -match 'change-me')) {
  $oldOta = New-RandomText 24
  Set-Secrets ([ordered]@{ ota_password = $oldOta })
  Write-Host 'Added a password for firmware updates over WiFi (ota_password) to secrets.yaml.'
}
if (-not $keep) {
  Write-Host ''
  if (-not $Broker)   { $Broker = Read-Host 'Broker address (copy it exactly from the EMQX page, looks like <id>.<region>.emqxsl.com)' }
  if (-not $Username) { $Username = Read-Host "Name of the DEVICE user you created on the broker (e.g. semaphore)" }
  if (-not $Password) { $Password = Read-Host 'Password of that user' -AsSecureString }
  $Broker = $Broker.Trim() -replace '^(mqtts?|ssl|tls|https?)://', '' -replace '[:/].*$', ''
  # a host name or an IPv4 address (a broker without a name); the certificate is checked by the login test below
  if ($Broker -notmatch '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$') { Stop-Here "'$Broker' is not a broker address." }
  $plain = (New-Object System.Net.NetworkCredential('', $Password)).Password
  if (-not $Username -or -not $plain) { Stop-Here 'User name and password are required.' }
  if ($plain -match '[\r\n]') { Stop-Here 'The password must be on one line.' }

  $problem = Test-BrokerLogin $Broker $Username $plain
  if ($problem) { Stop-Here "Cannot log in to the broker: $problem. Check the address (copy it exactly from the EMQX page), the user name and the password, then run flash-mqtt again. Nothing was changed." }
  Write-Host 'Broker login works.'

  # The topic base is part of the access control and is already in the hooks installs: keep an existing one when only
  # the broker or the credentials change.
  $base = if (& $baseOk $oldBase) { $oldBase } else { 'ai-helper/' + (New-RandomText 24) }
  $ota = if ($oldOta -and $oldOta -notmatch 'change-me') { $oldOta } else { New-RandomText 24 }

  Set-Secrets ([ordered]@{ mqtt_broker = $Broker; mqtt_username = $Username; mqtt_password = $plain; mqtt_base = $base; ota_password = $ota })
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
Write-Host $(if ($CompileOnly) { 'Build finished (compile only, nothing flashed). For the real thing: run flash-mqtt again without -CompileOnly.' } else { 'The semaphore is flashed.' })
if (-not $CompileOnly) {
  Write-Host 'NEXT 1: if the semaphore is not on your WiFi yet, connect it (guide, step 3): on your phone join the network'
  Write-Host '        AP-AI-Sem-USB (password: password), pick your own 2.4 GHz WiFi on the page that opens and enter its password.'
  Write-Host 'NEXT 2: on the machine that runs your coding agents (the WorkSpace) run install-mqtt.'
}
Write-Host 'install-mqtt asks for:'
Write-Host "  broker address : $(Read-Secret 'mqtt_broker')"
Write-Host '  user / password: the HOOKS user you created on the broker (not the device one)'
Write-Host "  topic base     : $oldBase"
Write-Host '=============================================================='
if (-not $CompileOnly) { try { Set-Clipboard -Value $oldBase; Write-Host '(the topic base is copied to the clipboard)' } catch {} }
exit 0
