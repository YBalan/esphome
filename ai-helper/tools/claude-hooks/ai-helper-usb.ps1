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
#   mqtt             MQTT only: every command is published to an MQTT broker (config: ~/.ai-helper/mqtt.json, written by
#                    install-mqtt) and a semaphore that is subscribed to it
#                    (semaphore-mqtt-device.yaml) shows it. For a machine without the device, e.g. an AWS WorkSpace.
#                    Neither USB nor HTTP is tried. A broker that fails (unreachable, login refused) is not tried again for
#                    30 seconds: hooks run synchronously and PostToolUse fires on every tool call.
# The process environment wins; when it has no value the stored value is used, so a change takes effect in sessions that
# are already running: on Windows the stored user variable (setx), on every OS the first line of ~/.ai-helper/transport.
# AI_HELPER_WEBHOOK_HOST (environment, optional): where the WiFi semaphore's web server is, for the HTTP webhook: an IP address or
#   a name, with ":port" if it is not 80 (192.168.1.50, ai-semaphore.local). Same order as the transport: the process
#   environment, on Windows the stored user variable, the first line of ~/.ai-helper/webhook (written by install-webhook),
#   else 172.16.1.15, the address these scripts always used. Anything that is not a plain host[:port] is ignored.
# AI_HELPER_MQTT_CONFIG (environment, optional): path of the MQTT settings file, default ~/.ai-helper/mqtt.json
#   {"host":"...","port":8883,"username":"...","password":"<see below>","base":"ai-helper/<id>"}
#   password: on Windows the hex of a DPAPI blob for this user (ConvertTo-AiHelperProtectedText), useless on another PC or
#   user; on macOS/Linux "plain:<text>" in a file only its owner can read (mode 600), written by install-mqtt.
#   Optional: "transport":"wss" (MQTT over WebSocket, default port 8084, "wsPath":"/mqtt") for networks that block 8883.
# AI_HELPER_USB_SERIAL (environment, optional): the board's USB serial number (its MAC, any separators, e.g.
#   34:CD:B0:D1:2E:5C) to use one specific board when several ESP32 boards with native USB are plugged in.
#
# Never writes to stdout (UserPromptSubmit stdout is injected into Claude's context) and never throws.
# Runs on Windows PowerShell 5.1 (what the Windows hook commands run) and on PowerShell 7 (pwsh) on Windows, macOS and
# Linux. Keep this file ASCII and use no PowerShell 7-only syntax.

# Platform helpers. $IsWindows exists only in PowerShell 6+; Windows PowerShell 5.1 is always Windows.
$script:AiHelperWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows
$script:AiHelperMac = (-not $script:AiHelperWindows) -and [bool]$IsMacOS

function Get-AiHelperHome {
  if ($env:USERPROFILE) { return $env:USERPROFILE }
  if ($env:HOME) { return $env:HOME }
  return [Environment]::GetFolderPath('UserProfile')
}

# Where the hooks keep their state, log and caches. Windows: %TEMP%, which is private to the user. macOS/Linux: NOT /tmp
# (shared by every account, so another user could pre-create the directory with symlinks to files of the hook user) but
# ~/.ai-helper/state, created with mode 700.
function Get-AiHelperTempDir {
  if ($script:AiHelperWindows) {
    if ($env:TEMP) { return $env:TEMP }
    return [IO.Path]::GetTempPath()
  }
  $parent = Get-AiHelperDataDir
  $dir = Join-Path $parent 'state'
  try {
    foreach ($d in @($parent, $dir)) {
      if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null; Set-AiHelperPrivateFile $d $true }
    }
  } catch {}
  return $dir
}

# The functions on the way of every hook call .NET rather than cmdlets: see ConvertFrom-HookJson in the status script.
function Get-AiHelperDataDir { [IO.Path]::Combine((Get-AiHelperHome), '.ai-helper') }

# VID_303A&PID_1001 is the USB Serial/JTAG block that every ESP32-C3/C6/H2/S3 has; the board shows up as a COM port
# without any driver. Windows lists the CDC part as the "MI_00" child of the composite device; its parent key is named
# after the USB serial number and carries the prefix of the child's instance id.
$script:AiHelperUsbKey = 'VID_303A&PID_1001'

function Get-AiHelperTransport {
  $t = ([string]$env:AI_HELPER_TRANSPORT).Trim().ToLowerInvariant()
  if (-not $t -and $script:AiHelperWindows) {
    # A program only sees a variable that was set (setx, install-usb) before it started. Hooks are read and run
    # by agent sessions that are already open, so fall back to the stored user value: the setting applies at once.
    try { $t = ([string][Environment]::GetEnvironmentVariable('AI_HELPER_TRANSPORT', 'User')).Trim().ToLowerInvariant() } catch {}
  }
  if (-not $t) {
    # Every OS (the only stored setting on macOS/Linux): the first line of ~/.ai-helper/transport.
    try {
      $file = [IO.Path]::Combine((Get-AiHelperDataDir), 'transport')
      if ([IO.File]::Exists($file)) { foreach ($line in [IO.File]::ReadLines($file)) { $t = $line.Trim().ToLowerInvariant(); break } }
    } catch {}
  }
  if ($t -in @('usb', 'http', 'both', 'mqtt')) { return $t }
  return 'auto'
}

