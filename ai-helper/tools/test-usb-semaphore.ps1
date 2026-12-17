#!/usr/bin/env pwsh
<#
Isolated test of an assembled USB semaphore (the ESP32-C3 build, semaphore-usb-device.yaml) that is plugged into THIS computer.
Plug in one board, run it, watch the light and listen to the buzzer:

  Reasoning -> User action (need_user_action) -> Allow permission (allow_action)   each for -StepSeconds (default 5)
  Done                                                                             for -DoneSeconds (default 60)
  Idle, then -FlashSeconds (default 45) of waiting with the board still powered

  VS Code task: "AI Helper: test the USB semaphore (Reasoning, User action, Allow, Done, Idle after 1 min)"
  powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\tools\test-usb-semaphore.ps1 [-StepSeconds 5] [-DoneSeconds 60] [-FlashSeconds 45] [-Serial 34:CD:B0:D1:2E:5C]
  pwsh -NoProfile -File ai-helper/tools/test-usb-semaphore.ps1                  (macOS / Linux)

Isolated: it talks to the board's serial port and to nothing else. It does not run the agent hooks, does not read or write
their settings, state or log, does not use AI_HELPER_TRANSPORT / AI_HELPER_MQTT_CONFIG / AI_HELPER_WEBHOOK_HOST and sends
nothing over WiFi or MQTT, so it works on a computer with no hooks installed and tests the cable, the firmware, the LEDs and
the buzzer of exactly the board that is plugged in. AI_HELPER_USB_SERIAL is ignored for the run (it would pin the test to one
board); with several boards plugged in the first one found is used, or give its USB serial number (the MAC) with -Serial.

For each status it sends the command, checks that the board acknowledges it (@ok ...) and asks it what it now shows (get ->
@status ...). What the script cannot see is the light and the buzzer: they are yours to judge (the board's own blue LED also
blinks on every command). Idle is always sent at the end, also when a step failed or you pressed Ctrl+C.

The board keeps its status in flash (the AI Status select is restored at boot) but writes changes only every 30 s
(preferences: flash_write_interval in ai-helper-common.yaml). Unplugged right after the test it could come back on Done.
So once Idle is acknowledged the script waits -FlashSeconds (45, a margin over the 30 s) with the board still powered, and
says when it is safe to unplug. -FlashSeconds 0 skips the wait. It cannot read the flash, the wait is the guarantee.

Close agents that use the board while testing: their hooks drive the same light and would change it in between (the script
then warns "status changed while waiting"). The hooks remember the last status they sent; if an agent was running, its next
repeat of that status may be skipped as "unchanged": tools/set-idle.ps1 puts both back in step.
The COM port belongs to one program at a time: close any serial monitor and "esphome logs --device COMx" first.

Exit code: 0 = every check passed, 1 = the board answered but a check failed, 2 = no board found or it did not answer.
-UsbScript is for the repository's own tests (another ai-helper-usb.ps1, or a stand-in for the board).
Runs on Windows PowerShell 5.1 and PowerShell 7 (Windows, macOS, Linux). Keep this file ASCII.
#>
param(
  [ValidateRange(0, 600)][int]$StepSeconds = 5,
  [ValidateRange(0, 3600)][int]$DoneSeconds = 60,
  [ValidateRange(0, 600)][int]$FlashSeconds = 45,
  [string]$Serial = '',
  [string]$UsbScript = ''
)

$ErrorActionPreference = 'Stop'
if (-not $UsbScript) { $UsbScript = Join-Path $PSScriptRoot 'claude-hooks/ai-helper-usb.ps1' }
if (-not (Test-Path -LiteralPath $UsbScript)) {
  Write-Host "The USB helper is missing: $UsbScript (it is part of the hook files: tools/claude-hooks/ai-helper-usb.ps1)."
  exit 2
}
. $UsbScript

# the statuses, in the order the user asked for; Option is what the board reports back for 'get'
$steps = @(
  @{ Name = 'Reasoning';        Verb = 'reasoning';        Option = 'Reasoning';        Seconds = $StepSeconds },
  @{ Name = 'User action';      Verb = 'need_user_action'; Option = 'Need User Action'; Seconds = $StepSeconds },
  @{ Name = 'Allow permission'; Verb = 'allow_action';     Option = 'Allow Action';     Seconds = $StepSeconds },
  @{ Name = 'Done';             Verb = 'done';             Option = 'Done';             Seconds = $DoneSeconds }
)

