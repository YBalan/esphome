#!/usr/bin/env pwsh
# Test of tools/test-usb-semaphore.ps1 (the "test the real USB semaphore" task) against a stand-in board: no hardware, no COM port.
# The stand-in replaces ai-helper-usb.ps1 (-UsbScript) with two functions that behave like the firmware's line protocol
# (@ok / @pong / @status) and log every line they receive. The script runs in a child process of the same PowerShell edition,
# with sandbox TEMP / HOME, so the test also proves it writes nothing (no hook state, no settings) and ignores AI_HELPER_USB_SERIAL.
# Runs on Windows PowerShell 5.1, PowerShell 7 and in the Linux container (run-all.ps1 step 4).
param([string]$Tools = (Split-Path -Parent $PSScriptRoot))
$ErrorActionPreference = 'Stop'
$script:fail = 0
function Check([string]$name, [bool]$ok, [string]$detail = '') {
  if ($ok) { Write-Host "  ok    $name  $detail" } else { Write-Host "  FAIL  $name  $detail"; $script:fail++ }
}
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows
$psHost = (Get-Process -Id $PID).Path
$script = Join-Path $Tools 'test-usb-semaphore.ps1'
if (-not (Test-Path -LiteralPath $script)) { Write-Host "missing $script"; exit 2 }

$work = Join-Path ([IO.Path]::GetTempPath()) ('usb-seq-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$sandbox = Join-Path $work 'home'
New-Item -ItemType Directory -Force -Path $sandbox | Out-Null
$log = Join-Path $work 'board.log'
$stub = Join-Path $work 'stand-in-usb.ps1'

$stubText = @'
# a fake board that lives in the test process
$script:BoardStatus = 'Idle'
function Write-MockLog([string]$Text) { if ($env:MOCK_LOG) { Add-Content -LiteralPath $env:MOCK_LOG -Value $Text } }
function Find-AiHelperUsbPort { if ($env:MOCK_NO_BOARD) { return $null }; return 'COM99' }
function Send-AiHelperUsb([string[]]$Lines, [int]$TimeoutMs = 1000) {
  if ($env:MOCK_BUSY) { Write-MockLog 'busy'; return @{ ok = $false; detail = 'COM99 busy' } }
  $names = @{ idle = 'Idle'; reasoning = 'Reasoning'; done = 'Done'; need_user_action = 'Need User Action'; allow_action = 'Allow Action' }
  $replies = @()
  foreach ($line in $Lines) {
    Write-MockLog ("{0} serial=[{1}]" -f $line, $env:AI_HELPER_USB_SERIAL)
    if ($line -ceq 'ping') { $replies += '@pong 42' }
    elseif ($line -ceq 'get') {
      # a lone get is the check after a hold: with MOCK_DRIFT the board has gone back to Idle by itself meanwhile
      if ($env:MOCK_DRIFT -and $Lines.Count -eq 1) { $script:BoardStatus = 'Idle' }
      $replies += ('@status ' + $script:BoardStatus)
    } else {
      if ($env:MOCK_THROW -eq $line) { throw 'boom' }
      if ($env:MOCK_FAIL -eq $line) { return @{ ok = $false; detail = 'COM99 no reply' } }
      $script:BoardStatus = if ($env:MOCK_WRONG -eq $line) { 'Idle' } else { $names[$line] }
      $replies += ('@ok ' + $line)
    }
  }
  return @{ ok = $true; detail = 'COM99'; replies = @($replies) }
}
'@
[IO.File]::WriteAllText($stub, $stubText, (New-Object System.Text.UTF8Encoding($false)))

# Runs the script in a child process. $Vars = hashtable of MOCK_* / AI_HELPER_* values for this run; returns exit code, output, lines the board got.
function Invoke-UsbTest([hashtable]$Vars = @{}, [string[]]$ExtraArgs = @(), [string]$UsbScript = $stub) {
  Remove-Item -LiteralPath $log -ErrorAction SilentlyContinue
  $names = @('MOCK_NO_BOARD', 'MOCK_BUSY', 'MOCK_DRIFT', 'MOCK_THROW', 'MOCK_FAIL', 'MOCK_WRONG', 'AI_HELPER_USB_SERIAL', 'AI_HELPER_TRANSPORT')
  $saved = @{}
  foreach ($n in $names) { $saved[$n] = [Environment]::GetEnvironmentVariable($n); [Environment]::SetEnvironmentVariable($n, $null) }
  $savedPlace = @{}
  foreach ($n in 'TEMP', 'TMP', 'TMPDIR', 'HOME', 'USERPROFILE', 'MOCK_LOG') { $savedPlace[$n] = [Environment]::GetEnvironmentVariable($n) }
  try {
    foreach ($k in $Vars.Keys) { [Environment]::SetEnvironmentVariable($k, [string]$Vars[$k]) }
    foreach ($n in 'TEMP', 'TMP', 'TMPDIR', 'HOME', 'USERPROFILE') { [Environment]::SetEnvironmentVariable($n, $sandbox) }
    [Environment]::SetEnvironmentVariable('MOCK_LOG', $log)
    $args2 = @('-NoProfile')
    if ($onWindows) { $args2 += @('-ExecutionPolicy', 'Bypass') }
    $args2 += @('-File', $script, '-UsbScript', $UsbScript) + $ExtraArgs
    Push-Location -LiteralPath $sandbox      # anything PowerShell drops in the current folder lands in the sandbox
    # Windows PowerShell 5.1 turns what a child writes to stderr into a terminating error under 'Stop' (case 8 does that on purpose)
    $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $text = (& $psHost @args2 2>&1 | Out-String); $code = $LASTEXITCODE } finally { $ErrorActionPreference = $eap; Pop-Location }
  } finally {
    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $saved[$n]) }
    foreach ($n in $savedPlace.Keys) { [Environment]::SetEnvironmentVariable($n, $savedPlace[$n]) }
  }
  $got = if (Test-Path -LiteralPath $log) { @(Get-Content -LiteralPath $log) } else { @() }
  return [pscustomobject]@{ Code = $code; Text = $text; Got = $got; Lines = @($got | ForEach-Object { $_ -replace ' serial=\[.*\]$', '' }) }
}

