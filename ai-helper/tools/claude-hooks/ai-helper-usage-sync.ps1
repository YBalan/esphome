# Pushes the real Claude plan "usage remaining" percentage to the AI Helper.
#
# The live plan figure the Claude Code UI shows ("N% used, resets in ...") is NOT
# exposed to hooks, persisted to disk, or available via any CLI. It only exists
# in Anthropic's `anthropic-ratelimit-unified-*` response headers. So this hook
# reproduces exactly what the UI does: it makes one minimal authenticated request
# with the Claude Code OAuth token from ~/.claude/.credentials.json and reads the
# rate-limit headers off the response.
#
#   utilization = anthropic-ratelimit-unified-<Window>-utilization   (0.0 - 1.0+)
#   remaining%  = round(100 * (1 - utilization))                     (clamped 0..100)
#
# then POSTs it to the device's "Usage Remaining" number entity. `-Window 5h`
# mirrors the UI's "Current session" bar; `-Window 7d` is the weekly window.
#
# Everything is wrapped so any failure (offline device, expired token, network)
# is swallowed - status sync must never block or fail an agent turn. On failure
# the gauge is simply left at its previous value rather than showing a wrong one.
#
# `-Override <percent>` skips the ping and posts a fixed value (manual/testing).
#
# The request is for Claude Code only. Copilot CLI can run the same Claude-style hooks, but this figure is the
# Claude plan's, so outside a Claude Code session (no CLAUDE_PROJECT_DIR / CLAUDECODE in the
# environment) the script does nothing, unless `-Override` is given. Devin (DEVIN_PROJECT_DIR set) is
# skipped as well: it has no hook-accessible usage feed and this figure would be wrong for it.
# Codex has its own limits: its status hook reads them from the transcript and calls this script with
# `-Override <percent> -Source Codex`, to post them.

param(
  # empty = the address of the WiFi semaphore from AI_HELPER_WEBHOOK_HOST / ~/.ai-helper/webhook (install-webhook), else 172.16.1.15
  [string]$DeviceIp = "",
  [string]$EntityName = "AI Helper Usage Remaining",
  [string]$SourceEntityName = "AI Helper Usage Source",
  [string]$Source = "Claude Code",
  [ValidateSet("5h", "7d")]
  [string]$Window = "5h",
  # macOS keeps the Claude Code login in the Keychain, not in this file: there the gauge is left as it is.
  [string]$CredentialsPath = (Join-Path (Join-Path $(if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }) '.claude') '.credentials.json'),
  [string]$Model = "claude-haiku-4-5-20251001",
  [double]$Override = -1,
  # "full"   -> query the rate-limit headers, post the percentage AND the source.
  # "source" -> just tag the source (used at the start of reasoning, no API ping).
  [ValidateSet("full", "source")]
  [string]$Mode = "full"
)

$ErrorActionPreference = "Stop"
# Devin reads these Claude-format hooks and may set Claude-style variables too, but its usage is not the Claude plan's.
if ($Override -lt 0 -and $env:DEVIN_PROJECT_DIR) { return }
if ($Override -lt 0 -and -not $env:CLAUDE_PROJECT_DIR -and -not $env:CLAUDECODE) { return }
# Windows PowerShell 5.1 defaults can negotiate < TLS 1.2; api.anthropic.com needs 1.2+.
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}

function Get-HeaderValue($response, $name) {
  if ($null -eq $response -or $null -eq $response.Headers) { return $null }
  # PowerShell 7 gives an error response (429 when the limit is used up) headers without .Keys.
  if ($response.Headers.PSObject.Methods['TryGetValues']) {
    $values = $null
    if ($response.Headers.TryGetValues($name, [ref]$values)) { return ($values -join ',') }
    return $null
  }
  foreach ($key in $response.Headers.Keys) {
    if ($key -ieq $name) {
      $v = $response.Headers[$key]
      if ($v -is [array]) { return ($v -join ',') }
      return $v
    }
  }
  return $null
}