$script:results = New-Object System.Collections.Generic.List[object]
$script:warnings = New-Object System.Collections.Generic.List[string]
function Add-Result([string]$Name, [bool]$Ok, [string]$Detail) {
  $script:results.Add([pscustomobject]@{ Name = $Name; Ok = $Ok; Detail = $Detail })
  if ($Ok) { Write-Host ("  ok    {0}" -f $Detail) } else { Write-Host ("  FAIL  {0}" -f $Detail) }
}

# Sends the command and asks the board for its status in the same port session. Returns the status it reports, or $null
# (then $script:lastError says why).
$script:lastError = ''
function Set-BoardStatus([string]$Verb) {
  $r = Send-AiHelperUsb -Lines @($Verb, 'get') -TimeoutMs 2000
  if (-not $r.ok) { $script:lastError = [string]$r.detail; return $null }
  $replies = @($r.replies)
  if ($replies.Count -lt 2 -or $replies[0] -cne "@ok $Verb") { $script:lastError = 'unexpected reply: ' + ($replies -join ' | '); return $null }
  if ($replies[1] -notmatch '^@status\s+(.+?)\s*$') { $script:lastError = 'unexpected reply to get: ' + $replies[1]; return $null }
  return $Matches[1]
}
function Get-BoardStatus {
  $r = Send-AiHelperUsb -Lines @('get') -TimeoutMs 2000
  if ($r.ok -and @($r.replies).Count -ge 1 -and ([string]@($r.replies)[0]) -match '^@status\s+(.+?)\s*$') { return $Matches[1] }
  return $null
}

# Waits, for the long waits with a note every 10 s so the window does not look frozen.
function Wait-Hold([int]$Seconds, [bool]$Countdown, [string]$What = 'to Idle') {
  for ($left = $Seconds; $left -gt 0; $left--) {
    if ($Countdown -and $left -ne $Seconds -and ($left % 10) -eq 0) { Write-Host ("        {0} s {1}" -f $left, $What) }
    Start-Sleep -Seconds 1
  }
}

