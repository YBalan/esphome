<#
Checks the whole chain on the machine that runs the agents (the WorkSpace) and says where it breaks. Double-click
diagnose-remote.bat. It sends a Reasoning / Idle test to the semaphore (the light moves for 3 seconds). Changes nothing
except that test. Windows PowerShell 5.1; keep this file ASCII.

  A. settings   AI_HELPER_TRANSPORT, the MQTT settings file
  B. hooks      the scripts are installed, Claude Code's settings.json lists them, nothing (a managed policy) disables hooks
  C. broker     login works, the semaphore is online
  D. hook run   the installed hook script is run exactly as Claude Code runs it, and its log line is shown
  E. recent log when the hooks last fired for real (old or none = Claude Code does not run them)
#>
param([string]$ClaudeDir = (Join-Path $env:USERPROFILE '.claude'))

$ErrorActionPreference = 'Continue'
$problems = New-Object System.Collections.Generic.List[string]
function Ok([string]$t)   { Write-Host "  [ok]   $t" -ForegroundColor Green }
function Bad([string]$t)  { Write-Host "  [FAIL] $t" -ForegroundColor Red; $problems.Add($t) }
function Warn([string]$t) { Write-Host "  [warn] $t" -ForegroundColor Yellow }

$hookDir = Join-Path $ClaudeDir 'hooks\ai-helper'
$installedHelper = Join-Path $hookDir 'ai-helper-usb.ps1'
# use the helper of THIS package (it has every function the checks need), and compare it with the installed one
$helper = Join-Path $PSScriptRoot 'claude-hooks\ai-helper-usb.ps1'
if (-not (Test-Path $helper)) { $helper = $installedHelper }
$statusScript = Join-Path $hookDir 'ai-helper-status-sync.ps1'
$logFile = Join-Path $env:TEMP 'ai-helper-status-hooks\hook.log'
Write-Host "User profile: $env:USERPROFILE"
Write-Host "Claude dir  : $ClaudeDir"

Write-Host ''; Write-Host 'A. Settings'
$tProc = [string]$env:AI_HELPER_TRANSPORT
$tUser = [string][Environment]::GetEnvironmentVariable('AI_HELPER_TRANSPORT', 'User')
Write-Host "  AI_HELPER_TRANSPORT: process='$tProc' stored-for-user='$tUser'"
if (($tProc -or $tUser) -and ($tProc -eq 'mqtt' -or (-not $tProc -and $tUser -eq 'mqtt'))) { Ok 'transport is mqtt' }
else { Bad 'AI_HELPER_TRANSPORT is not "mqtt": run install-remote.bat' }
$mqttFile = if ($env:AI_HELPER_MQTT_CONFIG) { $env:AI_HELPER_MQTT_CONFIG } else { Join-Path $env:USERPROFILE '.ai-helper\mqtt.json' }
if (Test-Path $mqttFile) {
  try { $c = Get-Content -Raw $mqttFile | ConvertFrom-Json; Ok "mqtt.json: broker $($c.host), user $($c.username), base $($c.base)" } catch { Bad "mqtt.json is not valid JSON: $mqttFile" }
} else { Bad "no MQTT settings file ($mqttFile): run install-remote.bat" }

