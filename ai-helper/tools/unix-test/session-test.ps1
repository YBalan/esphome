# Tests how the status script handles several conversations at once (claude-hooks/ai-helper-status-sync.ps1): which
# status the device gets, late and repeated events, hidden Codex threads, hooks running side by side, a device that is
# down or slow. Everything runs in a SANDBOX folder (HOME and TEMP point into it); the transport is a stub that writes
# what the device would be told into a file, except in the "real transport" part, which talks to localhost only.
# Windows (PowerShell 5.1 and 7), macOS and Linux (the Docker test runs it too).
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\tools\unix-test\session-test.ps1 -Tools ai-helper\tools
#   pwsh -NoProfile -File ai-helper/tools/unix-test/session-test.ps1 -Tools ai-helper/tools [-PsHost <powershell exe>] [-Keep]
# Keep this file ASCII (Windows PowerShell 5.1 reads a file without a BOM as ANSI).
param(
  [Parameter(Mandatory = $true)][string]$Tools,
  [string]$PsHost,
  [switch]$Keep
)
$ErrorActionPreference = 'Continue'
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows
if (-not $PsHost) { $PsHost = (Get-Process -Id $PID).Path }
$psArgs = if ($onWindows) { '-NoProfile -ExecutionPolicy Bypass -File' } else { '-NoProfile -File' }
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:fail = 0
$script:count = 0

function Check([string]$name, [bool]$ok, [string]$detail = '') {
  $script:count++
  if ($ok) { Write-Host "  ok    $name" } else { Write-Host "  FAIL  $name  $detail"; $script:fail++ }
}

$hookSource = Join-Path (Resolve-Path -LiteralPath $Tools).Path 'claude-hooks'
$root = Join-Path ([IO.Path]::GetTempPath()) ('ai-helper-session-test-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$envNames = 'HOME', 'USERPROFILE', 'TEMP', 'TMP', 'TMPDIR', 'CLAUDECODE', 'CLAUDE_PROJECT_DIR', 'DEVIN_PROJECT_DIR',
  'AI_HELPER_SESSION_MINUTES', 'AI_HELPER_CODEX_EPHEMERAL', 'AI_HELPER_TRANSPORT', 'AI_HELPER_WEBHOOK_HOST',
  'AI_HELPER_USB_SERIAL', 'AI_HELPER_MQTT_CONFIG', 'STUB_DEVICE', 'STUB_DOWN', 'STUB_DELAY_MS'
$savedEnv = @{}
foreach ($n in $envNames) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n) }

# records what the device is told instead of sending it
$stub = @'
function Get-AiHelperTransport { return "http" }
function Get-AiHelperWebhookHost { return "127.0.0.1:9" }
function Test-AiHelperDelivered([string]$Via) { return ($Via -like "*http*") }
function Invoke-AiHelperSend([string[]]$UsbLines, [scriptblock]$Http, [switch]$Force) {
  if ($env:STUB_DELAY_MS) { [Threading.Thread]::Sleep([int]$env:STUB_DELAY_MS) }
  if ($env:STUB_DOWN) { return @{ sent = $false; via = ""; why = "stub: down" } }
  for ($i = 0; $i -lt 50; $i++) {
    try { [IO.File]::AppendAllText($env:STUB_DEVICE, ($UsbLines -join "; ") + "`n"); break } catch { [Threading.Thread]::Sleep(20) }
  }
  return @{ sent = $true; via = "http"; why = "" }
}
'@

function New-HookFolder([string]$folder, [bool]$realTransport) {
  $dir = Join-Path $folder 'hooks/ai-helper'
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  Copy-Item (Join-Path $hookSource 'ai-helper-status-sync.ps1') $dir -Force
  if ($realTransport) { Copy-Item (Join-Path $hookSource 'ai-helper-usb.ps1') $dir -Force }
  else { [IO.File]::WriteAllText((Join-Path $dir 'ai-helper-usb.ps1'), $stub, $utf8NoBom) }
  return (Join-Path $dir 'ai-helper-status-sync.ps1')
}

$modes = @{ SessionStart = 'idle'; UserPromptSubmit = 'reasoning'; PostToolUse = 'reasoning'; PermissionRequest = 'allow_action'
  Stop = 'classify-stop'; Interrupt = 'idle'; SessionEnd = 'idle' }

