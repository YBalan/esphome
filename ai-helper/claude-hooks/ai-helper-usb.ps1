# USB transport for the AI Helper hook scripts. Dot-sourced by ai-helper-status-sync.ps1 and
# ai-helper-usage-sync.ps1 (Claude Code and Copilot share them), so there is one implementation.
#
# The semaphore on an ESP32-C3 (semaphore-usb-device.yaml) is a COM port on this PC; the commands are one text
# line each (protocol: ai-helper-usb-serial.h). When the port is missing or busy the caller's HTTP webhook is used.
#
# AI_HELPER_TRANSPORT (environment, optional):
#   auto  (default)  USB when a device is plugged in, HTTP webhook only when the USB send failed
#   usb              USB only
#   http             HTTP webhook only (the behaviour before the USB device existed)
#   both             USB and HTTP, e.g. the USB semaphore and the WiFi device both on the desk
# The process environment wins; when it has no value the stored user value is used, so a setx takes effect in
# sessions that are already running.
# AI_HELPER_USB_SERIAL (environment, optional): the board's USB serial number (its MAC, any separators, e.g.
#   34:CD:B0:D1:2E:5C) to use one specific board when several ESP32 boards with native USB are plugged in.
#
# Never writes to stdout (UserPromptSubmit stdout is injected into Claude's context) and never throws.
# Windows PowerShell 5.1 (what the hook commands run); keep this file ASCII.

# VID_303A&PID_1001 is the USB Serial/JTAG block that every ESP32-C3/C6/H2/S3 has; the board shows up as a COM port
# without any driver. Windows lists the CDC part as the "MI_00" child of the composite device; its parent key is named
# after the USB serial number and carries the prefix of the child's instance id.
$script:AiHelperUsbKey = 'VID_303A&PID_1001'

function Get-AiHelperTransport {
  $t = ([string]$env:AI_HELPER_TRANSPORT).Trim().ToLowerInvariant()
  if (-not $t) {
    # A program only sees a variable that was set (setx, install-usb-only.bat) before it started. Hooks are read and run
    # by agent sessions that are already open, so fall back to the stored user value: the setting applies at once.
    try { $t = ([string][Environment]::GetEnvironmentVariable('AI_HELPER_TRANSPORT', 'User')).Trim().ToLowerInvariant() } catch {}
  }
  if ($t -in @('usb', 'http', 'both')) { return $t }
  return 'auto'
}

# True when the last delivery of a status ($Via, as stored by Invoke-AiHelperSend: 'usb', 'http', 'usb+http') already
# covers every device the current transport wants, so the same status need not be sent again. With "both" the HTTP
# device must have got it too (a status that only reached USB is sent again), and a USB device that is not plugged in
# is not waited for. With "auto" either one is enough, except that a status that only reached HTTP is sent again once
# the USB device is there to take it.
function Test-AiHelperDelivered([string]$Via) {
  $usb  = $Via -like '*usb*'
  $http = $Via -like '*http*'
  switch (Get-AiHelperTransport) {
    'http' { return $http }
    'usb'  { return $usb }
    'both' { return ($http -and ($usb -or -not (Find-AiHelperUsbPort))) }
    default { return ($usb -or ($http -and -not (Find-AiHelperUsbPort))) }
  }
}