# The address of the WiFi semaphore for the HTTP webhook (see AI_HELPER_WEBHOOK_HOST above). ConvertTo-AiHelperWebhookHost
# turns what a person typed (http://192.168.1.50/, 192.168.1.50:8080, ai-semaphore.local) into host[:port], or $null when it
# is not a plain host name / address: the value ends up in a URL, so nothing else (a path, a query, a user@) gets through.
$script:AiHelperDefaultWebhookHost = '172.16.1.15'
function ConvertTo-AiHelperWebhookHost([string]$Text) {
  $t = ([string]$Text).Trim() -replace '^[Hh][Tt][Tt][Pp]://', '' -replace '/+$', ''
  if ($t -match '^[A-Za-z0-9]([A-Za-z0-9.-]{0,250}[A-Za-z0-9])?(:[0-9]{1,5})?$') {
    if ($t -match ':([0-9]+)$' -and [int]$Matches[1] -gt 65535) { return $null }
    return $t
  }
  return $null
}

function Get-AiHelperWebhookHost {
  $candidates = [System.Collections.Generic.List[string]]::new()
  $candidates.Add([string]$env:AI_HELPER_WEBHOOK_HOST)
  if ($script:AiHelperWindows) {
    try { $candidates.Add([string][Environment]::GetEnvironmentVariable('AI_HELPER_WEBHOOK_HOST', 'User')) } catch {}
  }
  try {
    $file = [IO.Path]::Combine((Get-AiHelperDataDir), 'webhook')
    if ([IO.File]::Exists($file)) { foreach ($line in [IO.File]::ReadLines($file)) { $candidates.Add($line); break } }
  } catch {}
  foreach ($c in $candidates) {
    $h = ConvertTo-AiHelperWebhookHost $c
    if ($h) { return $h }
  }
  return $script:AiHelperDefaultWebhookHost
}

