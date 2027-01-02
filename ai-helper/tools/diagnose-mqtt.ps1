<#
Checks the whole chain on the machine that runs the agents (the WorkSpace) and says where it breaks. Double-click
diagnose-mqtt.bat (macOS/Linux: pwsh -NoProfile -File diagnose-mqtt.ps1). It sends a Reasoning / Idle test to the semaphore (the light moves
for 3 seconds). Changes nothing except that test. Windows PowerShell 5.1 or PowerShell 7 (any OS); keep this file ASCII.

  A. settings   AI_HELPER_TRANSPORT, the MQTT settings file
  B. hooks      the scripts are installed, the agent's hook definition lists them (Claude Code: settings.json, Copilot:
                hooks/ai-helper.json), nothing (a managed policy) disables hooks. It checks the agent that is installed
                (Claude Code when both are), the other one is checked as well.
  C. broker     login works, the semaphore is online
  D. hook run   the installed hook script is run exactly as Claude Code runs it, and its log line is shown
  E. recent log when the hooks last fired for real (old or none = Claude Code does not run them)
#>
param(
  [string]$ClaudeDir = (Join-Path $(if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }) '.claude'),
  [string]$CopilotDir = $(if ($env:COPILOT_HOME) { $env:COPILOT_HOME } else { Join-Path $(if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }) '.copilot' })
)

$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows
$homeDir = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }

$ErrorActionPreference = 'Continue'
$problems = New-Object System.Collections.Generic.List[string]
function Ok([string]$t)   { Write-Host "  [ok]   $t" -ForegroundColor Green }
function Bad([string]$t)  { Write-Host "  [FAIL] $t" -ForegroundColor Red; $problems.Add($t) }
function Warn([string]$t) { Write-Host "  [warn] $t" -ForegroundColor Yellow }

$hookDir = Join-Path (Join-Path $ClaudeDir 'hooks') 'ai-helper'
$copilotHookDir = Join-Path (Join-Path $CopilotDir 'hooks') 'ai-helper'
$copilotJson = Join-Path (Join-Path $CopilotDir 'hooks') 'ai-helper.json'
$haveClaude = Test-Path -LiteralPath $hookDir
$haveCopilot = Test-Path -LiteralPath $copilotHookDir
# the agent whose hooks are exercised below: Claude Code, unless only Copilot has the hooks installed
$agent = if ($haveClaude -or -not $haveCopilot) { 'claude' } else { 'copilot' }
$agentName = if ($agent -eq 'copilot') { 'Copilot' } else { 'Claude Code' }
if ($agent -eq 'copilot') { $hookDir = $copilotHookDir }
$installedHelper = Join-Path $hookDir 'ai-helper-usb.ps1'
# use the helper of THIS package (it has every function the checks need), and compare it with the installed one
$helper = Join-Path (Join-Path $PSScriptRoot 'claude-hooks') 'ai-helper-usb.ps1'
if (-not (Test-Path $helper)) { $helper = $installedHelper }
$statusScript = Join-Path $hookDir 'ai-helper-status-sync.ps1'
# the PowerShell the hook commands start, and the $HOME expression they use
$psHost = if (-not $onWindows) { 'pwsh' }
  elseif ($agent -eq 'claude' -and (Get-Command pwsh.exe -CommandType Application -ErrorAction SilentlyContinue)) { 'pwsh.exe' }
  else { 'powershell.exe' }
