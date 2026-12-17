# The REAL USB transport (ai-helper-usb.ps1 of the package under test) against the fake semaphore behind a pseudo-terminal, with
# the macOS code path forced on: the fake /usr/sbin/ioreg (fixtures/ioreg-board.txt) names /dev/cu.usbmodem1101 as the board's port.
# Run-all.ps1 starts socat + fake-board.ps1 first. What the board received is read back from its log.
param([Parameter(Mandatory)][string]$UsbScript, [string]$RxLog = '/tmp/board-rx.log')
$ErrorActionPreference = 'Stop'
$script:fail = 0
function Check([string]$name, [bool]$ok, [string]$detail = '') {
  if ($ok) { Write-Host "  ok    $name  $detail" } else { Write-Host "  FAIL  $name  $detail"; $script:fail++ }
}
. $UsbScript
$script:AiHelperWindows = $false
$script:AiHelperMac = $true

Write-Host 'fake board on /dev/cu.usbmodem1101, macOS discovery path'
$port = Find-AiHelperUsbPort
Check 'Find-AiHelperUsbPort (ioreg) finds the board' ($port -eq '/dev/cu.usbmodem1101') "-> $port"

$r = Send-AiHelperUsb -Lines 'ping'
Check 'ping is answered (@pong)' ($r.ok -eq $true) ('-> ' + $r.detail)

$lines = @('usage 42', 'source Claude Code', 'reasoning', 'need_user_action', 'allow_action', 'done', 'idle')
$r = Send-AiHelperUsb -Lines $lines
Check 'the 7 usage/source/status lines are acknowledged (@ok); log lines in between are skipped' ($r.ok -eq $true) ('-> ' + $r.detail)

$sw = [Diagnostics.Stopwatch]::StartNew()
$okCount = 0
for ($i = 0; $i -lt 40; $i++) { if ((Send-AiHelperUsb -Lines 'ping').ok) { $okCount++ } }
$sw.Stop()
Check '40 open / send / close cycles in a row' ($okCount -eq 40) ('-> {0}/40 ok, {1:N0} ms each' -f $okCount, ($sw.ElapsedMilliseconds / 40))

$env:AI_HELPER_USB_SERIAL = 'FF:FF:FF:FF:FF:FF'
$r = Send-AiHelperUsb -Lines 'ping'
Check 'AI_HELPER_USB_SERIAL of another board: no device' (($r.ok -eq $false) -and ($r.detail -eq 'no usb device')) ('-> ' + $r.detail)
$env:AI_HELPER_USB_SERIAL = '34:CD:B0:D1:2E:5C'
$r = Send-AiHelperUsb -Lines 'ping'
Check 'AI_HELPER_USB_SERIAL of this board: ok' ($r.ok -eq $true) ('-> ' + $r.detail)
$env:AI_HELPER_USB_SERIAL = ''

Write-Host ''
$rx = @(Get-Content -LiteralPath $RxLog)
Check 'the board received the ping and the 7 lines, in order, first' ((($rx | Select-Object -First 8) -join '|') -ceq 'ping|usage 42|source Claude Code|reasoning|need_user_action|allow_action|done|idle') ''
Check 'the board received exactly 1 + 7 + 40 + 1 lines (nothing lost, nothing sent twice)' ($rx.Count -eq 49) ('-> ' + $rx.Count)
Check 'no received line has a CR or a control character' (@($rx | Where-Object { $_ -match '[\x00-\x1F]' }).Count -eq 0) ''

# what tools/test-usb-semaphore.ps1 relies on: the board's replies come back to the caller, and get reports the last status
$r = Send-AiHelperUsb -Lines @('need_user_action', 'get')
Check 'the replies are returned: "@ok need_user_action", then "@status Need User Action"' (($r.ok -eq $true) -and ((@($r.replies) -join '|') -ceq '@ok need_user_action|@status Need User Action')) ('-> ' + (@($r.replies) -join '|'))
$r = Send-AiHelperUsb -Lines @('ping', 'idle', 'get')
Check 'ping, idle, get in one session: "@pong ...", "@ok idle", "@status Idle"' (($r.ok -eq $true) -and ((@($r.replies) -join '|') -ceq '@pong 42|@ok idle|@status Idle')) ('-> ' + (@($r.replies) -join '|'))

# last: the board is "unplugged" (ioreg still lists it, the device node is gone)
Remove-Item -LiteralPath $port -Force -ErrorAction SilentlyContinue
$r = Send-AiHelperUsb -Lines 'ping'
Check 'the device node gone: "no usb device", no exception' (($r.ok -eq $false) -and ($r.detail -eq 'no usb device')) ('-> ' + $r.detail)

if ($script:fail) { Write-Host "board-harness: $($script:fail) check(s) failed."; exit 1 }
Write-Host 'board-harness: all passed'
exit 0