# True when the last delivery of a status ($Via, as stored by Invoke-AiHelperSend: 'usb', 'http', 'usb+http') already
# covers every device the current transport wants, so the same status need not be sent again. With "both" the HTTP
# device must have got it too (a status that only reached USB is sent again), and a USB device that is not plugged in
# is not waited for. With "auto" either one is enough, except that a status that only reached HTTP is sent again once
# the USB device is there to take it. With "mqtt" a repeat is never skipped here: the retained status on the broker can
# have been changed since (by the board itself, or by an agent on another machine under the same topic base), so each
# hook publishes, and Send-AiHelperMqtt only coalesces a burst of identical updates (see there).
function Test-AiHelperDelivered([string]$Via) {
  $usb  = $Via -like '*usb*'
  $http = $Via -like '*http*'
  switch (Get-AiHelperTransport) {
    'mqtt' { return $false }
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
  if (-not $script:AiHelperWindows) { return Find-AiHelperUsbPortUnix }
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

# macOS: the board is /dev/cu.usbmodem*. Walks the text of `ioreg -p IOService -l -w0` (the IOUSB plane does not hold the
# serial-port nodes on recent macOS versions; IOService has the USB device with its IOCalloutDevice below it; a tree: each node prints its properties,
# then its children, and `+-o` marks a node) and returns the IOCalloutDevice below the USB device with VID 0x303A / PID
# 0x1001 (decimal 12346 / 4097), or $null. With $Wanted (hex digits of the USB serial number) only that board counts.
function ConvertFrom-AiHelperIoreg([string[]]$Lines, [string]$Wanted) {
  $matchDepth = -1; $vid = $false; $prod = $false; $serialOk = $true; $found = $null; $nodeDepth = -1
  foreach ($line in $Lines) {
    $m = [regex]::Match($line, '\+-o ')
    if ($m.Success) {
      $nodeDepth = $m.Index
      if ($matchDepth -ge 0 -and $nodeDepth -le $matchDepth) { $matchDepth = -1 }   # left the matched device's subtree
      if ($matchDepth -lt 0) { $vid = $false; $prod = $false; $serialOk = (-not $Wanted) }
      continue
    }
    if ($line -match '"USB Serial Number"\s*=\s*"([^"]*)"') {
      if ($Wanted) { $serialOk = ((($Matches[1]) -replace '[^0-9A-Fa-f]', '') -ieq $Wanted) }
    }
    if ($matchDepth -lt 0) {
      if ($line -match '"idVendor"\s*=\s*12346\b') { $vid = $true }
      if ($line -match '"idProduct"\s*=\s*4097\b') { $prod = $true }
      if ($vid -and $prod) { $matchDepth = $nodeDepth }
    } elseif ($serialOk -and $line -match '"IOCalloutDevice"\s*=\s*"(/dev/cu\.[^"]+)"') {
      if (-not $found) { $found = $Matches[1] }
    }
  }
  return $found
}
# macOS and Linux: the port of the plugged-in board, or $null (discovery is best effort, no port means HTTP).
function Find-AiHelperUsbPortUnix {
  try {
    $wanted = ([string]$env:AI_HELPER_USB_SERIAL) -replace '[^0-9A-Fa-f]', ''
    if ($script:AiHelperMac) {
      if (-not (Test-Path -LiteralPath '/usr/sbin/ioreg')) { return $null }
      $lines = @(& /usr/sbin/ioreg -p IOService -l -w0 2>$null)
      $port = ConvertFrom-AiHelperIoreg $lines $wanted
      if ($port -and (Test-Path -LiteralPath $port)) { return $port }
      return $null
    }
    # Linux: /dev/ttyACMn -> /sys/class/tty/ttyACMn/device (the USB interface); its parent is the USB device.
    foreach ($dev in @(Get-ChildItem -Path '/dev' -Filter 'ttyACM*' -ErrorAction SilentlyContinue | Sort-Object Name)) {
      $iface = [string](& readlink -f "/sys/class/tty/$($dev.Name)/device" 2>$null)
      if (-not $iface) { continue }
      $usbDir = Split-Path -Parent $iface
      $vendor = (Get-Content -LiteralPath (Join-Path $usbDir 'idVendor') -ErrorAction SilentlyContinue | Select-Object -First 1)
      $product = (Get-Content -LiteralPath (Join-Path $usbDir 'idProduct') -ErrorAction SilentlyContinue | Select-Object -First 1)
      if (([string]$vendor).Trim() -ine '303a' -or ([string]$product).Trim() -ine '1001') { continue }
      if ($wanted) {
        $serial = [string](Get-Content -LiteralPath (Join-Path $usbDir 'serial') -ErrorAction SilentlyContinue | Select-Object -First 1)
        if (($serial -replace '[^0-9A-Fa-f]', '') -ine $wanted) { continue }
      }
      return $dev.FullName
    }
  } catch {}
  return $null
}

# Sends command lines to the board and checks each reply. Returns @{ ok = bool; detail = text; replies = string[] (when ok) }.
# Windows gives a COM port to one process at a time and hooks fire in parallel (Claude and Copilot, parallel
# tool calls), so a named mutex orders them; a port held by a serial monitor, `esphome logs` or a flash is "busy".
function Send-AiHelperUsb([string[]]$Lines, [int]$TimeoutMs = 1000) {
  $port = Find-AiHelperUsbPort
  if (-not $port) { return @{ ok = $false; detail = 'no usb device' } }

  $mutex = [System.Threading.Mutex]::new($false, 'Global\ai-helper-usb-serial')
  $locked = $false
  $sp = $null
  try {
    try { $locked = $mutex.WaitOne($TimeoutMs) } catch [System.Threading.AbandonedMutexException] { $locked = $true }
    if (-not $locked) { return @{ ok = $false; detail = 'busy (another hook)' } }

    $sp = [System.IO.Ports.SerialPort]::new($port, 115200, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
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

    $replies = [System.Collections.Generic.List[string]]::new()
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
      $replies.Add($reply)
    }
    # replies: the board's answer to each line, in order ('@ok done', '@pong 42', '@status Idle'); the hooks ignore it,
    # tools/test-usb-semaphore.ps1 checks it.
    return @{ ok = $true; detail = $port; replies = @($replies) }
  } catch {
    return @{ ok = $false; detail = "$port error: $($_.Exception.Message)" }
  } finally {
    if ($sp) { try { $sp.Close(); $sp.Dispose() } catch {} }
    if ($locked) { try { $mutex.ReleaseMutex() } catch {} }
    $mutex.Dispose()
  }
}

# ---- MQTT transport (no dependencies: a minimal MQTT 3.1.1 publisher over TLS, or over WebSocket) ---------------------

# The password is protected with Windows DPAPI (this user, this machine). It uses the .NET class directly, NOT
# ConvertTo-/ConvertFrom-SecureString: when an agent is started from PowerShell 7, the hook's Windows PowerShell 5.1 inherits
# PowerShell 7's PSModulePath, loads the wrong Microsoft.PowerShell.Security module and those cmdlets fail. The text format
# (hex of the DPAPI blob of the UTF-16 password) is the one ConvertFrom-SecureString writes, so older files still work.
function ConvertTo-AiHelperProtectedText([string]$Plain) {
  # No DPAPI outside Windows: the settings file is then protected by its permissions (mode 600, see Set-AiHelperPrivateFile).
  if (-not $script:AiHelperWindows) { return 'plain:' + $Plain }
  Add-Type -AssemblyName System.Security
  $bytes = [Text.Encoding]::Unicode.GetBytes($Plain)
  $blob = [System.Security.Cryptography.ProtectedData]::Protect($bytes, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
  return (($blob | ForEach-Object { $_.ToString('x2') }) -join '')
}

function ConvertFrom-AiHelperProtectedText([string]$Hex) {
  if ($Hex.StartsWith('plain:')) { return $Hex.Substring(6) }
  if (-not $script:AiHelperWindows) { throw 'the password in this file is encrypted for Windows; run install-mqtt again on this machine' }
  Add-Type -AssemblyName System.Security
  $blob = New-Object byte[] ($Hex.Length / 2)
  for ($i = 0; $i -lt $blob.Length; $i++) { $blob[$i] = [Convert]::ToByte($Hex.Substring(2 * $i, 2), 16) }
  $bytes = [System.Security.Cryptography.ProtectedData]::Unprotect($blob, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
  return [Text.Encoding]::Unicode.GetString($bytes)
}

# macOS/Linux: only the owner may read the file (Windows files are protected by DPAPI instead). No-op on Windows.
# Throws when the permissions cannot be set, so a caller never goes on to write a secret into an open file or directory.
function Set-AiHelperPrivateFile([string]$Path, [bool]$Directory = $false) {
  if ($script:AiHelperWindows) { return }
  $mode = if ($Directory) { '700' } else { '600' }
  $failed = $false
  try { & chmod $mode $Path 2>$null; $failed = ($LASTEXITCODE -ne 0) } catch { $failed = $true }
  if ($failed) { throw "Cannot restrict the permissions of $Path (chmod $mode failed)" }
}

# Returns $null when the settings cannot be used; $script:AiHelperMqttError then says why (it ends up in hook.log).
function Get-AiHelperMqttConfig {
  $script:AiHelperMqttError = ''
  $path = ([string]$env:AI_HELPER_MQTT_CONFIG).Trim()
  if (-not $path) { $path = Join-Path (Get-AiHelperDataDir) 'mqtt.json' }
  if (-not (Test-Path -LiteralPath $path)) { $script:AiHelperMqttError = "file not found: $path"; return $null }
  try {
    $c = Get-Content -Raw -Encoding UTF8 -LiteralPath $path | ConvertFrom-Json
    if (-not $c.host -or -not $c.base) { $script:AiHelperMqttError = 'host or base missing in the file'; return $null }
    $password = ''
    if ($c.password) { $password = ConvertFrom-AiHelperProtectedText ([string]$c.password) }
    $wss = ([string]$c.transport).ToLowerInvariant() -eq 'wss'
    return @{
      host = [string]$c.host; wss = $wss
      port = $(if ($c.port) { [int]$c.port } elseif ($wss) { 8084 } else { 8883 })
      path = $(if ($c.wsPath) { [string]$c.wsPath } else { '/mqtt' })
      username = [string]$c.username; password = $password; base = ([string]$c.base).Trim('/')
    }
  } catch { $script:AiHelperMqttError = "cannot read the settings: $($_.Exception.Message)"; return $null }
}

function ConvertTo-MqttString([string]$s) {
  $b = [Text.Encoding]::UTF8.GetBytes($s)
  return [byte[]](@([byte]($b.Length -shr 8), [byte]($b.Length -band 255)) + $b)
}

function ConvertTo-MqttPacket([byte]$FixedHeader, [byte[]]$Body) {
  $len = New-Object System.Collections.Generic.List[byte]
  $n = $Body.Length
  do { $d = $n % 128; $n = [int][math]::Floor($n / 128); if ($n -gt 0) { $d = $d -bor 128 }; $len.Add([byte]$d) } while ($n -gt 0)
  return [byte[]](@($FixedHeader) + $len.ToArray() + $Body)
}

# The text of a "source" line as the board accepts it: no control characters and at most $MaxBytes bytes of UTF-8 (the
# board's text entity counts bytes, not characters, so 32 Cyrillic letters would be dropped there). Longer text is cut at a
# character boundary, never in the middle of one.
function ConvertTo-AiHelperSourceText([string]$Text, [int]$MaxBytes = 32) {
  $clean = ([regex]::Replace([string]$Text, '[\x00-\x1F\x7F]', '')).Trim()
  $utf8 = [Text.Encoding]::UTF8
  if ($utf8.GetByteCount($clean) -le $MaxBytes) { return $clean }
  $sb = New-Object System.Text.StringBuilder
  $bytes = 0
  $i = 0
  while ($i -lt $clean.Length) {
    $n = 1
    if ([char]::IsHighSurrogate($clean[$i]) -and ($i + 1) -lt $clean.Length -and [char]::IsLowSurrogate($clean[$i + 1])) { $n = 2 }
    $piece = $clean.Substring($i, $n)
    $b = $utf8.GetByteCount($piece)
    if ($bytes + $b -gt $MaxBytes) { break }
    [void]$sb.Append($piece)
    $bytes += $b
    $i += $n
  }
  return $sb.ToString().TrimEnd()
}

# One command line of the hook protocol -> @{ topic; payload }, or $null for a line the broker has no use for.
# Status words, usage and source each have a retained topic, so a semaphore that boots later shows the last state.
function ConvertTo-AiHelperMqttMessage([string]$Line, [string]$Base) {
  if ($Line -match '^(reasoning|need_user_action|allow_action|done|idle)$') { return @{ topic = "$Base/status"; payload = $Line } }
  if ($Line -match '^usage (\d{1,3})$') { return @{ topic = "$Base/usage"; payload = $Matches[1] } }
  if ($Line -match '^source (.+)$') {
    $text = ConvertTo-AiHelperSourceText $Matches[1]
    if ($text) { return @{ topic = "$Base/source"; payload = $text } }
  }
  return $null
}

# Opens the broker connection; returns @{ write = {bytes}; read = {count}; close = {} }.
function Open-AiHelperMqttChannel($cfg, [int]$TimeoutMs) {
  if ($cfg.wss) {
    # Windows PowerShell 5.1 (.NET Framework) may not offer TLS 1.2 by default for a WebSocket handshake.
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}
    $ws = New-Object System.Net.WebSockets.ClientWebSocket
    $ws.Options.AddSubProtocol('mqtt')
    $cts = New-Object System.Threading.CancellationTokenSource($TimeoutMs)
    $uri = [Uri]('wss://{0}:{1}{2}' -f $cfg.host, $cfg.port, $cfg.path)
    $ws.ConnectAsync($uri, $cts.Token).Wait()
    $pending = New-Object System.Collections.Generic.List[byte]
    return @{
      write = { param([byte[]]$b)
        $seg = New-Object 'System.ArraySegment[byte]' (, $b)
        $ws.SendAsync($seg, [System.Net.WebSockets.WebSocketMessageType]::Binary, $true, $cts.Token).Wait() }.GetNewClosure()
      read = { param([int]$n)
        while ($pending.Count -lt $n) {
          $buf = New-Object byte[] 1024
          $seg = New-Object 'System.ArraySegment[byte]' (, $buf)
          $r = $ws.ReceiveAsync($seg, $cts.Token); $r.Wait()
          if ($r.Result.Count -eq 0) { throw 'broker closed the connection' }
          $pending.AddRange([byte[]]$buf[0..($r.Result.Count - 1)])
        }
        $out = $pending.GetRange(0, $n).ToArray(); $pending.RemoveRange(0, $n); return , $out }.GetNewClosure()
      close = { try { $ws.Dispose() } catch {} }.GetNewClosure()
    }
  }

  # One deadline for the whole exchange (TCP connect, TLS handshake, login, every read and write): each blocking call gets
  # only the time that is left, so a slow or stalled broker cannot hold a hook for several times $TimeoutMs.
  $clock = [System.Diagnostics.Stopwatch]::StartNew()
  $left = { $r = $TimeoutMs - [int]$clock.ElapsedMilliseconds; if ($r -le 0) { throw "timed out after $TimeoutMs ms" }; return $r }.GetNewClosure()
  $tcp = New-Object System.Net.Sockets.TcpClient
  $ar = $tcp.BeginConnect($cfg.host, $cfg.port, $null, $null)
  if (-not $ar.AsyncWaitHandle.WaitOne((& $left))) { $tcp.Close(); throw "connect to $($cfg.host):$($cfg.port) timed out" }
  $tcp.EndConnect($ar)
  $ns = $tcp.GetStream()
  $ssl = New-Object System.Net.Security.SslStream($ns, $false)
  # the handshake reads and writes through the underlying stream, whose timeouts apply to it
  $ms = & $left
  $ns.ReadTimeout = $ms; $ns.WriteTimeout = $ms; $ssl.ReadTimeout = $ms; $ssl.WriteTimeout = $ms
  $ssl.AuthenticateAsClient($cfg.host, ([System.Security.Cryptography.X509Certificates.X509CertificateCollection]$null), [System.Security.Authentication.SslProtocols]::Tls12, $false)
  return @{
    write = { param([byte[]]$b) $ms = & $left; $ssl.WriteTimeout = $ms; $ssl.Write($b, 0, $b.Length); $ssl.Flush() }.GetNewClosure()
    read = { param([int]$n)
      $out = New-Object byte[] $n; $got = 0
      while ($got -lt $n) {
        $ssl.ReadTimeout = (& $left)
        $k = $ssl.Read($out, $got, $n - $got)
        if ($k -le 0) { throw 'broker closed the connection' }
        $got += $k
      }
      return , $out }.GetNewClosure()
    close = { try { $ssl.Dispose(); $tcp.Close() } catch {} }.GetNewClosure()
  }
}

# Opens the broker connection and logs in. Returns @{ ok; detail; channel } (channel is $null unless ok).
function Connect-AiHelperMqtt($cfg, [int]$TimeoutMs = 4000) {
  $channel = $null
  try {
    $channel = Open-AiHelperMqttChannel $cfg $TimeoutMs
    $flags = 0x02
    if ($cfg.username) { $flags = $flags -bor 0x80 }
    if ($cfg.username -and $cfg.password) { $flags = $flags -bor 0x40 }
    $body = [byte[]](@(0, 4, 0x4D, 0x51, 0x54, 0x54, 4, [byte]$flags, 0, 10) + (ConvertTo-MqttString ('aih-' + [guid]::NewGuid().ToString('N').Substring(0, 12))))
    if ($cfg.username) { $body = [byte[]]($body + (ConvertTo-MqttString $cfg.username)) }
    if ($cfg.username -and $cfg.password) { $body = [byte[]]($body + (ConvertTo-MqttString $cfg.password)) }
    & $channel.write (ConvertTo-MqttPacket 0x10 $body)
    $ack = & $channel.read 4
    if ($ack[0] -ne 0x20 -or $ack[3] -ne 0) {
      $why = switch ([int]$ack[3]) { 4 { 'bad user name or password' } 5 { 'not authorized' } default { "connack $($ack[3])" } }
      try { & $channel.close } catch {}
      return @{ ok = $false; detail = "mqtt: $why"; channel = $null }
    }
    return @{ ok = $true; detail = 'connected'; channel = $channel }
  } catch {
    $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }
    if ($channel) { try { & $channel.close } catch {} }
    return @{ ok = $false; detail = "mqtt error: $($e.Message)"; channel = $null }
  }
}

function Read-AiHelperMqttPacket($channel) {
  $header = (& $channel.read 1)[0]
  $len = 0; $mult = 1
  do { $b = (& $channel.read 1)[0]; $len += ($b -band 127) * $mult; $mult *= 128 } while ($b -band 128)
  $body = [byte[]]@()
  if ($len -gt 0) { $body = & $channel.read $len }
  return @{ header = $header; body = $body }
}

# Reads the retained "<base>/device/status" message the semaphore publishes (online / offline), so a setup can tell
# whether the board is really connected to the broker under this topic base.
# Returns @{ state = 'online'|'offline'|'unknown'; detail = text }.
function Get-AiHelperMqttDeviceState($cfg, [int]$TimeoutMs = 6000) {
  $conn = Connect-AiHelperMqtt $cfg $TimeoutMs
  if (-not $conn.ok) { return @{ state = 'unknown'; detail = $conn.detail } }
  $channel = $conn.channel
  try {
    $topic = "$($cfg.base)/device/status"
    & $channel.write (ConvertTo-MqttPacket 0x82 ([byte[]](@(0, 1) + (ConvertTo-MqttString $topic) + @(1))))
    for ($i = 0; $i -lt 4; $i++) {
      $pkt = Read-AiHelperMqttPacket $channel
      $type = $pkt.header -band 0xF0
      if ($type -eq 0x90) {
        if ($pkt.body[2] -eq 0x80) { return @{ state = 'unknown'; detail = 'this user may not subscribe to the device status topic' } }
      } elseif ($type -eq 0x30) {
        $tlen = $pkt.body[0] * 256 + $pkt.body[1]
        $name = [Text.Encoding]::UTF8.GetString($pkt.body, 2, $tlen)
        $skip = 2 + $tlen + $(if (($pkt.header -band 0x06) -ne 0) { 2 } else { 0 })
        $payload = [Text.Encoding]::UTF8.GetString($pkt.body, $skip, $pkt.body.Length - $skip)
        if ($name -eq $topic) { return @{ state = $(if ($payload -eq 'online') { 'online' } else { 'offline' }); detail = $payload } }
      }
    }
    return @{ state = 'unknown'; detail = 'no status message' }
  } catch {
    return @{ state = 'unknown'; detail = 'no status message (the semaphore never connected under this topic base?)' }
  } finally {
    try { & $channel.write ([byte[]](0xE0, 0)) } catch {}
    try { & $channel.close } catch {}
  }
}

# What a line is cached under: "usage", "source" or (any status word) "status".
function Get-AiHelperMqttCacheKey([string]$Line) {
  $w = ([string]$Line).Split(' ')[0]
  if ($w -eq 'usage' -or $w -eq 'source') { return $w }
  return 'status'
}

# The last-published cache belongs to one destination (broker, port, transport, path and topic base): after a switch to
# another broker or base nothing counts as "already published".
function Get-AiHelperMqttCacheName($cfg) {
  $text = '{0}|{1}|{2}|{3}|{4}' -f $cfg.host, $cfg.port, $cfg.wss, $cfg.path, $cfg.base
  $sha = [System.Security.Cryptography.SHA256]::Create()
  try { $hash = ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text)) | ForEach-Object { $_.ToString('x2') }) -join '' } finally { $sha.Dispose() }
  return 'mqtt-last-' + $hash.Substring(0, 16) + '.txt'
}