$savedSerial = $env:AI_HELPER_USB_SERIAL
$env:AI_HELPER_USB_SERIAL = $Serial
$moved = $false          # the board was told to leave Idle: Idle must be sent again before we stop
$idleConfirmed = $false
$exitCode = 0
try {
  do {
    Write-Host '=== AI Helper USB semaphore test (isolated: only the board on the serial port is used)'
    $port = Find-AiHelperUsbPort
    if (-not $port) {
      Write-Host 'No ESP32-C3 USB device found (USB id 303A:1001 appears as a COM port).'
      Write-Host 'Plug the board in with a data cable (not a charge-only one) and try again; give it a few seconds after plugging.'
      if ($Serial) { Write-Host "No board with the USB serial number $Serial was found; try without -Serial." }
      $exitCode = 2
      break
    }
    $hello = Send-AiHelperUsb -Lines @('ping', 'get') -TimeoutMs 2000
    if (-not $hello.ok) {
      Write-Host ("The board on $port did not answer: " + $hello.detail)
      if ($hello.detail -match 'busy') { Write-Host 'Another program holds the serial port: close the serial monitor, "esphome logs --device COMx" or the flasher.' }
      else { Write-Host 'Is it running the USB semaphore firmware (semaphore-usb-device.yaml, flashed over USB)? Unplug it, plug it in again and wait 5 s.' }
      $exitCode = 2
      break
    }
    $replies = @($hello.replies)
    $uptime = if ($replies.Count -ge 1 -and $replies[0] -match '^@pong\s+(\d+)') { $Matches[1] } else { '?' }
    $was = if ($replies.Count -ge 2 -and $replies[1] -match '^@status\s+(.+?)\s*$') { $Matches[1] } else { '?' }
    Write-Host ("Board found on {0}: it answers (up {1} s), showing {2}." -f $hello.detail, $uptime, $was)
    $total = (3 * $StepSeconds) + $DoneSeconds + $FlashSeconds
    Write-Host ("Plan: Reasoning, User action, Allow permission {0} s each, then Done for {1} s, then Idle and {2} s more so that the board saves it to its flash (about {3} s in all). Watch the light, listen to the buzzer." -f $StepSeconds, $DoneSeconds, $FlashSeconds, $total)
    Write-Host 'Do not use an agent that drives this board meanwhile, and keep other programs off its COM port.'
    Write-Host ''
    Add-Result 'ping' $true ("ping answered on {0} (up {1} s)" -f $hello.detail, $uptime)

    $number = 0
    foreach ($step in $steps) {
      $number++
      Write-Host ("[{0}/{1}] {2}  (command '{3}')" -f $number, $steps.Count, $step.Name, $step.Verb)
      $moved = $true
      $shown = Set-BoardStatus $step.Verb
      if ($null -eq $shown) { Add-Result $step.Name $false ("{0}: {1}" -f $step.Name, $script:lastError); continue }
      if ($shown -cne $step.Option) { Add-Result $step.Name $false ("{0}: the board reports '{1}' instead of '{2}'" -f $step.Name, $shown, $step.Option); continue }
      Add-Result $step.Name $true ("{0}: acknowledged, the board reports '{1}'" -f $step.Name, $shown)

      Wait-Hold $step.Seconds ($step.Verb -eq 'done' -and $step.Seconds -ge 20)
      if ($step.Seconds -gt 0) {
        $now = Get-BoardStatus
        if ($null -ne $now -and $now -cne $step.Option) {
          $script:warnings.Add(("{0}: the status changed to '{1}' while waiting (another program drives the board, or its Done Auto Idle timer is shorter than {2} s)" -f $step.Name, $now, $step.Seconds))
          Write-Host ("  warn  status changed while waiting: now '{0}'" -f $now)
        }
      }
    }

    Write-Host ("[{0}/{0}] Idle  (command 'idle')" -f ($steps.Count + 1))
    $shown = Set-BoardStatus 'idle'
    if ($null -eq $shown) { Add-Result 'Idle' $false ("Idle: " + $script:lastError) }
    elseif ($shown -cne 'Idle') { Add-Result 'Idle' $false ("Idle: the board reports '{0}' instead of 'Idle'" -f $shown) }
    else { $idleConfirmed = $true; Add-Result 'Idle' $true "Idle: acknowledged, the board reports 'Idle'" }

    Write-Host ''
    Write-Host '=== Result'
    foreach ($w in $script:warnings) { Write-Host "  warn  $w" }
    $failed = @($script:results | Where-Object { -not $_.Ok })
    if ($failed.Count -eq 0) {
      Write-Host ("PASS: all {0} checks on {1}. The board took every command and reported the right status." -f $script:results.Count, $port)
      Write-Host 'The light and the buzzer are for you to judge: did each step change the light (and beep) as configured? If one did not, check the LED wiring and the colour / LED / buzzer settings on the device web page.'
    } else {
      Write-Host ("FAIL: {0} of {1} checks failed:" -f $failed.Count, $script:results.Count)
      foreach ($f in $failed) { Write-Host ("  - " + $f.Detail) }
      $exitCode = 1
    }

    # The status is restored from flash at boot and the board writes changes to flash only every 30 s: unplugged now, it could
    # come back on Done. Idle was acknowledged, so give it the time (the board must stay powered, which the USB cable does).
    if ($idleConfirmed -and $FlashSeconds -gt 0) {
      Write-Host ''
      Write-Host ("Keep the board plugged in: waiting {0} s so that Idle is saved to its flash (it writes changes every 30 s)." -f $FlashSeconds)
      Wait-Hold $FlashSeconds ($FlashSeconds -ge 20) 'until Idle is saved'
      Write-Host 'Done: the board has had the time to save Idle, you can unplug it.'
    }
  } while ($false)
} finally {
  # Never leave the board on Reasoning / Done: after a failed step, an error or Ctrl+C the light goes back to Idle.
  if ($moved -and -not $idleConfirmed) {
    try { $r = Send-AiHelperUsb -Lines @('idle') -TimeoutMs 2000; if ($r.ok) { Write-Host 'Idle sent.' } else { Write-Host ('Could not send Idle: ' + $r.detail) } } catch {}
  }
  $env:AI_HELPER_USB_SERIAL = $savedSerial
}
exit $exitCode