# one hook event as the agent would send it. $extra: fields to add or replace ($null removes one)
function New-Payload([string]$session, [string]$event, [string]$turn, [hashtable]$extra) {
  $p = [ordered]@{ session_id = $session; hook_event_name = $event; cwd = '/work/new-chat'; transcript_path = "/sessions/$session.jsonl" }
  if ($turn) { $p.turn_id = $turn }
  if ($event -eq 'Stop') { $p.last_assistant_message = 'All tests pass.' }
  if ($extra) { foreach ($k in $extra.Keys) { $p[$k] = $extra[$k] } }
  if (-not $session) { $p.Remove('session_id') }
  return ($p | ConvertTo-Json -Compress)
}
function Send-Codex([string]$session, [string]$event, [string]$turn = '', [hashtable]$extra) {
  & $codexScript -Mode $modes[$event] -PayloadJson (New-Payload $session $event $turn $extra)
}
function Send-Claude([string]$session, [string]$event, [string]$mode, [hashtable]$extra) {
  if (-not $mode) { $mode = $modes[$event] }
  $env:CLAUDECODE = '1'
  try { & $claudeScript -Mode $mode -PayloadJson (New-Payload $session $event '' $extra) }
  finally { Remove-Item Env:CLAUDECODE -ErrorAction SilentlyContinue }
}

function Get-Device { if (Test-Path -LiteralPath $deviceLog) { return @(Get-Content -LiteralPath $deviceLog | Where-Object { $_ }) }; return @() }
function Get-Shown { $d = @(Get-Device); if ($d.Count) { return $d[-1] }; return '(nothing)' }
function Get-State([string]$name) { $f = Join-Path $stateDir $name; if (Test-Path -LiteralPath $f) { return [string](Get-Content -Raw -LiteralPath $f) }; return '' }
function Get-LogTail([int]$n = 3) { if (Test-Path -LiteralPath $logFile) { return ((Get-Content -LiteralPath $logFile -Tail $n) -join ' // ') }; return '(no log)' }
function Reset-State { Remove-Item -LiteralPath $stateDir, $deviceLog -Recurse -Force -ErrorAction SilentlyContinue }
function Expect([string]$name, [string]$status) { Check $name ((Get-Shown) -eq $status) "device shows '$(Get-Shown)', expected '$status'; log: $(Get-LogTail)" }

# moves every recorded time of one conversation (or all) into the past
function Step-Time([int]$minutes, [string]$session = '') {
  $f = Join-Path $stateDir 'ai-helper-sessions.txt'
  $ticks = [TimeSpan]::TicksPerMinute * $minutes
  $lines = foreach ($line in [IO.File]::ReadAllLines($f)) {
    $x = $line.Split("`t")
    if (-not $session -or $x[0].EndsWith(":$session")) {
      if ([long]$x[4] -gt 0) { $x[4] = [string]([long]$x[4] - $ticks) }
      $x[5] = [string]([long]$x[5] - $ticks)
    }
    $x -join "`t"
  }
  [IO.File]::WriteAllLines($f, [string[]]@($lines))
}