Write-Host ''; Write-Host 'B. Hooks'
foreach ($f in 'ai-helper-status-sync.ps1', 'ai-helper-usage-sync.ps1', 'ai-helper-usb.ps1') {
  if (Test-Path (Join-Path $hookDir $f)) { Ok "installed: $f" } else { Bad "missing: $hookDir\$f (run install-remote.bat)" }
}
if ((Test-Path $installedHelper) -and (Test-Path $helper) -and $helper -ne $installedHelper) {
  $h1 = (Get-FileHash $helper -Algorithm SHA256).Hash; $h2 = (Get-FileHash $installedHelper -Algorithm SHA256).Hash
  if ($h1 -ne $h2) { Bad 'the installed hook scripts are OLDER than this package: run install-remote.bat again (it updates them), then restart Claude Code' }
  else { Ok 'installed hook scripts match this package' }
}
$settingsPath = Join-Path $ClaudeDir 'settings.json'
if (Test-Path $settingsPath) {
  try {
    $st = Get-Content -Raw $settingsPath | ConvertFrom-Json
    $events = @()
    if ($st.hooks) { foreach ($p in $st.hooks.PSObject.Properties) { if ((($p.Value | ConvertTo-Json -Depth 10) -match 'ai-helper-status-sync')) { $events += $p.Name } } }
    if ($events.Count -gt 0) { Ok ('settings.json has AI Helper hooks for: ' + ($events -join ', ')) } else { Bad 'settings.json has no AI Helper hooks: run install-remote.bat' }
    if ($st.PSObject.Properties['disableAllHooks'] -and $st.disableAllHooks) { Bad 'settings.json has "disableAllHooks": true' }
  } catch { Bad "settings.json is not valid JSON: $($_.Exception.Message)" }
} else { Bad "no settings.json at $settingsPath" }
if ($env:PSModulePath -match 'PowerShell\\7') { Warn 'Claude Code was started from PowerShell 7 (its PSModulePath leaks into the hooks). The hooks no longer depend on it; this is only a note.' }
# project-level or local settings of the folder you work in can override; managed (company) policy can switch hooks off
foreach ($m in @("$env:ProgramData\ClaudeCode\managed-settings.json", "$env:ProgramFiles\ClaudeCode\managed-settings.json", "$env:ProgramData\ClaudeCode\managed-settings.d")) {
  if (Test-Path $m) {
    $txt = (Get-ChildItem $m -Recurse -File -ErrorAction SilentlyContinue | Get-Content -Raw -ErrorAction SilentlyContinue) -join "`n"
    if (-not $txt -and (Test-Path $m -PathType Leaf)) { $txt = Get-Content -Raw $m }
    if ($txt -match '"disableAllHooks"\s*:\s*true') { Bad "A company policy ($m) turns hooks OFF (disableAllHooks). Ask your IT/admin to allow user hooks." }
    elseif ($txt -match '"allowManagedHooksOnly"\s*:\s*true') { Bad "A company policy ($m) allows only managed hooks (allowManagedHooksOnly). User hooks are ignored; ask your IT/admin." }
    else { Warn "A company policy file exists ($m); it does not switch hooks off." }
  }
}

Write-Host ''; Write-Host 'C. Broker'
$cfg = $null
if (Test-Path $helper) {
  . $helper
  $cfg = Get-AiHelperMqttConfig
  if ($cfg) {
    $login = Connect-AiHelperMqtt $cfg 8000
    if ($login.ok) { Ok "broker login works ($($cfg.host):$($cfg.port))"; try { & $login.channel.close } catch {} } else { Bad "broker login failed: $($login.detail)" }
    $dev = Get-AiHelperMqttDeviceState $cfg 8000
    if ($dev.state -eq 'online') { Ok 'the semaphore is ONLINE under this topic base' }
    elseif ($dev.state -eq 'offline') { Bad 'the semaphore is OFFLINE (no power or no WiFi)' }
    else { Warn "cannot confirm that the semaphore is online ($($dev.detail))" }
  } else { Bad 'the MQTT settings could not be read (the password is encrypted per Windows user: install-remote.bat must run as the same user)' }
}

Write-Host ''; Write-Host 'D. Run the hook the way Claude Code runs it (the light should show Reasoning for 3 s)'
if (Test-Path $statusScript) {
  $before = @(if (Test-Path $logFile) { Get-Content $logFile }).Count
  $cmd = '$payload=[Console]::In.ReadToEnd(); & (Join-Path $env:USERPROFILE .claude/hooks/ai-helper/ai-helper-status-sync.ps1) -Mode reasoning -Force -PayloadJson $payload; exit 0'
  '{}' | & powershell.exe -NoProfile -ExecutionPolicy Bypass -Command $cmd
  $new = @(if (Test-Path $logFile) { Get-Content $logFile | Select-Object -Skip $before })
  if ($new.Count -gt 0) {
    Write-Host ('  hook.log: ' + $new[-1])
    if ($new[-1] -match 'result=sent via=mqtt') { Ok 'the hook script published to the broker' } else { Bad 'the hook script did not publish (see the line above)' }
  } else { Bad 'the hook script wrote nothing to hook.log' }
  Start-Sleep -Seconds 3
  '{}' | & powershell.exe -NoProfile -ExecutionPolicy Bypass -Command ($cmd -replace '-Mode reasoning', '-Mode idle')
}

