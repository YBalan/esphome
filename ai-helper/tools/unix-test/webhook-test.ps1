# Tests tools/install-webhook.ps1 and the address the hooks send to, against a FAKE semaphore (a small HTTP server on
# 127.0.0.1 that records every request), in SANDBOX home folders, on Windows (PowerShell 5.1 and 7), macOS and Linux (the
# Docker test runs it too). Nothing outside the sandbox is touched: every scenario points USERPROFILE, HOME, TEMP,
# LOCALAPPDATA at a throw-away folder and clears COPILOT_HOME / CODEX_HOME; on Windows the transport variable under test is
# AI_HELPER_TRANSPORT_TEST. As a guard the real hook files, the real ~/.ai-helper files and the real AI_HELPER_TRANSPORT /
# AI_HELPER_WEBHOOK_HOST variables are fingerprinted before and after: any difference fails the test.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\tools\unix-test\webhook-test.ps1 -Tools ai-helper\tools
#   pwsh -NoProfile -File ai-helper/tools/unix-test/webhook-test.ps1 -Tools ai-helper/tools [-PsHost <powershell exe>] [-Keep]
# -Tools is the tools folder of the package under test (the repo's ai-helper/tools, or <unzipped zip>/tools).
# Scenarios: 1 the install against a semaphore that answers (the requests it got, the address and transport files, the
# installed hook script sends to that address, uninstall removes what install-webhook wrote); 2 the order in which the
# hooks find the address (default, file, environment, junk is ignored); 3 a wrong address, a web server that is not the
# semaphore, nothing there: nothing is changed, -NoTest installs anyway; 4 no console and no -Address; 5 -Transport both;
# 6 a transport you chose yourself stays when uninstalling; 7 Codex is part of the default only where there is a Codex.
# AI_HELPER_CODEX_DETECT=home keeps the Codex of the real computer (Store app, PATH) out of the sandboxes. Keep this file ASCII (Windows PowerShell 5.1 reads a file without a BOM as ANSI).
param(
  [Parameter(Mandatory = $true)][string]$Tools,
  [string]$SandboxRoot,
  [string]$PsHost,
  [switch]$Keep
)
$ErrorActionPreference = 'Continue'
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows
if (-not $PsHost) { $PsHost = (Get-Process -Id $PID).Path }
$psArgs = if ($onWindows) { @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File') } else { @('-NoProfile', '-File') }
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$testVar = 'AI_HELPER_TRANSPORT_TEST'
$defaultHost = '172.16.1.15'
$script:fail = 0
$script:count = 0

function Check([string]$name, [bool]$ok, [string]$detail = '') {
  $script:count++
  if ($ok) { Write-Host "  ok    $name" } else { Write-Host "  FAIL  $name  $detail"; $script:fail++ }
}

$Tools = (Resolve-Path -LiteralPath $Tools).Path
foreach ($need in 'install-webhook.ps1', 'uninstall.ps1', 'claude-hooks/install.ps1', 'claude-hooks/ai-helper-usb.ps1', 'copilot-hooks/install.ps1') {
  if (-not (Test-Path -LiteralPath (Join-Path $Tools $need))) { Write-Host "Not in -Tools: $need"; exit 2 }
}
$realHome = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
# the hooks read these too, whatever the sandbox says: a value of yours would make the address checks below meaningless
foreach ($n in 'AI_HELPER_WEBHOOK_HOST') {
  $mine = [Environment]::GetEnvironmentVariable($n)
  if (-not $mine -and $onWindows) { $mine = [Environment]::GetEnvironmentVariable($n, 'User') }
  if ($mine) { Write-Host "$n is set in your environment ($mine). Remove it for this test (it reads it in every hook run); nothing was tested."; exit 2 }
}

# ---- the sandbox and the guard ------------------------------------------------------------------------------------------
if (-not $SandboxRoot) { $SandboxRoot = Join-Path ([IO.Path]::GetTempPath()) ('ai-helper-webhook-test-' + [Guid]::NewGuid().ToString('N').Substring(0, 8)) }
if ((Test-Path -LiteralPath $SandboxRoot) -and @(Get-ChildItem -LiteralPath $SandboxRoot -Force).Count -gt 0) { Write-Host "The sandbox folder must be new or empty: $SandboxRoot"; exit 2 }
New-Item -ItemType Directory -Force -Path $SandboxRoot | Out-Null
$SandboxRoot = (Resolve-Path -LiteralPath $SandboxRoot).Path
if ($SandboxRoot.TrimEnd('\', '/') -ieq $realHome.TrimEnd('\', '/')) { Write-Host 'Refusing to use the real home folder as the sandbox.'; exit 2 }

function Get-Fingerprint {
  $items = '.claude/settings.json', '.copilot/hooks/ai-helper.json', '.codex/hooks.json', '.ai-helper/transport', '.ai-helper/mqtt.json', '.ai-helper/webhook'
  $lines = foreach ($i in $items) {
    $p = Join-Path $realHome $i
    if (Test-Path -LiteralPath $p) { "$i " + (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash } else { "$i (absent)" }
  }
  $t = if ($onWindows) { [string][Environment]::GetEnvironmentVariable('AI_HELPER_TRANSPORT', 'User') } else { '' }
  $w = if ($onWindows) { [string][Environment]::GetEnvironmentVariable('AI_HELPER_WEBHOOK_HOST', 'User') } else { '' }
  return (@($lines) + "AI_HELPER_TRANSPORT=$t" + "AI_HELPER_WEBHOOK_HOST=$w") -join "`n"
}
$fingerprintBefore = Get-Fingerprint

$envNames = 'USERPROFILE', 'HOME', 'TEMP', 'TMP', 'TMPDIR', 'LOCALAPPDATA', 'COPILOT_HOME', 'CODEX_HOME', 'AI_HELPER_TRANSPORT', 'AI_HELPER_USB_SERIAL', 'AI_HELPER_MQTT_CONFIG', 'AI_HELPER_WEBHOOK_HOST', 'AI_HELPER_CODEX_DETECT'
$savedEnv = @{}
foreach ($n in $envNames) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n) }

function Enter-Sandbox([string]$name) {
  $sb = Join-Path $SandboxRoot $name
  New-Item -ItemType Directory -Force -Path $sb, (Join-Path $sb 'tmp'), (Join-Path $sb 'local') | Out-Null
  $env:USERPROFILE = $sb; $env:HOME = $sb
  $env:TEMP = Join-Path $sb 'tmp'; $env:TMP = $env:TEMP; $env:TMPDIR = $env:TEMP
  $env:LOCALAPPDATA = Join-Path $sb 'local'
  $env:AI_HELPER_CODEX_DETECT = 'home'
  foreach ($n in 'COPILOT_HOME', 'CODEX_HOME', 'AI_HELPER_TRANSPORT', 'AI_HELPER_USB_SERIAL', 'AI_HELPER_MQTT_CONFIG', 'AI_HELPER_WEBHOOK_HOST') { Remove-Item "Env:$n" -ErrorAction SilentlyContinue }
  Write-Host ''
  Write-Host "=== $name  ($sb)"
  return $sb
}

# ---- helpers ----------------------------------------------------------------------------------------------------------
function Get-Hash([string]$path) { if (Test-Path -LiteralPath $path) { return (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash } else { return '(absent)' } }
function Get-TreeHash([string]$dir) {
  $base = (Resolve-Path -LiteralPath $dir).Path
  $dirs = @(Get-ChildItem -LiteralPath $base -Recurse -Force -Directory | Sort-Object FullName | ForEach-Object { 'D ' + $_.FullName.Substring($base.Length) })
  $files = @(Get-ChildItem -LiteralPath $base -Recurse -Force -File | Sort-Object FullName | ForEach-Object { $_.FullName.Substring($base.Length) + ' ' + (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash })
  return ($dirs + $files) -join "`n"
}
# every file and folder the tools can touch in a sandbox home (PowerShell itself writes profile data and caches elsewhere under it)
function Get-HomeHash([string]$sb) {
  $parts = @()
  foreach ($d in '.claude', '.copilot', '.codex', '.ai-helper', 'tmp/ai-helper-status-hooks') {
    $p = Join-Path $sb $d
    if (Test-Path -LiteralPath $p) { $parts += ("## $d`n" + (Get-TreeHash $p)) } else { $parts += "## $d (absent)" }
  }
  return $parts -join "`n"
}
function Invoke-Script([string]$path, [string[]]$arguments = @(), [switch]$NoStdin, [string]$StdIn) {
  if ($NoStdin) { $out = ('' | & $PsHost @psArgs $path @arguments 2>&1 | Out-String) }
  elseif ($PSBoundParameters.ContainsKey('StdIn')) { $out = ($StdIn | & $PsHost @psArgs $path @arguments 2>&1 | Out-String) }
  else { $out = (& $PsHost @psArgs $path @arguments 2>&1 | Out-String) }
  return [pscustomobject]@{ Rc = $LASTEXITCODE; Out = $out }
}
function Invoke-Install([string[]]$arguments = @(), [switch]$NoStdin) {
  return (Invoke-Script (Join-Path $Tools 'install-webhook.ps1') (@($arguments) + @('-TransportVariable', $testVar)) -NoStdin:$NoStdin)
}
function Invoke-Uninstall([string[]]$arguments = @()) {
  return (Invoke-Script (Join-Path $Tools 'uninstall.ps1') (@($arguments) + @('-TransportVariable', $testVar)))
}
function Set-TestVar($value) { if ($onWindows) { [Environment]::SetEnvironmentVariable($testVar, $value, 'User') } }
function Get-TestVar { if ($onWindows) { return [string][Environment]::GetEnvironmentVariable($testVar, 'User') } else { return '' } }
function Get-FirstLine([string]$path) { if (Test-Path -LiteralPath $path) { return ([string](Get-Content -LiteralPath $path -TotalCount 1)).Trim() } else { return '(absent)' } }
function Get-StoredTransport([string]$sb) { if ($onWindows) { return (Get-TestVar).Trim() } else { return (Get-FirstLine (Join-Path $sb '.ai-helper/transport')) } }

# What the hooks use to find the address, asked in a child PowerShell with the sandbox environment (the environment of the
# call is what counts: $extraEnv is set for the child only).
function Get-ResolvedHost([hashtable]$extraEnv = @{}) {
  $saved = @{}
  foreach ($k in $extraEnv.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $extraEnv[$k]) }
  try {
    $helper = (Join-Path $Tools 'claude-hooks/ai-helper-usb.ps1') -replace "'", "''"
    $cmd = ". '$helper'; Get-AiHelperWebhookHost"
    $out = (& $PsHost -NoProfile -Command $cmd 2>&1 | Out-String).Trim()
    return $out
  } finally { foreach ($k in $extraEnv.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) } }
}

# ---- the fake semaphore: answers like the web server of the ESPHome board, records METHOD and path -------------------------
$script:servers = @()
function Start-FakeSemaphore([string]$mode = 'semaphore') {
  $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
  $listener.Start()
  $port = ([System.Net.IPEndPoint]$listener.LocalEndpoint).Port
  $log = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
  $state = [hashtable]::Synchronized(@{ stop = $false })
  $ps = [powershell]::Create()
  [void]$ps.AddScript({
    param($listener, $log, $state, $mode)
    while (-not $state.stop) {
      try {
        if (-not $listener.Pending()) { Start-Sleep -Milliseconds 15; continue }
        $client = $listener.AcceptTcpClient()
        try {
          $client.ReceiveTimeout = 2000
          $stream = $client.GetStream()
          $buffer = New-Object byte[] 8192
          $text = ''
          while ($text -notmatch "`r`n`r`n") {
            $n = $stream.Read($buffer, 0, $buffer.Length)
            if ($n -le 0) { break }
            $text += [Text.Encoding]::ASCII.GetString($buffer, 0, $n)
          }
          $first = ($text -split "`r`n")[0]
          $parts = $first -split ' '
          $log.Enqueue(($parts[0] + ' ' + $parts[1]))
          $code = '404 Not Found'; $body = 'not found'
          if ($mode -eq 'semaphore') {
            if ($parts[0] -eq 'GET' -and $parts[1] -match '^/button/webhook_[a-z_0-9]+$') { $code = '200 OK'; $body = '{"id":"button-webhook","name":"Webhook"}' }
            elseif ($parts[0] -eq 'POST' -and $parts[1] -match '^/button/webhook_[a-z_0-9]+/press$') { $code = '200 OK'; $body = '' }
          }
          $reply = "HTTP/1.1 $code`r`nContent-Type: application/json`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n$body"
          $bytes = [Text.Encoding]::ASCII.GetBytes($reply)
          $stream.Write($bytes, 0, $bytes.Length)
          $stream.Flush()
        } catch {} finally { $client.Close() }
      } catch { Start-Sleep -Milliseconds 15 }
    }
  }).AddArgument($listener).AddArgument($log).AddArgument($state).AddArgument($mode)
  $handle = $ps.BeginInvoke()
  $server = [pscustomobject]@{ Port = $port; Log = $log; State = $state; Listener = $listener; Ps = $ps; Handle = $handle }
  $script:servers += $server
  return $server
}
function Stop-FakeSemaphore($server) {
  $server.State.stop = $true
  try { [void]$server.Ps.EndInvoke($server.Handle) } catch {}
  try { $server.Listener.Stop() } catch {}
  try { $server.Ps.Dispose() } catch {}
}
function Get-Requests($server) { return @($server.Log.ToArray()) }
function Clear-Requests($server) { $item = $null; while ($server.Log.TryDequeue([ref]$item)) {} }
# a port nothing listens on
function Get-ClosedPort {
  $l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
  $l.Start(); $p = ([System.Net.IPEndPoint]$l.LocalEndpoint).Port; $l.Stop()
  return $p
}

Push-Location -LiteralPath $SandboxRoot
try {
  # ---- 1. the install against a semaphore that answers ---------------------------------------------------------------------
  $sb = Enter-Sandbox 's1-install'
  $fake = Start-FakeSemaphore
  $addr = "127.0.0.1:$($fake.Port)"
  $r = Invoke-Install @('-Address', $addr)
  Check 'install-webhook exits 0' ($r.Rc -eq 0) $r.Out
  Write-Host (($r.Out.TrimEnd() -split "`n" | ForEach-Object { '          | ' + $_.TrimEnd() }) -join "`n")
  $req = Get-Requests $fake
  Check 'it asked the semaphore first (GET /button/webhook_idle)' ($req.Count -ge 1 -and $req[0] -eq 'GET /button/webhook_idle') ($req -join ', ')
  Check 'then blinked it: Reasoning, then Idle' ((($req -join ',') -eq 'GET /button/webhook_idle,POST /button/webhook_reasoning/press,POST /button/webhook_idle/press')) ($req -join ', ')
  Check '~/.ai-helper/webhook holds the address' ((Get-FirstLine (Join-Path $sb '.ai-helper/webhook')) -ceq $addr) (Get-FirstLine (Join-Path $sb '.ai-helper/webhook'))
  Check 'the http transport is selected' ((Get-StoredTransport $sb) -ceq 'http') (Get-StoredTransport $sb)
  Check 'the Claude and Copilot hooks are installed' ((Test-Path (Join-Path $sb '.claude/hooks/ai-helper/ai-helper-status-sync.ps1')) -and (Test-Path (Join-Path $sb '.copilot/hooks/ai-helper.json'))) ''
  Check 'no Codex hooks on a computer without Codex' (-not (Test-Path (Join-Path $sb '.codex'))) ''
  Check 'the hooks find the address through the helper' ((Get-ResolvedHost) -ceq $addr) (Get-ResolvedHost)

  # the installed hook, run the way an agent does it, sends to that address
  Clear-Requests $fake
  $env:AI_HELPER_TRANSPORT = 'http'
  $statusScript = Join-Path $sb '.claude/hooks/ai-helper/ai-helper-status-sync.ps1'
  $h1 = Invoke-Script $statusScript @('-Mode', 'reasoning') -StdIn '{"hook_event_name":"UserPromptSubmit"}'
  $h2 = Invoke-Script $statusScript @('-Mode', 'idle') -StdIn '{"hook_event_name":"SessionEnd"}'
  Remove-Item Env:AI_HELPER_TRANSPORT -ErrorAction SilentlyContinue
  $req = Get-Requests $fake
  Check 'the installed status hook exits 0 and prints nothing' (($h1.Rc -eq 0) -and ($h2.Rc -eq 0) -and (-not $h1.Out.Trim()) -and (-not $h2.Out.Trim())) ($h1.Out + $h2.Out)
  Check 'it POSTed Reasoning, then Idle, to the address of the file' (($req -join ',') -eq 'POST /button/webhook_reasoning/press,POST /button/webhook_idle/press') ($req -join ', ')

  # running it again changes nothing that matters
  $before = Get-HomeHash $sb
  $r2 = Invoke-Install @('-Address', $addr, '-NoTest')
  Check 'running it again exits 0 and leaves everything as it was' (($r2.Rc -eq 0) -and ((Get-HomeHash $sb) -ceq $before)) $r2.Out

  # uninstall takes out what install-webhook wrote
  Check 'uninstall -Check sees the address file and the transport' ((($r3 = Invoke-Uninstall @('-Check')).Rc -eq 3) -and ($r3.Out -match 'webhook \(the address of the WiFi semaphore') -and ($r3.Out -match 'would:\s+remove .*transport')) $r3.Out
  $u = Invoke-Uninstall @('-Yes')
  Check 'uninstall exits 0' ($u.Rc -eq 0) $u.Out
  Check 'the address file, the transport setting and ~/.ai-helper are gone' ((-not (Test-Path (Join-Path $sb '.ai-helper'))) -and ((Get-StoredTransport $sb) -in @('', '(absent)'))) (Get-HomeHash $sb)
  Check 'the hooks are gone too (the backups stay)' ((-not (Test-Path (Join-Path $sb '.claude/settings.json'))) -and (-not (Test-Path (Join-Path $sb '.claude/hooks'))) -and (-not (Test-Path (Join-Path $sb '.copilot/hooks'))) -and (Test-Path (Join-Path $sb '.claude/backups'))) ''
  Check 'and the hooks find the default address again' ((Get-ResolvedHost) -ceq $defaultHost) (Get-ResolvedHost)
  Set-TestVar $null
  Stop-FakeSemaphore $fake

  # ---- 2. how the hooks find the address -------------------------------------------------------------------------------------
  $sb = Enter-Sandbox 's2-resolution'
  New-Item -ItemType Directory -Force -Path (Join-Path $sb '.ai-helper') | Out-Null
  $file = Join-Path $sb '.ai-helper/webhook'
  Check "nothing set: the default ($defaultHost)" ((Get-ResolvedHost) -ceq $defaultHost) (Get-ResolvedHost)
  [IO.File]::WriteAllText($file, "192.168.1.50`n", $utf8NoBom)
  Check 'the file: 192.168.1.50' ((Get-ResolvedHost) -ceq '192.168.1.50') (Get-ResolvedHost)
  [IO.File]::WriteAllText($file, "http://ai-semaphore.local:8080/`nignored second line`n", $utf8NoBom)
  Check 'a typed URL is reduced to host:port, only the first line counts' ((Get-ResolvedHost) -ceq 'ai-semaphore.local:8080') (Get-ResolvedHost)
  Check 'the environment wins over the file' ((Get-ResolvedHost @{ AI_HELPER_WEBHOOK_HOST = '10.0.0.7' }) -ceq '10.0.0.7') (Get-ResolvedHost @{ AI_HELPER_WEBHOOK_HOST = '10.0.0.7' })
  $bad = 'evil.example/../x', 'user@10.0.0.7', '10.0.0.7?x=1', '10.0.0.7:99999', 'a b', '-bad', 'host_name', '10.0.0.7:80:90'
  $leaks = @()
  foreach ($b in $bad) {
    $got = Get-ResolvedHost @{ AI_HELPER_WEBHOOK_HOST = $b }
    if ($got -cne 'ai-semaphore.local:8080') { $leaks += "'$b' -> '$got'" }       # a junk value is ignored: the next source (the file) answers
  }
  Check 'junk in the environment (path, user@, query, huge port, space, ...) is ignored' ($leaks.Count -eq 0) ($leaks -join '; ')
  [IO.File]::WriteAllText($file, "not a host/../x`n", $utf8NoBom)
  Check 'junk in the file falls back to the default' ((Get-ResolvedHost) -ceq $defaultHost) (Get-ResolvedHost)

  # ---- 3. wrong address, not the semaphore, nothing there ---------------------------------------------------------------------
  $sb = Enter-Sandbox 's3-wrong-address'
  $web = Start-FakeSemaphore 'not-a-semaphore'
  $before = Get-HomeHash $sb
  $r = Invoke-Install @('-Address', "127.0.0.1:$($web.Port)")
  Check 'a web server without the button: exit 1, says what it found' (($r.Rc -eq 1) -and ($r.Out -match 'STOP') -and ($r.Out -match 'HTTP 404')) $r.Out
  Check 'and nothing was installed or changed' ((Get-HomeHash $sb) -ceq $before) ''
  Stop-FakeSemaphore $web

  $dead = "127.0.0.1:$(Get-ClosedPort)"
  $r = Invoke-Install @('-Address', $dead)
  Check 'nothing listening: exit 1 with STOP' (($r.Rc -eq 1) -and ($r.Out -match 'STOP')) $r.Out
  Check 'and nothing was installed or changed' ((Get-HomeHash $sb) -ceq $before) ''
  $r = Invoke-Install @('-Address', 'not a host/../x')
  Check 'a junk address: exit 1, "Not an address"' (($r.Rc -eq 1) -and ($r.Out -match 'Not an address')) $r.Out
  Check 'and nothing was installed or changed' ((Get-HomeHash $sb) -ceq $before) ''
  $r = Invoke-Install @('-Address', $dead, '-NoTest')
  Check '-NoTest installs although nothing answers' (($r.Rc -eq 0) -and ((Get-FirstLine (Join-Path $sb '.ai-helper/webhook')) -ceq $dead) -and (Test-Path (Join-Path $sb '.claude/hooks/ai-helper/ai-helper-status-sync.ps1'))) $r.Out
  [void](Invoke-Uninstall @('-Yes')); Set-TestVar $null

  # ---- 4. no console, no -Address ---------------------------------------------------------------------------------------------
  $sb = Enter-Sandbox 's4-no-console'
  $before = Get-HomeHash $sb
  $r = Invoke-Install @() -NoStdin
  Check 'no console and no -Address: exit 2, asks for -Address, changes nothing' (($r.Rc -eq 2) -and ($r.Out -match '-Address') -and ((Get-HomeHash $sb) -ceq $before)) $r.Out

  # ---- 5. -Transport both, one agent --------------------------------------------------------------------------------------------
  $sb = Enter-Sandbox 's5-both'
  $fake = Start-FakeSemaphore
  $addr = "127.0.0.1:$($fake.Port)"
  $r = Invoke-Install @('claude', '-Address', $addr, '-Transport', 'both')
  Check '-Transport both, only claude: exit 0' ($r.Rc -eq 0) $r.Out
  Check 'the transport is both' ((Get-StoredTransport $sb) -ceq 'both') (Get-StoredTransport $sb)
  Check 'only the Claude hooks were installed' ((Test-Path (Join-Path $sb '.claude/hooks/ai-helper/ai-helper-status-sync.ps1')) -and (-not (Test-Path (Join-Path $sb '.copilot')))) ''
  $u = Invoke-Uninstall @('-Yes')
  Check 'uninstall removes the "both" it set (the address file proves install-webhook set it)' (($u.Rc -eq 0) -and (-not (Test-Path (Join-Path $sb '.ai-helper'))) -and ((Get-StoredTransport $sb) -in @('', '(absent)'))) $u.Out
  Set-TestVar $null
  Stop-FakeSemaphore $fake

  # ---- 6. a transport you chose yourself stays ---------------------------------------------------------------------------------
  $sb = Enter-Sandbox 's6-own-transport'
  New-Item -ItemType Directory -Force -Path (Join-Path $sb '.ai-helper') | Out-Null
  if ($onWindows) { Set-TestVar 'http' } else { [IO.File]::WriteAllText((Join-Path $sb '.ai-helper/transport'), "http`n", $utf8NoBom) }
  $r = Invoke-Install @('claude', '-NoTest', '-NoTransportEnv', '-Address', '192.168.1.50')
  Check '-NoTransportEnv leaves the transport you had' (($r.Rc -eq 0) -and ((Get-StoredTransport $sb) -ceq 'http')) $r.Out
  [void](Invoke-Uninstall @('-Yes'))
  Check 'uninstall then removes the address, and the http (the address file shows it came with install-webhook)' (-not (Test-Path (Join-Path $sb '.ai-helper/webhook'))) ''
  # no address file: http is the user's own
  $sb = Enter-Sandbox 's6b-own-transport-no-webhook'
  New-Item -ItemType Directory -Force -Path (Join-Path $sb '.ai-helper') | Out-Null
  if ($onWindows) { Set-TestVar 'http' } else { [IO.File]::WriteAllText((Join-Path $sb '.ai-helper/transport'), "http`n", $utf8NoBom) }
  $r = Invoke-Script (Join-Path $Tools 'claude-hooks/install.ps1')
  $u = Invoke-Uninstall @('-Yes')
  Check 'without install-webhook, a transport http is your own: uninstall leaves it' (($u.Rc -eq 0) -and ((Get-StoredTransport $sb) -ceq 'http')) $u.Out
  Set-TestVar $null

  # ---- 7. Codex is in the default where there is a Codex ---------------------------------------------------------------------
  $sb = Enter-Sandbox 's7-codex-found'
  New-Item -ItemType Directory -Force -Path (Join-Path $sb '.codex') | Out-Null
  $codexHooks = Join-Path $sb '.codex/hooks.json'
  $r = Invoke-Install @('-NoTest', '-Address', '192.168.1.50')
  Check 'default agents with ~/.codex there: the Codex hooks are installed too' (($r.Rc -eq 0) -and (Test-Path $codexHooks) -and ($r.Out -match 'Codex found') -and ($r.Out -match 'trust the AI Helper hooks')) $r.Out
  [void](Invoke-Uninstall @('-Yes')); Set-TestVar $null

  $sb = Enter-Sandbox 's7b-codex-found-list-given'
  New-Item -ItemType Directory -Force -Path (Join-Path $sb '.codex') | Out-Null
  $r = Invoke-Install @('claude', '-NoTest', '-Address', '192.168.1.50')
  Check 'a list you give stays as it is: no Codex hooks' (($r.Rc -eq 0) -and (-not (Test-Path (Join-Path $sb '.codex/hooks.json'))) -and ($r.Out -notmatch 'Codex found')) $r.Out
  $r = Invoke-Install @('all', '-NoTest', '-Address', '192.168.1.50')
  Check '"all" includes the Codex that is there' (($r.Rc -eq 0) -and (Test-Path (Join-Path $sb '.codex/hooks.json'))) $r.Out
  [void](Invoke-Uninstall @('-Yes')); Set-TestVar $null

  $sb = Enter-Sandbox 's7c-codex-broken'
  New-Item -ItemType Directory -Force -Path (Join-Path $sb '.codex') | Out-Null
  [IO.File]::WriteAllText((Join-Path $sb '.codex/hooks.json'), '{ not json', $utf8NoBom)
  $r = Invoke-Install @('-NoTest', '-Address', '192.168.1.50')
  Check 'an unreadable Codex hooks.json does not stop the rest of a default install' (($r.Rc -eq 0) -and ($r.Out -match 'Codex hooks were NOT installed') -and ((Get-FirstLine (Join-Path $sb '.ai-helper/webhook')) -ceq '192.168.1.50') -and ((Get-FirstLine (Join-Path $sb '.codex/hooks.json')) -ceq '{ not json')) $r.Out
  $r = Invoke-Install @('codex', '-NoTest', '-Address', '192.168.1.50')
  Check 'asked for by name, the same problem fails the install' ($r.Rc -eq 1) $r.Out
  Set-TestVar $null
}
finally {
  Pop-Location
  foreach ($s in $script:servers) { Stop-FakeSemaphore $s }
  foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n]) }
  Set-TestVar $null
  if (-not $Keep) { Remove-Item -LiteralPath $SandboxRoot -Recurse -Force -ErrorAction SilentlyContinue } else { Write-Host "sandbox kept: $SandboxRoot" }
}

Write-Host ''
$fingerprintAfter = Get-Fingerprint
$script:count++
if ($fingerprintBefore -ceq $fingerprintAfter) { Write-Host '  ok    the real hook files, ~/.ai-helper files, AI_HELPER_TRANSPORT and AI_HELPER_WEBHOOK_HOST were not touched' }
else { Write-Host '  FAIL  the real configuration changed during the test!'; Write-Host $fingerprintBefore; Write-Host '--- after:'; Write-Host $fingerprintAfter; $script:fail++ }

Write-Host ''
if ($script:fail) { Write-Host "webhook-test: $($script:fail) of $($script:count) checks failed."; exit 1 }
Write-Host "webhook-test: all $($script:count) checks passed"
exit 0