function Get-Utilization {
  if (-not (Test-Path $CredentialsPath)) { return $null }

  $token = $null
  try {
    $cred = Get-Content -Path $CredentialsPath -Raw | ConvertFrom-Json
    $token = $cred.claudeAiOauth.accessToken
  } catch {
    return $null
  }
  if ([string]::IsNullOrWhiteSpace($token)) { return $null }

  $headers = @{
    "authorization"     = "Bearer $token"
    "anthropic-version" = "2023-06-01"
    # OAuth (subscription) tokens require this beta flag and the Claude Code
    # identity system prompt below, otherwise the request is rejected.
    "anthropic-beta"    = "oauth-2025-04-20"
    "content-type"      = "application/json"
  }
  $body = @{
    model      = $Model
    max_tokens = 1
    system     = "You are Claude Code, Anthropic's official CLI for Claude."
    messages   = @(@{ role = "user"; content = "." })
  } | ConvertTo-Json -Depth 6

  $response = $null
  try {
    $response = Invoke-WebRequest -Uri "https://api.anthropic.com/v1/messages" `
      -Method Post -Headers $headers -Body $body -TimeoutSec 20 -UseBasicParsing
  } catch {
    # Rate-limit headers are still present on throttled/error responses (429 etc.).
    if ($_.Exception.Response) { $response = $_.Exception.Response } else { return $null }
  }

  $raw = Get-HeaderValue $response ("anthropic-ratelimit-unified-{0}-utilization" -f $Window)
  if ([string]::IsNullOrWhiteSpace($raw)) { return $null }

  try { return [double]$raw } catch { return $null }
}

# The USB transport (ESP32-C3 semaphore on a COM port, ai-helper-usb.ps1) is shared with the status script and is
# optional: without the file everything below runs as before, over the HTTP REST API only.
$usbHelper = Join-Path $PSScriptRoot "ai-helper-usb.ps1"
if (Test-Path -LiteralPath $usbHelper) {
  . $usbHelper
} else {
  function Get-AiHelperWebhookHost { return "172.16.1.15" }
  function Invoke-AiHelperSend([string[]]$UsbLines, [scriptblock]$Http) {
    $ok = $false
    try { $ok = [bool](& $Http) } catch {}
    return @{ sent = $ok; via = $(if ($ok) { "http" } else { "" }); why = "" }
  }
}

if (-not $DeviceIp) { $DeviceIp = Get-AiHelperWebhookHost }

# Returns $true when the device took the value.
function Invoke-DeviceSet($entityKind, $entityName, $value) {
  $encodedName = [uri]::EscapeDataString($entityName)
  $encodedValue = [uri]::EscapeDataString([string]$value)
  $uri = "http://{0}/{1}/{2}/set?value={3}" -f $DeviceIp, $entityKind, $encodedName, $encodedValue
  try {
    Invoke-WebRequest -Uri $uri -Method Post -Body "" -TimeoutSec 5 -UseBasicParsing | Out-Null
    return $true
  } catch {
    # Usage sync must never block the agent.
    return $false
  }
}

function Get-DeviceValue($entityKind, $entityName) {
  $encodedName = [uri]::EscapeDataString($entityName)
  $uri = "http://{0}/{1}/{2}" -f $DeviceIp, $entityKind, $encodedName
  try {
    $resp = Invoke-WebRequest -Uri $uri -Method Get -TimeoutSec 5 -UseBasicParsing
    return ($resp.Content | ConvertFrom-Json).value
  } catch {
    return $null
  }
}

function Set-UsageSource {
  # Read the current label first and only write when it differs. The source
  # entity is persisted (restore_value), and ESPHome's template text logs a
  # misleading "too long to save" warning on any no-op save, so skipping the
  # rewrite keeps the log clean while still allowing the value to survive reboots.
  $current = Get-DeviceValue "text" $SourceEntityName
  if ($current -eq $Source) { return $true }
  return (Invoke-DeviceSet "text" $SourceEntityName $Source)
}

function Send-Usage([int]$percent) {
  if ($percent -lt 0) { $percent = 0 }
  if ($percent -gt 100) { $percent = 100 }
  # Percentage first, then tag which tool set it - only after a value we trust.
  # USB first, the REST API when the USB device is missing or busy (the firmware skips a no-op source write itself).
  # No GetNewClosure(): it would hide this script's own functions from the block. $percent is found through the
  # caller chain (Send-Usage -> Invoke-AiHelperSend -> block).
  $http = {
    $ok = Invoke-DeviceSet "number" $EntityName $percent
    return ($ok -and (Set-UsageSource))
  }
  [void](Invoke-AiHelperSend -UsbLines @("usage $percent", "source $Source") -Http $http)
}

# Source-only: tag the active tool at the start of reasoning, no API ping.
if ($Mode -eq "source") {
  [void](Invoke-AiHelperSend -UsbLines @("source $Source") -Http { Set-UsageSource })
  return
}

if ($Override -ge 0) {
  Send-Usage ([int][math]::Round($Override))
  return
}

$utilization = Get-Utilization
if ($null -eq $utilization) { return }

$remaining = 100.0 * (1.0 - $utilization)
Send-Usage ([int][math]::Round($remaining))