$psArgs = if ($onWindows) { @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command') } else { @('-NoProfile', '-Command') }
$homeExpr = if ($onWindows) { '$env:USERPROFILE' } else { '$HOME' }
if (Test-Path $helper) { . $helper }
# where the hooks write their log (Get-AiHelperTempDir of the helper: %TEMP%, or ~/.ai-helper/state on macOS/Linux)
$tempDir = if (Get-Command Get-AiHelperTempDir -ErrorAction SilentlyContinue) { Get-AiHelperTempDir } elseif ($env:TEMP) { $env:TEMP } else { [IO.Path]::GetTempPath() }
$logFile = Join-Path (Join-Path $tempDir 'ai-helper-status-hooks') 'hook.log'
Write-Host "User profile: $homeDir"
Write-Host "Claude dir  : $ClaudeDir$(if ($haveClaude) { '' } else { ' (no hooks installed there)' })"
Write-Host "Copilot dir : $CopilotDir$(if ($haveCopilot) { '' } else { ' (no hooks installed there)' })"
Write-Host "Checking    : $agentName"

Write-Host ''; Write-Host 'A. Settings'
$tProc = [string]$env:AI_HELPER_TRANSPORT
$tUser = if ($onWindows) { [string][Environment]::GetEnvironmentVariable('AI_HELPER_TRANSPORT', 'User') } else { '' }
$effective = if (Get-Command Get-AiHelperTransport -ErrorAction SilentlyContinue) { Get-AiHelperTransport } else { '' }
Write-Host "  AI_HELPER_TRANSPORT: process='$tProc' stored-for-user='$tUser' in effect='$effective'"
if ($effective -eq 'mqtt') { Ok 'transport is mqtt' }
else { Bad 'the transport is not "mqtt": run install-mqtt' }
$mqttFile = if ($env:AI_HELPER_MQTT_CONFIG) { $env:AI_HELPER_MQTT_CONFIG } else { Join-Path (Join-Path $homeDir '.ai-helper') 'mqtt.json' }
if (Test-Path $mqttFile) {
  try { $c = Get-Content -Raw $mqttFile | ConvertFrom-Json; Ok "mqtt.json: broker $($c.host), user $($c.username), base $($c.base)" } catch { Bad "mqtt.json is not valid JSON: $mqttFile" }
} else { Bad "no MQTT settings file ($mqttFile): run install-mqtt" }

Write-Host ''; Write-Host 'B. Hooks'
foreach ($f in $(if ($agent -eq 'claude') { @('ai-helper-status-sync.ps1', 'ai-helper-usage-sync.ps1', 'ai-helper-usb.ps1') } else { @('ai-helper-status-sync.ps1', 'ai-helper-usb.ps1') })) {
  if (Test-Path (Join-Path $hookDir $f)) { Ok "installed: $f" } else { Bad "missing: $(Join-Path $hookDir $f) (run install-mqtt)" }
}
if ((Test-Path $installedHelper) -and (Test-Path $helper) -and $helper -ne $installedHelper) {
  $h1 = (Get-FileHash $helper -Algorithm SHA256).Hash; $h2 = (Get-FileHash $installedHelper -Algorithm SHA256).Hash
  if ($h1 -ne $h2) { Bad 'the installed hook scripts are OLDER than this package: run install-mqtt again (it updates them), then restart Claude Code' }
  else { Ok 'installed hook scripts match this package' }
}
# the hook definition of the agent: Claude Code's settings.json, or Copilot's hooks/ai-helper.json
$settingsPath = if ($agent -eq 'copilot') { $copilotJson } else { Join-Path $ClaudeDir 'settings.json' }
if (Test-Path $settingsPath) {
  try {
    $st = Get-Content -Raw -Encoding UTF8 $settingsPath | ConvertFrom-Json
    $events = @()
    if ($st.hooks) { foreach ($p in $st.hooks.PSObject.Properties) { if ((($p.Value | ConvertTo-Json -Depth 10) -match 'ai-helper-status-sync')) { $events += $p.Name } } }
    if ($events.Count -gt 0) { Ok ("$(Split-Path -Leaf $settingsPath) has AI Helper hooks for: " + ($events -join ', ')) } else { Bad "$(Split-Path -Leaf $settingsPath) has no AI Helper hooks: run install-mqtt" }
    if ($st.PSObject.Properties['disableAllHooks'] -and $st.disableAllHooks) { Bad 'settings.json has "disableAllHooks": true' }
  } catch { Bad "settings.json is not valid JSON: $($_.Exception.Message)" }
} else { Bad "no hook definition at $settingsPath (run install-mqtt)" }
if ($haveClaude -and $haveCopilot) {
  # both agents have hooks: the other one is only checked for presence
  foreach ($f in 'ai-helper-status-sync.ps1', 'ai-helper-usb.ps1') {
    if (Test-Path (Join-Path $copilotHookDir $f)) { Ok "Copilot: installed $f" } else { Bad "Copilot: missing $(Join-Path $copilotHookDir $f)" }
  }
  if ((Test-Path $copilotJson) -and ((Get-Content -Raw -Encoding UTF8 $copilotJson) -match 'ai-helper-status-sync')) { Ok 'Copilot: hooks/ai-helper.json lists the AI Helper hooks' } else { Bad 'Copilot: hooks/ai-helper.json is missing or has no AI Helper hooks' }
}
if ($onWindows -and $env:PSModulePath -match 'PowerShell\\7') { Warn 'Claude Code was started from PowerShell 7 (its PSModulePath leaks into the hooks). The hooks no longer depend on it; this is only a note.' }
# project-level or local settings of the folder you work in can override; managed (company) policy can switch hooks off
$managed = if ($onWindows) { @("$env:ProgramData\ClaudeCode\managed-settings.json", "$env:ProgramFiles\ClaudeCode\managed-settings.json", "$env:ProgramData\ClaudeCode\managed-settings.d") }
           else { @('/Library/Application Support/ClaudeCode/managed-settings.json', '/etc/claude-code/managed-settings.json', '/etc/claude-code/managed-settings.d') }
foreach ($m in $managed) {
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
  $cfg = Get-AiHelperMqttConfig
  if ($cfg) {
    $login = Connect-AiHelperMqtt $cfg 8000
    if ($login.ok) { Ok "broker login works ($($cfg.host):$($cfg.port))"; try { & $login.channel.close } catch {} } else { Bad "broker login failed: $($login.detail)" }
    $dev = Get-AiHelperMqttDeviceState $cfg 8000
    if ($dev.state -eq 'online') { Ok 'the semaphore is ONLINE under this topic base' }
    elseif ($dev.state -eq 'offline') { Bad 'the semaphore is OFFLINE (no power or no WiFi)' }
    else { Warn "cannot confirm that the semaphore is online ($($dev.detail))" }
  } else { Bad 'the MQTT settings could not be read (on Windows the password is encrypted per user: install-mqtt must run as the same user)' }
}

# What the log said before the probes below add their own lines (part E shows only that: real runs by the agent).
# The log is cut at 100 KB, so a line count is only a good guess; a shorter log than before counts as all new.
$logBeforeProbes = @(if (Test-Path $logFile) { Get-Content $logFile })
function Get-NewLogLines([int]$Before) {
  $all = @(if (Test-Path $logFile) { Get-Content $logFile })
  if ($all.Count -lt $Before) { return $all }
  return @($all | Select-Object -Skip $Before)
}

Write-Host ''; Write-Host "D. Run the hook script the way $agentName runs it (the light should show Reasoning for 3 s)"
if (Test-Path $statusScript) {
  $before = @(if (Test-Path $logFile) { Get-Content $logFile }).Count
  $cmd = '$payload=[Console]::In.ReadToEnd(); & ' + "'" + ($statusScript -replace "'", "''") + "'" + ' -Mode reasoning -Force -PayloadJson $payload; exit 0'
  '{}' | & $psHost @psArgs $cmd
  $new = @(Get-NewLogLines $before)
  if ($new.Count -gt 0) {
    Write-Host ('  hook.log: ' + $new[-1])
    if ($new[-1] -match 'result=sent via=mqtt') { Ok 'the hook script published to the broker' } else { Bad 'the hook script did not publish (see the line above)' }
  } else { Bad 'the hook script wrote nothing to hook.log' }
  Start-Sleep -Seconds 3
  '{}' | & $psHost @psArgs ($cmd -replace '-Mode reasoning', '-Mode idle')
}

Write-Host ''; Write-Host "D2. Run the hook command of the $agentName hook definition the way $agentName runs it"
$bash = $null
if ($agent -eq 'copilot') {
  # Copilot runs the "powershell" field with PowerShell on Windows and the "bash" field with a shell elsewhere
  $bash = if ($onWindows) { $psHost } else { '/bin/sh' }
} elseif ($onWindows) {
  foreach ($cand in @($env:CLAUDE_CODE_GIT_BASH_PATH, "$env:ProgramFiles\Git\bin\bash.exe", "${env:ProgramFiles(x86)}\Git\bin\bash.exe", "$env:LOCALAPPDATA\Programs\Git\bin\bash.exe")) {
    if ($cand -and (Test-Path $cand)) { $bash = $cand; break }
  }
} elseif (Test-Path '/bin/sh') { $bash = '/bin/sh' }
$realCmd = $null
# the entry of this package (settings.json may hold other UserPromptSubmit hooks of the user, in any order)
try {
  if ($agent -eq 'copilot') {
    $field = if ($onWindows) { 'powershell' } else { 'bash' }
    $realCmd = @($st.hooks.UserPromptSubmit | ForEach-Object { [string]$_.$field } | Where-Object { $_ -like '*ai-helper-status-sync.ps1*' })[0]
  } else {
    $realCmd = @($st.hooks.UserPromptSubmit | ForEach-Object { $_.hooks } | ForEach-Object { [string]$_.command } |
                 Where-Object { $_ -like '*ai-helper-status-sync.ps1*' })[0]
  }
} catch {}
if (-not $bash) { Warn 'no shell found (Windows: Git Bash); Claude Code then starts hook commands another way. Skipped.' }
elseif (-not $realCmd) { Warn "no UserPromptSubmit hook of AI Helper found in the $agentName hook definition. Skipped." }
else {
  $before2 = @(if (Test-Path $logFile) { Get-Content $logFile }).Count
  if ($agent -eq 'claude') { $env:CLAUDECODE = '1'; $env:CLAUDE_PROJECT_DIR = (Get-Location).Path }
  # macOS / Linux: an agent started from Finder / the Dock / a desktop launcher has the system PATH only (no Homebrew, no
  # /usr/local/bin), so run the command with that PATH: a hook that starts a bare pwsh would pass from this terminal and fail there
  $savedPath = $env:PATH
  if (-not $onWindows) { $env:PATH = '/usr/bin:/bin:/usr/sbin:/sbin' }
  try {
    if ($agent -eq 'copilot' -and $onWindows) { '{}' | & $psHost -NoProfile -ExecutionPolicy Bypass -Command $realCmd } else { '{}' | & $bash -c $realCmd }
  } finally { $env:PATH = $savedPath }
  Remove-Item Env:CLAUDECODE, Env:CLAUDE_PROJECT_DIR -ErrorAction SilentlyContinue
  $new2 = @(Get-NewLogLines $before2)
  if ($new2.Count -gt 0) {
    Write-Host ('  hook.log: ' + $new2[-1])
    if ($new2[-1] -match 'result=(sent|unchanged)') { Ok 'the hook command works through the shell too' } else { Bad 'the hook command FAILED through the shell (see the line above): this is what Claude Code runs' }
  } else { Bad ('through the shell the hook wrote nothing to hook.log: ' + $agentName + ' cannot start it this way' + $(if ($onWindows) { '' } else { ' (run with the PATH of an app started from Finder: /usr/bin:/bin:/usr/sbin:/sbin; the hook must start pwsh by its absolute path, run install-mqtt again)' })) }
  Start-Sleep -Seconds 2
}

Write-Host ''; Write-Host "E. When did $agentName last run the hooks for real?"
if (Test-Path $logFile) {
  $real = @($logBeforeProbes | Select-Object -Last 6)
  if ($real.Count -gt 0) { $real | ForEach-Object { Write-Host "  $_" } } else { Write-Host '  (nothing before this check ran: the agent has not run the hooks yet)' }
  Write-Host "  (now: $(Get-Date -Format s))"
} else { Warn "no hook.log yet at $logFile" }

# the checks above leave the light on Reasoning (the Git Bash run); put it back to Idle
if (Test-Path $statusScript) { '{}' | & $psHost @psArgs ('$payload=[Console]::In.ReadToEnd(); & ' + "'" + ($statusScript -replace "'", "''") + "'" + ' -Mode idle -Force -PayloadJson $payload; exit 0') }

Write-Host ''
if ($problems.Count -eq 0) {
  Write-Host "Everything on this machine looks right. If the light still does not follow $agentName`:" -ForegroundColor Green
  Write-Host '  1. Fully restart Claude Code (hooks are read at session start) and send a prompt; run this check again and look at part E:'
  Write-Host '     a line with a time after your prompt means Claude Code ran the hook. No new line = Claude Code is not running user hooks'
  Write-Host '     (different user profile, a project setting overriding them, or a policy). In Claude Code type /hooks to see what it loaded.'
} else {
  Write-Host ('Found ' + $problems.Count + ' problem(s):') -ForegroundColor Red
  $problems | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
}
exit 0