# After a failure (broker unreachable, login refused, no PUBACK) the destination is paused: a marker file holds the time and
# the error, and until $script:AiHelperMqttCooldown seconds have passed Send-AiHelperMqtt answers at once instead of waiting
# out another connect timeout. Without it every hook of a session would block the agent for the whole timeout while the
# broker is down (PostToolUse fires on every tool call). A successful publish removes the marker.
$script:AiHelperMqttCooldown = 30

function Get-AiHelperEpochSeconds { [long][math]::Floor(((Get-Date).ToUniversalTime() - [datetime]'1970-01-01').TotalSeconds) }

# $null when the destination may be tried, else the last error and the seconds left.
function Get-AiHelperMqttCooldown([string]$File) {
  try {
    if (-not $File -or -not (Test-Path -LiteralPath $File)) { return $null }
    $raw = [string](Get-Content -LiteralPath $File -TotalCount 1 -ErrorAction Stop)
    if ($raw -match '^(\d+)\|(.*)$') {
      $age = (Get-AiHelperEpochSeconds) - [long]$Matches[1]
      if ($age -ge 0 -and $age -lt $script:AiHelperMqttCooldown) {
        return ('{0}; next try in {1}s' -f $Matches[2], ($script:AiHelperMqttCooldown - $age))
      }
    }
  } catch {}
  return $null
}