Write-Host ''; Write-Host 'D2. Run the hook command from settings.json through Git Bash (how Claude Code on Windows starts hook commands)'
$bash = $null
foreach ($cand in @($env:CLAUDE_CODE_GIT_BASH_PATH, "$env:ProgramFiles\Git\bin\bash.exe", "${env:ProgramFiles(x86)}\Git\bin\bash.exe", "$env:LOCALAPPDATA\Programs\Git\bin\bash.exe")) {
  if ($cand -and (Test-Path $cand)) { $bash = $cand; break }
}
$realCmd = $null
try { $realCmd = [string]$st.hooks.UserPromptSubmit[0].hooks[0].command } catch {}
if (-not $bash) { Warn 'Git Bash not found; Claude Code then starts hook commands another way. Skipped.' }
elseif (-not $realCmd) { Warn 'no UserPromptSubmit hook found in settings.json. Skipped.' }
else {
  $before2 = @(if (Test-Path $logFile) { Get-Content $logFile }).Count
  $env:CLAUDECODE = '1'; $env:CLAUDE_PROJECT_DIR = (Get-Location).Path
  '{}' | & $bash -c $realCmd
  Remove-Item Env:CLAUDECODE, Env:CLAUDE_PROJECT_DIR -ErrorAction SilentlyContinue
  $new2 = @(if (Test-Path $logFile) { Get-Content $logFile | Select-Object -Skip $before2 })
  if ($new2.Count -gt 0) {
    Write-Host ('  hook.log: ' + $new2[-1])
    if ($new2[-1] -match 'result=(sent|unchanged)') { Ok 'the hook command works through Git Bash too' } else { Bad 'the hook command FAILED through Git Bash (see the line above): this is what Claude Code runs' }
  } else { Bad 'through Git Bash the hook wrote nothing to hook.log: Claude Code cannot start it this way' }
  Start-Sleep -Seconds 2
}

Write-Host ''; Write-Host 'E. When did Claude Code last run the hooks for real?'
if (Test-Path $logFile) {
  Get-Content $logFile -Tail 6 | ForEach-Object { Write-Host "  $_" }
  Write-Host "  (now: $(Get-Date -Format s))"
} else { Warn "no hook.log yet at $logFile" }

# the checks above leave the light on Reasoning (the Git Bash run); put it back to Idle
if (Test-Path $statusScript) { '{}' | & powershell.exe -NoProfile -ExecutionPolicy Bypass -Command ('$payload=[Console]::In.ReadToEnd(); & (Join-Path $env:USERPROFILE .claude/hooks/ai-helper/ai-helper-status-sync.ps1) -Mode idle -Force -PayloadJson $payload; exit 0') }

Write-Host ''
if ($problems.Count -eq 0) {
  Write-Host 'Everything on this machine looks right. If the light still does not follow Claude Code:' -ForegroundColor Green
  Write-Host '  1. Fully restart Claude Code (hooks are read at session start) and send a prompt; run this check again and look at part E:'
  Write-Host '     a line with a time after your prompt means Claude Code ran the hook. No new line = Claude Code is not running user hooks'
  Write-Host '     (different user profile, a project setting overriding them, or a policy). In Claude Code type /hooks to see what it loaded.'
} else {
  Write-Host ('Found ' + $problems.Count + ' problem(s):') -ForegroundColor Red
  $problems | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
}
exit 0