$fast = @('-StepSeconds', '0', '-DoneSeconds', '0', '-FlashSeconds', '0')
$ok6 = 'ping|get|reasoning|get|need_user_action|get|allow_action|get|done|get|idle|get'
try {
  Write-Host "stand-in board, $psHost"

  Write-Host '1. everything works'
  $r = Invoke-UsbTest -ExtraArgs $fast
  Check 'exit 0' ($r.Code -eq 0) ("-> $($r.Code)")
  Check 'the board got ping, then reasoning, need_user_action, allow_action, done and idle in that order, each followed by get' (($r.Lines -join '|') -ceq $ok6) ('-> ' + ($r.Lines -join '|'))
  Check 'says PASS with all 6 checks' ($r.Text -match 'PASS: all 6 checks on COM99') ''
  Check 'names the four steps the user asked for' (($r.Text -match 'Reasoning') -and ($r.Text -match 'User action') -and ($r.Text -match 'Allow permission') -and ($r.Text -match 'Done')) ''

  Write-Host '2. holds: the status is read again after each wait'
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $r = Invoke-UsbTest -ExtraArgs @('-StepSeconds', '1', '-DoneSeconds', '1', '-FlashSeconds', '0')
  $sw.Stop()
  Check 'exit 0 and no warning' (($r.Code -eq 0) -and ($r.Text -notmatch 'warn ')) ("-> $($r.Code)")
  Check 'a lone get after each of the 4 waits' (($r.Lines -join '|') -ceq 'ping|get|reasoning|get|get|need_user_action|get|get|allow_action|get|get|done|get|get|idle|get') ('-> ' + ($r.Lines -join '|'))
  Check 'it really waited (4 x 1 s)' ($sw.Elapsed.TotalSeconds -ge 4) ('-> {0:N1} s' -f $sw.Elapsed.TotalSeconds)

  Write-Host '3. the board goes back to Idle by itself while the script waits (another program, or the Done timer)'
  $r = Invoke-UsbTest -Vars @{ MOCK_DRIFT = '1' } -ExtraArgs @('-StepSeconds', '1', '-DoneSeconds', '1', '-FlashSeconds', '0')
  Check 'warns "status changed while waiting", still exit 0' (($r.Text -match 'status changed while waiting') -and ($r.Code -eq 0)) ("-> $($r.Code)")

  Write-Host '4. no board plugged in'
  $r = Invoke-UsbTest -Vars @{ MOCK_NO_BOARD = '1' } -ExtraArgs $fast
  Check 'exit 2, says so, sent nothing' (($r.Code -eq 2) -and ($r.Text -match 'No ESP32-C3 USB device found') -and ($r.Got.Count -eq 0)) ("-> $($r.Code), $($r.Got.Count) lines sent")

  Write-Host '5. the COM port is held by another program'
  $r = Invoke-UsbTest -Vars @{ MOCK_BUSY = '1' } -ExtraArgs $fast
  Check 'exit 2, tells to close the serial monitor, no status was sent' (($r.Code -eq 2) -and ($r.Text -match 'holds the serial port') -and ($r.Lines -notcontains 'reasoning')) ("-> $($r.Code)")

  Write-Host '6. the board reports the wrong status for one step'
  $r = Invoke-UsbTest -Vars @{ MOCK_WRONG = 'allow_action' } -ExtraArgs $fast
  Check 'exit 1 and the failing step is named' (($r.Code -eq 1) -and ($r.Text -match "FAIL: 1 of 6") -and ($r.Text -match "Allow permission: the board reports 'Idle' instead of 'Allow Action'")) ("-> $($r.Code)")
  Check 'the other steps still ran, Idle was sent at the end' ((($r.Lines -join '|') -ceq $ok6)) ('-> ' + ($r.Lines -join '|'))

  Write-Host '7. one command gets no reply'
  $r = Invoke-UsbTest -Vars @{ MOCK_FAIL = 'need_user_action' } -ExtraArgs $fast
  Check 'exit 1, the next steps still ran' (($r.Code -eq 1) -and ($r.Lines -contains 'allow_action') -and ($r.Lines -contains 'done')) ("-> $($r.Code)")
  Check 'Idle was sent at the end' (($r.Lines | Where-Object { $_ -ceq 'idle' } | Measure-Object).Count -ge 1) ''

  Write-Host '8. an error in the middle of the run (like Ctrl+C): Idle must still be sent'
  $r = Invoke-UsbTest -Vars @{ MOCK_THROW = 'done' } -ExtraArgs $fast
  Check 'the run stops with an error' ($r.Code -ne 0) ("-> $($r.Code)")
  Check 'the last line the board got is idle' (($r.Lines | Select-Object -Last 1) -ceq 'idle') ('-> ' + ($r.Lines -join '|'))
  Check 'says "Idle sent."' ($r.Text -match 'Idle sent\.') ''

  Write-Host '9. isolation'
  $r = Invoke-UsbTest -Vars @{ AI_HELPER_USB_SERIAL = 'AA:BB:CC:DD:EE:FF'; AI_HELPER_TRANSPORT = 'mqtt' } -ExtraArgs $fast
  Check 'AI_HELPER_USB_SERIAL is ignored (the board that is plugged in is tested)' ((@($r.Got | Where-Object { $_ -notmatch 'serial=\[\]$' }).Count -eq 0) -and ($r.Code -eq 0)) ('-> ' + ($r.Got | Select-Object -First 2) -join ' ')
  $r = Invoke-UsbTest -Vars @{ AI_HELPER_USB_SERIAL = 'AA:BB:CC:DD:EE:FF' } -ExtraArgs ($fast + @('-Serial', '34:CD:B0:D1:2E:5C'))
  Check '-Serial reaches the helper for this run' ((@($r.Got | Where-Object { $_ -notmatch 'serial=\[34:CD:B0:D1:2E:5C\]$' }).Count -eq 0) -and ($r.Got.Count -gt 0)) ''
  # PowerShell may keep its own caches in the sandbox home; what must not appear is anything of the AI Helper or its agents
  $left = @(Get-ChildItem -LiteralPath $sandbox -Force -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.FullName -match 'ai-helper|\.claude|\.copilot|\.codex|hook\.log|transport|mqtt\.json' })
  Check 'nothing of the hooks was written (no hook state, log, settings, ~/.ai-helper, agent folders)' ($left.Count -eq 0) ('-> ' + (($left | Select-Object -First 3 | ForEach-Object { $_.FullName }) -join ', '))

  Write-Host '10. a missing helper'
  $r = Invoke-UsbTest -ExtraArgs $fast -UsbScript (Join-Path $work 'nope.ps1')
  Check 'exit 2 with a message' (($r.Code -eq 2) -and ($r.Text -match 'helper is missing')) ("-> $($r.Code)")

  Write-Host '11. the shipped helper returns the board replies (what the script reads)'
  $helper = Join-Path $Tools 'claude-hooks/ai-helper-usb.ps1'
  $text = [IO.File]::ReadAllText($helper)
  Check 'Send-AiHelperUsb adds replies to its result' (($text -match '\$replies\.Add\(\$reply\)') -and ($text -match 'replies = @\(\$replies\)')) ''

  Write-Host '12. after Idle the board stays powered for -FlashSeconds so that it can save Idle to its flash (it writes every 30 s)'
  $defaults = [IO.File]::ReadAllText($script)
  Check 'the default wait is 45 s (a margin over the 30 s flash_write_interval)' ($defaults -match '\[int\]\$FlashSeconds = 45') ''
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $r = Invoke-UsbTest -ExtraArgs @('-StepSeconds', '0', '-DoneSeconds', '0', '-FlashSeconds', '3')
  $sw.Stop()
  Check 'exit 0, it waited at least 3 s, said why and when the board can be unplugged' (($r.Code -eq 0) -and ($sw.Elapsed.TotalSeconds -ge 3) -and ($r.Text -match 'waiting 3 s so that Idle is saved') -and ($r.Text -match 'you can unplug it')) ('-> {0:N1} s' -f $sw.Elapsed.TotalSeconds)
  Check 'the wait comes after the result and sends the board nothing more' (($r.Text.IndexOf('PASS:') -ge 0) -and ($r.Text.IndexOf('PASS:') -lt $r.Text.IndexOf('Keep the board plugged in')) -and (($r.Lines -join '|') -ceq $ok6)) ''
  $r = Invoke-UsbTest -Vars @{ MOCK_FAIL = 'idle' } -ExtraArgs @('-StepSeconds', '0', '-DoneSeconds', '0', '-FlashSeconds', '3')
  Check 'Idle not acknowledged: exit 1 and no "unplug it" promise' (($r.Code -eq 1) -and ($r.Text -notmatch 'you can unplug it') -and ($r.Text -notmatch 'Keep the board plugged in')) ("-> $($r.Code)")
} finally {
  Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:fail) { Write-Host "usb-sequence-test: $($script:fail) check(s) failed."; exit 1 }
Write-Host 'usb-sequence-test: all checks passed.'