# Name of the COM port of the plugged-in board, or $null. Plain .NET registry calls: the PowerShell registry
# provider costs about half a second to load, and this runs on every hook.
# The registry keeps the entries of boards that are unplugged, so a port counts only when it exists right now.
function Find-AiHelperUsbPort {
  try {
    $present = [System.IO.Ports.SerialPort]::GetPortNames()
    if (@($present).Count -eq 0) { return $null }
    $enum = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Enum\USB')
    if ($null -eq $enum) { return $null }

    $prefix = $null
    $wanted = ([string]$env:AI_HELPER_USB_SERIAL) -replace '[^0-9A-Fa-f]', ''
    if ($wanted) {
      $parent = $enum.OpenSubKey($script:AiHelperUsbKey)
      if ($null -eq $parent) { return $null }
      foreach ($serial in $parent.GetSubKeyNames()) {
        if ((($serial -replace '[^0-9A-Fa-f]', '') -ieq $wanted)) {
          $instance = $parent.OpenSubKey($serial)
          $prefix = [string]$instance.GetValue('ParentIdPrefix')
        }
      }
      if (-not $prefix) { return $null }
    }

    $cdc = $enum.OpenSubKey($script:AiHelperUsbKey + '&MI_00')
    if ($null -eq $cdc) { return $null }
    foreach ($id in $cdc.GetSubKeyNames()) {
      if ($prefix -and -not $id.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
      $parameters = $cdc.OpenSubKey($id + '\Device Parameters')
      if ($null -eq $parameters) { continue }
      $name = [string]$parameters.GetValue('PortName')
      if ($name -and ($present -contains $name)) { return $name }
    }
  } catch {
    # Discovery is best effort: no port means HTTP.
  }
  return $null
}

# Sends command lines to the board and checks each reply. Returns @{ ok = bool; detail = text }.
# Windows gives a COM port to one process at a time and hooks fire in parallel (Claude and Copilot, parallel
# tool calls), so a named mutex orders them; a port held by a serial monitor, `esphome logs` or a flash is "busy".
function Send-AiHelperUsb([string[]]$Lines, [int]$TimeoutMs = 1000) {
  $port = Find-AiHelperUsbPort
  if (-not $port) { return @{ ok = $false; detail = 'no usb device' } }

  $mutex = New-Object System.Threading.Mutex($false, 'Global\ai-helper-usb-serial')
  $locked = $false
  $sp = $null
  try {
    try { $locked = $mutex.WaitOne($TimeoutMs) } catch [System.Threading.AbandonedMutexException] { $locked = $true }
    if (-not $locked) { return @{ ok = $false; detail = 'busy (another hook)' } }

    $sp = New-Object System.IO.Ports.SerialPort($port, 115200, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
    # The USB Serial/JTAG block resets the chip or enters the bootloader on certain DTR/RTS sequences: never drive them.
    $sp.DtrEnable = $false
    $sp.RtsEnable = $false
    $sp.ReadTimeout = 250
    $sp.WriteTimeout = $TimeoutMs
    $sp.NewLine = "`n"

    $openBy = [DateTime]::UtcNow.AddMilliseconds(500)
    while ($true) {
      try { $sp.Open(); break } catch [UnauthorizedAccessException], [System.IO.IOException] {
        if ([DateTime]::UtcNow -gt $openBy) { return @{ ok = $false; detail = "$port busy" } }
        Start-Sleep -Milliseconds 25
      }
    }

    foreach ($line in $Lines) {
      $sp.DiscardInBuffer()
      $sp.WriteLine($line)
      # ESPHome log lines share the port; the firmware's replies are the lines starting with '@'.
      $reply = $null
      $replyBy = [DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
      while (-not $reply -and [DateTime]::UtcNow -lt $replyBy) {
        try { $text = $sp.ReadLine() } catch [TimeoutException] { continue }
        if ($text.StartsWith('@')) { $reply = $text.Trim() }
      }
      if (-not $reply) { return @{ ok = $false; detail = "$port no reply" } }
      if ($reply -notmatch '^@(ok|pong|status)\b') { return @{ ok = $false; detail = "$port said $reply" } }
    }
    return @{ ok = $true; detail = $port }
  } catch {
    return @{ ok = $false; detail = "$port error: $($_.Exception.Message)" }
  } finally {
    if ($sp) { try { $sp.Close(); $sp.Dispose() } catch {} }
    if ($locked) { try { $mutex.ReleaseMutex() } catch {} }
    $mutex.Dispose()
  }
}

# Delivers one update over the transports AI_HELPER_TRANSPORT asks for. $Http is a script block that returns
# $true when the webhook call worked. Returns @{ sent = bool; via = 'usb'|'http'|'usb+http'|''; why = text }.
function Invoke-AiHelperSend([string[]]$UsbLines, [scriptblock]$Http) {
  $mode = Get-AiHelperTransport
  $via = New-Object System.Collections.Generic.List[string]
  $why = New-Object System.Collections.Generic.List[string]

  if ($mode -ne 'http') {
    $usb = Send-AiHelperUsb -Lines $UsbLines
    if ($usb.ok) { $via.Add('usb') } else { $why.Add("usb: $($usb.detail)") }
  }

  if ($mode -eq 'http' -or $mode -eq 'both' -or ($mode -eq 'auto' -and $via.Count -eq 0)) {
    $httpOk = $false
    try { $httpOk = [bool](& $Http) } catch {}
    if ($httpOk) { $via.Add('http') } else { $why.Add('http: unreachable') }
  }

  return @{ sent = ($via.Count -gt 0); via = ($via -join '+'); why = ($why -join '; ') }
}