function Set-AiHelperMqttCooldown([string]$File, [string]$Detail) {
  try {
    if (-not $File) { return }
    New-Item -ItemType Directory -Path (Split-Path -Parent $File) -Force | Out-Null
    Set-Content -LiteralPath $File -Value ('{0}|{1}' -f (Get-AiHelperEpochSeconds), (([string]$Detail -split '[\r\n]')[0]))
  } catch {}
}

# Publishes command lines (the same lines Send-AiHelperUsb writes) to the broker, QoS 1 and retained, over one short
# connection. Returns @{ ok = bool; detail = text }. The hooks repeat "usage" and "source" on every turn, so a line
# that was published to this destination less than 10 minutes ago is not sent again; a status is skipped only when the
# same word went out less than 5 seconds ago (a burst of hooks), because the retained status can be changed from other
# places (the board, another machine). Every entry has its own time, and only what was really published is refreshed.
# -Force publishes everything, whatever was published before. Hooks run in parallel processes, each with its own
# connection, so the publishes of statuses are done one at a time (a named mutex), and a status that a newer hook has
# already asked for while this one waited is dropped: a slow "reasoning" can no longer land after a later "done".
# A destination that just failed is paused for $script:AiHelperMqttCooldown seconds (see above); -Force ignores the pause.
function Send-AiHelperMqtt([string[]]$Lines, [int]$TimeoutMs = 4000, [switch]$Force) {
  $cfg = Get-AiHelperMqttConfig
  if (-not $cfg) { return @{ ok = $false; detail = "no mqtt config ($script:AiHelperMqttError; home=$(Get-AiHelperHome))" } }
  $channel = $null
  $mutex = $null
  $locked = $false
  try {
    $cacheName = Get-AiHelperMqttCacheName $cfg
    $dir = Join-Path (Get-AiHelperTempDir) 'ai-helper-status-hooks'
    $cacheFile = Join-Path $dir $cacheName
    $seqFile = Join-Path $dir ($cacheName -replace '^mqtt-last-', 'mqtt-seq-')
    $downFile = Join-Path $dir ($cacheName -replace '^mqtt-last-', 'mqtt-down-')
    $stamp = [DateTime]::UtcNow.Ticks
    $hasStatus = $false
    foreach ($l in $Lines) { if ((Get-AiHelperMqttCacheKey $l) -eq 'status') { $hasStatus = $true } }
    if ($hasStatus) {
      try { New-Item -ItemType Directory -Path $dir -Force | Out-Null; Set-Content -LiteralPath $seqFile -Value $stamp -NoNewline } catch {}
    }
    try {
      $mutex = New-Object System.Threading.Mutex($false, ('Global\ai-helper-mqtt-' + ($cacheName -replace '^mqtt-last-|\.txt$', '')))
      try { $locked = $mutex.WaitOne(3000) } catch [System.Threading.AbandonedMutexException] { $locked = $true }
    } catch {}
    if ($hasStatus) {
      # a newer status request exists: this one is out of date
      $newest = 0L
      try { [void][long]::TryParse(([string](Get-Content -LiteralPath $seqFile -Raw -ErrorAction Stop)).Trim(), [ref]$newest) } catch {}
      if ($newest -gt $stamp) {
        $Lines = @($Lines | Where-Object { (Get-AiHelperMqttCacheKey $_) -ne 'status' })
        if ($Lines.Count -eq 0) { return @{ ok = $true; detail = 'superseded by a newer status' } }
      }
    }
    $now = [long][math]::Floor(((Get-Date).ToUniversalTime() - [datetime]'1970-01-01').TotalSeconds)
    $maxAge = @{ usage = 600; source = 600; status = 5 }
    $last = @{}       # key -> @{ time = epoch seconds; line = text }
    if (Test-Path -LiteralPath $cacheFile) {
      foreach ($l in @(Get-Content -LiteralPath $cacheFile)) {
        if ([string]$l -match '^(\d+)\|(.+)$') { $last[(Get-AiHelperMqttCacheKey $Matches[2])] = @{ time = [long]$Matches[1]; line = $Matches[2] } }
      }
    }
    $messages = @()
    foreach ($l in $Lines) {
      $k = Get-AiHelperMqttCacheKey $l
      $e = $last[$k]
      if (-not $Force -and $e -and $e.line -ceq $l -and ($now - $e.time) -lt $maxAge[$k]) { continue }
      $m = ConvertTo-AiHelperMqttMessage $l $cfg.base
      if ($m) { $messages += , @($l, $m) }
    }
    if ($messages.Count -eq 0) { return @{ ok = $true; detail = 'unchanged' } }

    if (-not $Force) {
      $paused = Get-AiHelperMqttCooldown $downFile
      if ($paused) { return @{ ok = $false; detail = "mqtt paused after a failure ($paused)" } }
    }
    $conn = Connect-AiHelperMqtt $cfg $TimeoutMs
    if (-not $conn.ok) { Set-AiHelperMqttCooldown $downFile $conn.detail; return @{ ok = $false; detail = $conn.detail } }
    $channel = $conn.channel

    $id = 0
    foreach ($pair in $messages) {
      $m = $pair[1]; $id++
      $pub = [byte[]](@((ConvertTo-MqttString $m.topic) + @([byte]($id -shr 8), [byte]($id -band 255)) + [Text.Encoding]::UTF8.GetBytes($m.payload)))
      & $channel.write (ConvertTo-MqttPacket 0x33 $pub)       # PUBLISH, QoS 1, retain
      $puback = & $channel.read 4
      if ($puback[0] -ne 0x40) {
        Set-AiHelperMqttCooldown $downFile "mqtt: no PUBACK ($($puback[0]))"
        return @{ ok = $false; detail = "mqtt: no PUBACK ($($puback[0]))" }
      }
    }
    try { & $channel.write ([byte[]](0xE0, 0)) } catch {}

    foreach ($pair in $messages) { $last[(Get-AiHelperMqttCacheKey $pair[0])] = @{ time = $now; line = [string]$pair[0] } }
    New-Item -ItemType Directory -Path (Split-Path -Parent $cacheFile) -Force | Out-Null
    # a failed write only costs a repeated publish; entries that are too old to matter are dropped
    try {
      Set-Content -LiteralPath $cacheFile -Value @($last.Keys | Where-Object { ($now - $last[$_].time) -lt 600 } | ForEach-Object { '{0}|{1}' -f $last[$_].time, $last[$_].line })
    } catch {}
    try { Remove-Item -LiteralPath $downFile -Force -ErrorAction SilentlyContinue } catch {}
    return @{ ok = $true; detail = 'mqtt' }
  } catch {
    $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }
    Set-AiHelperMqttCooldown $downFile "mqtt error: $($e.Message)"
    return @{ ok = $false; detail = "mqtt error: $($e.Message)" }
  } finally {
    if ($channel) { try { & $channel.close } catch {} }
    if ($mutex) { if ($locked) { try { $mutex.ReleaseMutex() } catch {} }; $mutex.Dispose() }
  }
}

# Delivers one update over the transports AI_HELPER_TRANSPORT asks for. $Http is a script block that returns
# $true when the webhook call worked. Returns @{ sent = bool; via = 'usb'|'http'|'mqtt'|'usb+http'|''; why = text }.
function Invoke-AiHelperSend([string[]]$UsbLines, [scriptblock]$Http, [switch]$Force) {
  $mode = Get-AiHelperTransport
  $via = [System.Collections.Generic.List[string]]::new()
  $why = [System.Collections.Generic.List[string]]::new()

  if ($mode -eq 'mqtt') {
    $mq = Send-AiHelperMqtt -Lines $UsbLines -Force:$Force
    if ($mq.ok) { $via.Add('mqtt') } else { $why.Add("mqtt: $($mq.detail)") }
  }

  if ($mode -ne 'http' -and $mode -ne 'mqtt') {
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
