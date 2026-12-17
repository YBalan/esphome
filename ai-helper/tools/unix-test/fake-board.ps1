#!/usr/bin/env pwsh
# The semaphore, for the tests: what the ESP32-C3 does on its USB serial port (protocol: ai-helper-usb-serial.h). socat runs it
# behind a pseudo-terminal (/dev/cu.usbmodem1101). It prints ESPHome-style log lines (no '@') in between, answers every
# command line with a reply that starts with '@', and appends each line it received to /tmp/board-rx.log.
$rxLog = '/tmp/board-rx.log'
$names = @{ idle = 'Idle'; reasoning = 'Reasoning'; done = 'Done'; need_user_action = 'Need User Action'; allow_action = 'Allow Action'; custom1 = 'Custom1'; custom2 = 'Custom2' }
$status = 'Idle'    # what 'get' reports: the last status command, like the firmware's AI Status select
[Console]::Out.WriteLine('[I][logger:171]: noise before the first command')
New-Item -ItemType File -Force -Path '/tmp/board-ready' | Out-Null    # the test starts talking only after this exists

while ($true) {
  $line = [Console]::In.ReadLine()
  if ($null -eq $line) { break }
  $line = $line.TrimEnd("`r")
  Add-Content -LiteralPath $rxLog -Value $line
  [Console]::Out.WriteLine('[D][sensor:099]: log line between replies')
  if ($line -ceq 'ping') { [Console]::Out.WriteLine('@pong 42') }
  elseif ($line -match '^(idle|reasoning|done|need_user_action|allow_action|custom1|custom2)$') { $status = $names[$line]; [Console]::Out.WriteLine('@ok ' + $line) }
  elseif ($line -match '^usage \d{1,3}$') { [Console]::Out.WriteLine('@ok usage') }
  elseif ($line -match '^source .+$') { [Console]::Out.WriteLine('@ok source') }
  elseif ($line -ceq 'get') { [Console]::Out.WriteLine('@status ' + $status) }
  else { [Console]::Out.WriteLine('@err unknown') }
}