# a hook in its own process, its payload on stdin, as an agent runs it
function Start-Hook([string]$script, [string]$mode, [string]$payload) {
  $info = New-Object System.Diagnostics.ProcessStartInfo
  $info.FileName = $PsHost
  $info.Arguments = "$psArgs `"$script`" -Mode $mode"
  $info.UseShellExecute = $false
  $info.RedirectStandardInput = $true
  $info.RedirectStandardOutput = $true
  $info.RedirectStandardError = $true
  $process = [System.Diagnostics.Process]::Start($info)
  $process.StandardInput.Write($payload)
  $process.StandardInput.Close()
  return $process
}
function Wait-Hooks($processes, [int]$seconds) {
  $deadline = [DateTime]::UtcNow.AddSeconds($seconds)
  $bad = 0
  foreach ($p in $processes) {
    $left = [int][Math]::Max(0, ($deadline - [DateTime]::UtcNow).TotalMilliseconds)
    if (-not $p.WaitForExit($left)) { $p.Kill(); $bad++; continue }
    if ($p.ExitCode -ne 0 -or $p.StandardOutput.ReadToEnd()) { $bad++ }
  }
  return $bad
}

try {
  New-Item -ItemType Directory -Force -Path (Join-Path $root 'tmp') | Out-Null
  $env:HOME = $root; $env:USERPROFILE = $root
  $env:TEMP = Join-Path $root 'tmp'; $env:TMP = $env:TEMP; $env:TMPDIR = $env:TEMP
  foreach ($n in 'CLAUDECODE', 'CLAUDE_PROJECT_DIR', 'DEVIN_PROJECT_DIR', 'AI_HELPER_SESSION_MINUTES', 'AI_HELPER_CODEX_EPHEMERAL', 'STUB_DOWN', 'STUB_DELAY_MS') {
    Remove-Item "Env:$n" -ErrorAction SilentlyContinue
  }
  $deviceLog = Join-Path $root 'device.log'
  $env:STUB_DEVICE = $deviceLog
  $stateRoot = if ($onWindows) { $env:TEMP } else { Join-Path $root '.ai-helper/state' }
  $stateDir = Join-Path $stateRoot 'ai-helper-status-hooks'
  $logFile = Join-Path $stateDir 'hook.log'
  $codexDir = Join-Path $root 'codex home'
  $codexScript = New-HookFolder $codexDir $false
  [IO.File]::WriteAllText((Join-Path $codexDir 'hooks.json'), '{"note":"ai-helper-status-sync.ps1"}', $utf8NoBom)
  $claudeScript = New-HookFolder (Join-Path $root 'claude') $false

  Write-Host '=== one conversation'
  Reset-State
  Send-Codex 'A' 'SessionStart'
  Send-Codex 'A' 'UserPromptSubmit' 't1'
  Expect 'a prompt: reasoning' 'reasoning'
  Send-Codex 'A' 'Stop' 't1'
  Expect 'then Stop: done' 'done'
  $n = @(Get-Device).Count
  Send-Codex 'A' 'Stop' 't1'
  Check 'the same Stop twice is sent once' (@(Get-Device).Count -eq $n) (Get-LogTail)

  Write-Host '=== two conversations, the same folder'
  Reset-State
  Send-Codex 'A' 'UserPromptSubmit' 'a1'
  Send-Codex 'B' 'UserPromptSubmit' 'b1'
  Send-Codex 'A' 'Stop' 'a1'
  Expect 'one of two finished: still reasoning' 'reasoning'
  Send-Codex 'B' 'Stop' 'b1'
  Expect 'both finished: done' 'done'

  Write-Host '=== a conversation that only starts or ends'
  Reset-State
  Send-Codex 'A' 'UserPromptSubmit' 'a1'
  Send-Codex 'B' 'SessionStart'
  Expect 'opening another one leaves reasoning' 'reasoning'
  Send-Codex 'C' 'SessionEnd'
  Expect 'closing another one leaves reasoning' 'reasoning'
  Send-Codex 'A' 'Stop' 'a1'
  Send-Codex 'D' 'SessionStart'
  Expect 'opening an empty one leaves done' 'done'

  Write-Host '=== late events and new requests'
  Reset-State
  Send-Codex 'A' 'UserPromptSubmit' 'a1'
  Send-Codex 'A' 'Stop' 'a1'
  Send-Codex 'A' 'PostToolUse' 'a1'
  Expect 'a PostToolUse of the finished turn arrives late: done stays' 'done'
  Check '... and the log says why it was ignored' ((Get-LogTail 1) -match 'result=ignored reason=turn_already_completed') (Get-LogTail 1)
  Send-Codex 'A' 'UserPromptSubmit' 'a2'
  Expect 'the next turn: reasoning' 'reasoning'
  Send-Codex 'A' 'Stop' 'a2'
  Send-Codex 'A' 'UserPromptSubmit' 'a3'
  Send-Codex 'A' 'Stop' 'a3'
  Expect 'and done again' 'done'
  $n = @(Get-Device).Count
  Send-Codex 'B' 'UserPromptSubmit' 'b1' ; Send-Codex 'B' 'Stop' 'b1'
  Check 'a completion of another conversation is sent, though done was the last status' ((@(Get-Device).Count -gt $n) -and ((Get-Shown) -eq 'done')) (Get-LogTail)
  [IO.File]::AppendAllText($deviceLog, "idle`n")      # the device's own Done timer
  Send-Codex 'A' 'UserPromptSubmit' 'a4' ; Send-Codex 'A' 'Stop' 'a4'
  Expect 'a new completion lights done again after the device left it by itself' 'done'

  Write-Host '=== interrupt'
  Reset-State
  Send-Codex 'A' 'UserPromptSubmit' 'a1'
  Send-Codex 'A' 'Interrupt' 'a1'
  Expect 'interrupted, nobody else: idle' 'idle'
  Send-Codex 'A' 'PostToolUse' 'a1'
  Expect 'a late PostToolUse of the interrupted turn: still idle' 'idle'
  Send-Codex 'A' 'UserPromptSubmit' 'a2'
  Send-Codex 'B' 'UserPromptSubmit' 'b1'
  Send-Codex 'A' 'Interrupt' 'a2'
  Expect 'interrupted while another works: reasoning' 'reasoning'

  Write-Host '=== permission requests and questions'
  Reset-State
  Send-Codex 'B' 'UserPromptSubmit' 'b1'
  Send-Codex 'A' 'UserPromptSubmit' 'a1'
  Send-Codex 'A' 'PermissionRequest' 'a1'
  Expect 'a permission request: allow_action' 'allow_action'
  Send-Codex 'B' 'PostToolUse' 'b1'
  Expect 'another conversation working does not hide it' 'allow_action'
  Send-Codex 'B' 'Stop' 'b1'
  Expect 'nor does another one finishing' 'allow_action'
  Send-Codex 'A' 'PostToolUse' 'a1'
  Expect 'answered: reasoning' 'reasoning'
  Reset-State
  $ask = @{ tool_name = 'AskUserQuestion' }
  $prompt = @{ notification_type = 'permission_prompt' }
  Send-Claude 'C' 'UserPromptSubmit'
  Send-Claude 'C' 'PreToolUse' 'need_user_action' $ask
  Send-Claude 'C' 'Notification' 'allow_action' $prompt
  Expect 'the permission prompt of a question does not replace need_user_action' 'need_user_action'
  Send-Codex 'A' 'UserPromptSubmit' 'a1' ; Send-Codex 'A' 'PermissionRequest' 'a1'
  Expect 'a question outranks a permission request of another agent' 'need_user_action'
  Send-Claude 'C' 'PostToolUse'
  Expect 'question answered: the permission request shows' 'allow_action'
  Reset-State
  Send-Claude 'C' 'PreToolUse' 'need_user_action' $ask
  Send-Claude '' 'Notification' 'allow_action' $prompt
  Expect 'also when that notification has no session id' 'need_user_action'
  Send-Claude 'C' 'PostToolUse'
  Expect '... and nothing of it stays behind' 'reasoning'

  Write-Host '=== Codex approvals decided by a reviewer agent'
  Reset-State
  $transcript = Join-Path $root 'rollout.jsonl'
  $turnContext = { param($reviewer) '{"type":"turn_context","payload":{"approval_policy":"on-request","approvals_reviewer":"' + $reviewer + '","turn_id":"x"}}' + "`n" }
  # a message that only talks about the setting has its quotes escaped, and more than one read block follows
  $later = '{"type":"response_item","payload":{"output":"\"approvals_reviewer\":\"user\" ' + ('x' * 3MB) + '"}}' + "`n"
  [IO.File]::WriteAllText($transcript, (& $turnContext 'auto_review') + $later, $utf8NoBom)
  $with = @{ transcript_path = $transcript }
  Send-Codex 'A' 'UserPromptSubmit' 'a1' $with
  Send-Codex 'A' 'PermissionRequest' 'a1' $with
  Expect 'auto review: nobody is asked, still reasoning' 'reasoning'
  Check '... and the log says so' ((Get-LogTail 1) -match 'status=reasoning .*reason=auto_review') (Get-LogTail 1)
  [IO.File]::AppendAllText($transcript, (& $turnContext 'user'))
  Send-Codex 'A' 'PermissionRequest' 'a2' $with
  Expect 'the setting of the latest turn counts: you approve, allow_action' 'allow_action'
  Reset-State
  # the key lies across the border of two read blocks
  $head = '{"type":"turn_context","payload":{'
  $pad = 1MB - '"approvals_reviewer":"auto_review"}}'.Length + 12
  [IO.File]::WriteAllText($transcript, $head + '"approvals_reviewer":"auto_review"}}' + ('y' * $pad), $utf8NoBom)
  Send-Codex 'A' 'PermissionRequest' 'a1' $with
  Expect '... also where the setting spans two read blocks' 'reasoning'

  Write-Host '=== Codex usage: from the rate limits in the transcript'
  Reset-State
  $usageScript = Join-Path (Split-Path $codexScript) 'ai-helper-usage-sync.ps1'
  Copy-Item (Join-Path $hookSource 'ai-helper-usage-sync.ps1') $usageScript -Force
  $future = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + 3600
  $record = { param($used, $minute, $resets) '{"timestamp":"2027-01-01T10:' + $minute + ':00.000Z","type":"event_msg","payload":{"type":"token_count","info":{},"rate_limits":{"limit_id":"codex","primary":{"used_percent":' + $used + ',"window_minutes":300,"resets_at":' + $resets + '},"secondary":null}}}' + "`n" }
  function Get-Usage { return @(Get-Device | Where-Object { $_ -like 'usage *' }) }
  $newer = Join-Path $root 'newer.jsonl'
  $older = Join-Path $root 'older.jsonl'
  # behind the record: another kind of record with the same key, then more than one read block with the key only quoted
  $behind = '{"type":"event_msg","payload":{"type":"mcp_tool_call_end","rate_limits":{"primary":{"used_percent":99,"resets_at":1}}}}' + "`n" +
    '{"type":"response_item","payload":{"output":"\"rate_limits\":{' + ('x' * 3MB) + '"}}' + "`n"
  [IO.File]::WriteAllText($newer, (& $record '49.0' '30' $future) + $behind, $utf8NoBom)
  [IO.File]::WriteAllText($older, (& $record '10.0' '00' $future), $utf8NoBom)
  Send-Codex 'A' 'UserPromptSubmit' 'a1' @{ transcript_path = $newer }
  Check 'a prompt: what is left of the 5 hour window goes to the gauge, tagged Codex' ((@(Get-Usage)[-1] -eq 'usage 51; source Codex') -and ((Get-LogTail 1) -match ' usage=51 ')) "$(Get-Device); $(Get-LogTail 1)"
  Send-Codex 'A' 'PostToolUse' 'a1' @{ transcript_path = $newer }
  Check '... not on every tool call' (@(Get-Usage).Count -eq 1) "$(Get-Device)"
  Send-Codex 'B' 'Stop' 'b1' @{ transcript_path = $older }
  Check 'an older record of another conversation does not take the gauge back' ((@(Get-Usage).Count -eq 2) -and (@(Get-Usage)[-1] -eq 'usage 51; source Codex')) "$(Get-Device)"
  Reset-State
  [IO.File]::WriteAllText($older, (& $record '80.0' '00' ($future - 7200)), $utf8NoBom)
  Send-Codex 'B' 'Stop' 'b1' @{ transcript_path = $older }
  Check 'a window that is over says nothing' (@(Get-Usage).Count -eq 0) "$(Get-Device)"
  Reset-State
  Send-Codex 'B' 'Stop' 'b1' @{ transcript_path = (Join-Path $root 'no-such.jsonl') }
  Check 'no transcript to read: the status only' ((@(Get-Usage).Count -eq 0) -and ((Get-Shown) -eq 'done')) "$(Get-Device)"
  Remove-Item -LiteralPath $usageScript -Force

  Write-Host '=== several agents'
  Reset-State
  Send-Claude 'C' 'UserPromptSubmit'
  Send-Codex 'A' 'UserPromptSubmit' 'a1'
  Send-Codex 'A' 'Stop' 'a1'
  Expect 'Codex done while Claude works: reasoning' 'reasoning'
  Send-Claude 'C' 'Stop'
  Expect 'then Claude done: done' 'done'
  Check 'the log tells the agents apart' ((Get-State 'hook.log') -match '\[claude\]' -and (Get-State 'hook.log') -match '\[codex\]') (Get-LogTail)
  Reset-State
  & $claudeScript -Mode reasoning -PayloadJson '{"cwd":"claude-desktop-window","session_id":"claude-desktop-window"}'
  Send-Codex 'A' 'UserPromptSubmit' 'a1' ; Send-Codex 'A' 'Stop' 'a1'
  Expect 'the desktop window watcher counts as a conversation of its own' 'reasoning'
  & $claudeScript -Mode done -PayloadJson '{"cwd":"claude-desktop-window","session_id":"claude-desktop-window"}'
  Expect '... and finishes' 'done'
  Reset-State
  & $claudeScript -Mode reasoning -PayloadJson '{"sessionId":"copilot-1","cwd":"/w"}'
  Send-Codex 'A' 'UserPromptSubmit' 'a1' ; Send-Codex 'A' 'Stop' 'a1'
  Expect 'a sessionId in camelCase (Copilot) is a conversation too' 'reasoning'
  Reset-State
  $copilotDir = Join-Path $root 'copilot home'
  $copilotScript = New-HookFolder $copilotDir $false
  [IO.File]::WriteAllText((Join-Path $copilotDir 'hooks/ai-helper.json'), '{"note":"ai-helper-status-sync.ps1"}', $utf8NoBom)
  $env:CLAUDE_PROJECT_DIR = $root     # Copilot in VS Code sets the Claude variables
  try { & $copilotScript -Mode reasoning -PayloadJson '{"session_id":"vs","cwd":"/w"}' }
  finally { Remove-Item Env:CLAUDE_PROJECT_DIR -ErrorAction SilentlyContinue }
  Check 'the installed Copilot copy is named copilot, also with the Claude variables set' (((Get-LogTail 1) -match '\[copilot\]') -and ((Get-State 'ai-helper-sessions.txt') -match "copilot:vs`t")) (Get-LogTail 1)

  Write-Host '=== no session id, and by hand'
  Reset-State
  & $claudeScript -Mode reasoning -PayloadJson '{"cwd":"/w"}'
  Expect 'no session id: as before, reasoning' 'reasoning'
  & $claudeScript -Mode classify-stop -PayloadJson '{"cwd":"/w"}'
  Expect '... done' 'done'
  & $claudeScript -Mode idle -PayloadJson '{"cwd":"/w"}'
  Expect '... idle' 'idle'
  Send-Codex 'A' 'UserPromptSubmit' 'a1'
  Send-Claude 'C' 'PreToolUse' 'need_user_action' $ask
  & $claudeScript -Mode reasoning -Force -PayloadJson '{}'
  Expect '-Force by hand (diagnose-mqtt) sends what was asked' 'reasoning'
  & $claudeScript -Mode idle -Force -PayloadJson '{}'
  Expect 'set-idle: idle' 'idle'
  Send-Codex 'B' 'SessionStart'
  Expect '... and every conversation is forgotten' 'idle'
  & $claudeScript -Mode reasoning -DryRun -PayloadJson '{"session_id":"dry"}'
  Check '-DryRun records nothing' (-not ((Get-State 'ai-helper-sessions.txt') -match 'dry')) (Get-State 'ai-helper-sessions.txt')

  Write-Host '=== what the closing paragraph of an answer asks for'
  $closings = @(
    # statements: the words are there, nothing is asked
    @('done', "All 7 hooks still have a trust record, so there's nothing to approve again."),
    @('done', "- **Trust:** nothing to approve again.`n- **PR:** still open and not merged."),
    @('done', 'The hook matched the word "approve" and set `allow_action`.'),
    @('done', 'It no longer matches "should I proceed?" in a quoted text.'),
    @('done', "There's nothing you need to do, and no manual step is required."),
    @('done', "Nobody is waiting for you. You don$([char]0x2019)t need to confirm anything."),
    @('done', 'The update will be applied when you turn on the device.'),
    @('done', 'The permission prompt is handled by the other hook.'),
    @('done', 'Let me know if you want me to add more tests.'),
    @('done', "Should I go on?`n`nAll tests pass."),
    # questions and requests for a permission or a go-ahead
    @('allow_action', 'Should I proceed?'),
    @('allow_action', 'Want me to fix the check and add it to the PR?'),
    @('allow_action', "I can delete the old branch.`nDo you want me to?"),
    @('allow_action', 'Do you want me to, e.g., delete it?'),
    @('allow_action', "Do you want me`nto delete the file?"),
    @('allow_action', '**Can you approve the change?**'),
    @('allow_action', "- Nothing else changed.`n- OK to proceed?"),
    @('allow_action', 'Please confirm before I delete it.'),
    @('allow_action', 'Type "yes" to confirm.'),
    @('allow_action', 'I need your approval to run it.'),
    @('allow_action', 'The change is ready and waiting for your go-ahead.'),
    @('allow_action', 'Once you approve, I will push.'),
    @('allow_action', 'You need to approve the hooks in Codex.'),
    # something the user has to do
    @('need_user_action', 'Please run `esphome upload` and send me the log.'),
    @('need_user_action', 'The board is not answering, so you need to press the button.'),
    @('need_user_action', 'To finish, turn on the device.'),
    @('need_user_action', 'Can you check the wiring?'),
    @('need_user_action', 'A manual step is left: flash the board over USB.')
  )
  foreach ($c in $closings) {
    Reset-State
    Send-Claude 'C' 'Stop' '' @{ last_assistant_message = $c[1] }
    Expect "$($c[0]): $($c[1] -replace '[^ -~]', "'" -replace '\s+', ' ')" $c[0]
  }

  Write-Host '=== replay of the reported problem: Codex Desktop runs hidden threads after each answer'
  Reset-State
  $hidden = @{ transcript_path = $null }
  Send-Codex 'userA' 'UserPromptSubmit' 'a1'
  Send-Codex 'userB' 'UserPromptSubmit' 'b1'
  Send-Codex 'userA' 'Stop' 'a1'
  Send-Codex 'userB' 'Stop' 'b1'
  Expect 'both answers arrived: done' 'done'
  $n = @(Get-Device).Count
  foreach ($h in 'hidden1', 'hidden2') {
    Send-Codex $h 'SessionStart' '' $hidden
    Send-Codex $h 'UserPromptSubmit' "$h-t" $hidden
  }
  Expect 'the hidden threads start and get a prompt: done stays' 'done'
  Send-Codex 'hidden1' 'Interrupt' 'hidden1-t' $hidden
  Send-Codex 'hidden1' 'SessionEnd' '' $hidden
  # hidden2's Interrupt and SessionEnd never arrive (Codex ends them after 3 seconds)
  Check 'they change nothing at all, also when their Interrupt is lost' ((@(Get-Device).Count -eq $n) -and ((Get-Shown) -eq 'done') -and -not ((Get-State 'ai-helper-sessions.txt') -match 'hidden')) (Get-LogTail)
  Check '... and the log names them' ((Get-LogTail 2) -match 'result=ignored reason=hidden_codex_thread') (Get-LogTail 2)
  $env:AI_HELPER_CODEX_EPHEMERAL = 'show'
  Send-Codex 'eph' 'UserPromptSubmit' 'e1' $hidden
  Expect 'AI_HELPER_CODEX_EPHEMERAL=show: they count again' 'reasoning'
  Remove-Item Env:AI_HELPER_CODEX_EPHEMERAL
  Send-Claude 'C2' 'Stop' '' $hidden
  Check 'a missing transcript matters only for Codex' ((Get-State 'ai-helper-sessions.txt') -match 'claude:C2') (Get-State 'ai-helper-sessions.txt')

  Write-Host '=== long tasks and leftovers'
  Reset-State
  Send-Codex 'long' 'UserPromptSubmit' 'l1'
  Step-Time 59 'long'
  Send-Codex 'B' 'SessionStart'
  Expect '59 minutes without a tool call: still reasoning' 'reasoning'
  Send-Codex 'B' 'UserPromptSubmit' 'b1' ; Send-Codex 'B' 'Stop' 'b1'
  Expect '... also when another conversation finishes' 'reasoning'
  Step-Time 2 'long'
  Send-Codex 'B' 'UserPromptSubmit' 'b2' ; Send-Codex 'B' 'Stop' 'b2'
  Expect 'after 60 minutes of silence it no longer hides the others' 'done'
  Reset-State
  $env:AI_HELPER_SESSION_MINUTES = '5'
  Send-Codex 'dead' 'UserPromptSubmit' 'd1'
  Step-Time 6 'dead'
  Send-Codex 'B' 'UserPromptSubmit' 'b1' ; Send-Codex 'B' 'Stop' 'b1'
  Expect 'AI_HELPER_SESSION_MINUTES shortens that' 'done'
  Remove-Item Env:AI_HELPER_SESSION_MINUTES

  Write-Host '=== a device that is down'
  Reset-State
  Send-Codex 'A' 'UserPromptSubmit' 'a1'
  $env:STUB_DOWN = '1'
  Send-Codex 'A' 'Stop' 'a1'
  Check 'the failed send is not recorded as delivered' ((Get-State 'ai-helper-status.txt').Trim() -eq 'done|') (Get-State 'ai-helper-status.txt')
  Check '... but the conversation is recorded as done' ((Get-State 'ai-helper-sessions.txt') -match "codex:A`tdone") (Get-State 'ai-helper-sessions.txt')
  Remove-Item Env:STUB_DOWN
  Send-Codex 'B' 'SessionStart'
  Expect 'the device is back: the next event of anyone sends what holds' 'done'

  Write-Host '=== a hook that is killed while sending (the 3 second limit)'
  Reset-State
  Send-Codex 'A' 'UserPromptSubmit' 'a1'
  $env:STUB_DELAY_MS = '30000'
  $p = Start-Hook $codexScript 'idle' (New-Payload 'A' 'Interrupt' 'a1')
  $deadline = [DateTime]::UtcNow.AddSeconds(30)
  while ([DateTime]::UtcNow -lt $deadline -and (Get-State 'ai-helper-status.txt').Trim() -ne 'idle|') { Start-Sleep -Milliseconds 100 }
  $p.Kill(); $p.WaitForExit()
  Remove-Item Env:STUB_DELAY_MS
  Check 'killed: the interrupt is on record, the device was not told' (((Get-State 'ai-helper-sessions.txt') -match "codex:A`tidle") -and ((Get-Shown) -eq 'reasoning')) "$(Get-State 'ai-helper-sessions.txt') / $(Get-Shown)"
  Send-Codex 'A' 'SessionStart'
  Expect 'the next event delivers it' 'idle'

  Write-Host '=== hooks running side by side'
  Reset-State
  $running = @(1..10 | ForEach-Object { Start-Hook $codexScript 'reasoning' (New-Payload "p$_" 'UserPromptSubmit' "t$_") })
  $bad = Wait-Hooks $running 90
  Check '10 prompts at once: all hooks exit 0 in time, write nothing to stdout' ($bad -eq 0) "$bad of 10 failed"
  $lines = @((Get-State 'ai-helper-sessions.txt') -split "`r?`n" | Where-Object { $_ })
  Check '... no conversation is lost, no line is broken' (($lines.Count -eq 10) -and @($lines | Where-Object { $_.Split("`t").Count -ne 6 }).Count -eq 0) "$($lines.Count) lines"
  Expect '... reasoning' 'reasoning'
  $running = @(1..10 | ForEach-Object { Start-Hook $codexScript 'classify-stop' (New-Payload "p$_" 'Stop' "t$_") })
  $bad = Wait-Hooks $running 90
  Check '10 Stops at once: all exit 0' ($bad -eq 0) "$bad of 10 failed"
  Expect '... and the device ends on done' 'done'
  Check '... with every conversation done' (@((Get-State 'ai-helper-sessions.txt') -split "`r?`n" | Where-Object { $_ -match "`tdone`t" }).Count -eq 10) (Get-State 'ai-helper-sessions.txt')
  Check '... and a log line for each hook' (@((Get-State 'hook.log') -split "`r?`n" | Where-Object { $_ -match 'result=' }).Count -eq 20) (Get-LogTail)
  # How long a hook waits for the table, without relying on load: the lock is held here all along. A hook takes it
  # twice (to record, and to look again after sending), so the time it logs holds two waits.
  function Get-HookMs { if ((Get-LogTail 1) -match ' ms=(\d+)') { return [int]$Matches[1] }; return -1 }
  Reset-State
  New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
  $held = [IO.File]::Open((Join-Path $stateDir 'ai-helper-sessions.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
  try {
    $bad = Wait-Hooks @(Start-Hook $codexScript 'reasoning' (New-Payload 'w' 'UserPromptSubmit' 'w1')) 60
    $normal = Get-HookMs
    Check 'a held lock: a hook waits 5 seconds for it each time, then goes on and records' (($bad -eq 0) -and ($normal -ge 9900) -and ((Get-State 'ai-helper-sessions.txt') -match "codex:w`treasoning")) "$normal ms; $(Get-LogTail 1)"
    $bad = Wait-Hooks @(Start-Hook $codexScript 'idle' (New-Payload 'w' 'Interrupt' 'w1')) 60
    $brief = Get-HookMs
    Check "... Codex's 3 second hooks wait much less, and record too" (($bad -eq 0) -and ($brief -ge 2900) -and ($brief -lt 8000) -and ((Get-State 'ai-helper-sessions.txt') -match "codex:w`tidle")) "$brief ms; $(Get-LogTail 1)"
  } finally { $held.Dispose() }
  # a slow send of an older status arrives after a newer one: the older hook looks again and corrects the device
  Reset-State
  Send-Codex 'A' 'UserPromptSubmit' 'a1'
  $env:STUB_DELAY_MS = '6000'
  $slow = Start-Hook $codexScript 'allow_action' (New-Payload 'A' 'PermissionRequest' 'a1')
  $deadline = [DateTime]::UtcNow.AddSeconds(30)
  while ([DateTime]::UtcNow -lt $deadline -and (Get-State 'ai-helper-status.txt').Trim() -ne 'allow_action|') { Start-Sleep -Milliseconds 100 }
  Remove-Item Env:STUB_DELAY_MS
  Send-Codex 'A' 'PostToolUse' 'a1'
  $bad = Wait-Hooks @($slow) 60
  Check 'a slow, outdated send is followed by the current status' (($bad -eq 0) -and ((Get-Shown) -eq 'reasoning')) "$(Get-Device)"

  Write-Host '=== real transport: nothing answers'
  $realDir = Join-Path $root 'real home'
  $realScript = New-HookFolder $realDir $true
  [IO.File]::WriteAllText((Join-Path $realDir 'hooks.json'), '{"note":"ai-helper-status-sync.ps1"}', $utf8NoBom)
  $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
  $listener.Start()          # connections are accepted by the OS, no answer ever comes
  try {
    $env:AI_HELPER_TRANSPORT = 'http'
    $env:AI_HELPER_WEBHOOK_HOST = "127.0.0.1:$($listener.LocalEndpoint.Port)"
    Reset-State
    $watch = [Diagnostics.Stopwatch]::StartNew()
    & $realScript -Mode idle -PayloadJson (New-Payload 'A' 'Interrupt' 'a1')
    $quick = $watch.Elapsed.TotalSeconds
    Check 'Codex Interrupt gives up on a silent device after 1 second' (($quick -lt 2.5) -and ((Get-LogTail 1) -match 'result=device unreachable')) ("{0:N1} s; {1}" -f $quick, (Get-LogTail 1))
    $watch.Restart()
    & $realScript -Mode reasoning -PayloadJson (New-Payload 'A' 'UserPromptSubmit' 'a2')
    $normal = $watch.Elapsed.TotalSeconds
    Check 'another hook waits 5 seconds, within its 10' (($normal -gt 4) -and ($normal -lt 8)) ("{0:N1} s" -f $normal)
  } finally { $listener.Stop() }
  $env:AI_HELPER_TRANSPORT = 'usb'; $env:AI_HELPER_USB_SERIAL = 'FF:FF:FF:FF:FF:FF'     # no such board, also on a PC with one
  Reset-State
  & $realScript -Mode reasoning -PayloadJson (New-Payload 'A' 'UserPromptSubmit' 'a1')
  Check 'no USB board: recorded, not delivered' (((Get-State 'ai-helper-sessions.txt') -match "codex:A`treasoning") -and ((Get-LogTail 1) -match 'usb: no usb device')) (Get-LogTail 1)
  $env:AI_HELPER_TRANSPORT = 'mqtt'; $env:AI_HELPER_MQTT_CONFIG = Join-Path $root 'no-such-mqtt.json'
  & $realScript -Mode classify-stop -PayloadJson (New-Payload 'A' 'Stop' 'a1')
  Check 'MQTT that cannot be used: recorded, not delivered' (((Get-State 'ai-helper-sessions.txt') -match "codex:A`tdone") -and ((Get-State 'ai-helper-status.txt').Trim() -eq 'done|')) (Get-LogTail 1)

  if ($PSVersionTable.PSEdition -ne 'Core' -and $PsHost -match 'powershell(\.exe)?$') {
    Write-Host '=== Windows PowerShell: a hook loads no module (each one costs about half a second)'
    $env:AI_HELPER_TRANSPORT = 'http'; $env:AI_HELPER_WEBHOOK_HOST = '127.0.0.1:9'
    $command = "& '$realScript' -Mode classify-stop -PayloadJson '{`"session_id`":`"m`",`"last_assistant_message`":`"ok`"}'; (Get-Module).Name -join ','"
    $loaded = [string](& $PsHost -NoProfile -ExecutionPolicy Bypass -Command $command.Replace('"', '\"'))
    Check 'no module after a hook that sends over HTTP' ([string]::IsNullOrWhiteSpace($loaded)) "loaded: $loaded"
  }
}
finally {
  foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n]) }
  if (-not $Keep) { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue } else { Write-Host "sandbox kept: $root" }
}

Write-Host ''
if ($script:fail) { Write-Host "session-test: $($script:fail) of $($script:count) checks failed."; exit 1 }
Write-Host "session-test: all $($script:count) checks passed"
exit 0
