param(
  [ValidateSet("reasoning", "need_user_action", "allow_action", "done", "idle", "classify-stop")]
  [string]$Mode = "reasoning",

  [ValidateSet("None", "InteractiveTool", "PermissionTool", "PermissionPrompt", "ElicitationDialog")]
  [string]$PayloadFilter = "None",

  [string]$PayloadJson,

  [switch]$DryRun,

  # Send even when the cached state says the status was already delivered (set-idle uses it: the device may
  # have been changed by hand or by its Done timer since).
  [switch]$Force
)

$ErrorActionPreference = "Stop"

function Read-HookPayload([string]$raw) {
  if ([string]::IsNullOrWhiteSpace($raw)) {
    # Hooks pipe their payload in. Started by hand from a console (no -PayloadJson) there is nothing to read, and
    # ReadToEnd would wait for the keyboard forever.
    if (-not [Console]::IsInputRedirected) { return $null }
    $raw = [Console]::In.ReadToEnd()
  }

  if ([string]::IsNullOrWhiteSpace($raw)) {
    return $null
  }

  try {
    # No -Depth: the hook commands run Windows PowerShell 5.1, where that parameter does not exist.
    return $raw | ConvertFrom-Json
  } catch {
    return $null
  }
}

# %TEMP% on Windows (private to the user). On macOS/Linux ~/.ai-helper/state with mode 700, not the shared /tmp, where
# another account could plant symlinks (this script runs on Windows PowerShell 5.1 and PowerShell 7).
function Get-HookTempDir {
  if (($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows) {
    if ($env:TEMP) { return $env:TEMP }
    return [IO.Path]::GetTempPath()
  }
  $parent = Join-Path $(if ($env:HOME) { $env:HOME } else { [Environment]::GetFolderPath('UserProfile') }) ".ai-helper"
  $dir = Join-Path $parent "state"
  try {
    foreach ($d in @($parent, $dir)) {
      if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null; & chmod 700 $d 2>$null }
    }
  } catch {}
  return $dir
}

function Get-StateFile {
  # One file for every workspace: there is one device, so its last status is one fact.
  $stateDir = Join-Path (Get-HookTempDir) "ai-helper-status-hooks"
  New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
  return Join-Path $stateDir "ai-helper-status.txt"
}

function Write-HookLog($message) {
  # Small log so a misbehaving hook can be diagnosed from any agent (Claude Code, Copilot, Codex, Devin).
  # The hooks are user-level and run for every workspace, so each line says which one (cwd from the payload).
  try {
    $log = Join-Path (Join-Path (Get-HookTempDir) "ai-helper-status-hooks") "hook.log"
    New-Item -ItemType Directory -Path (Split-Path -Parent $log) -Force | Out-Null
    if ((Test-Path $log) -and (Get-Item $log).Length -gt 100KB) { Set-Content -Path $log -Value "" }
    # Only a guess for the tag: Codex runs its own installed copy (<CODEX_HOME>/hooks/ai-helper, whatever CODEX_HOME is
    # called: the hooks.json next to "hooks" names this script), Devin sets DEVIN_PROJECT_DIR and also runs Claude hooks
    # it finds in ~/.claude, Claude Code sets CLAUDE_PROJECT_DIR/CLAUDECODE.
    $codexHooks = [IO.Path]::Combine($PSScriptRoot, "..", "..", "hooks.json")   # never throws, however shallow the folder
    $agent = if (($PSScriptRoot -match '[\\/]\.codex[\\/]') -or ((Test-Path -LiteralPath $codexHooks) -and
                 (Select-String -LiteralPath $codexHooks -SimpleMatch "ai-helper-status-sync.ps1" -Quiet))) { "codex" }
             elseif ($env:DEVIN_PROJECT_DIR) { "devin" }
             elseif ($env:CLAUDE_PROJECT_DIR -or $env:CLAUDECODE) { "claude" }
             else { "other" }
    $where = if ($script:HookCwd) { " cwd=$($script:HookCwd)" } else { "" }
    Add-Content -Path $log -Value ("{0:s} [{1}] {2}{3}" -f (Get-Date), $agent, $message, $where)
  } catch {
    # Logging is best effort.
  }
}

function Get-TextFromPayload($payload) {
  if ($null -eq $payload) {
    return ""
  }

  $candidates = @(
    $payload.last_assistant_message,
    $payload.lastAssistantMessage,
    $payload.message,
    $payload.delta,
    $payload.prompt,
    $payload.reason
  ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }

  return ($candidates -join "`n")
}

function Get-PayloadValue($payload, [string[]]$names) {
  if ($null -eq $payload) {
    return $null
  }

  foreach ($name in $names) {
    $property = $payload.PSObject.Properties[$name]
    if ($null -ne $property -and -not [string]::IsNullOrWhiteSpace([string]$property.Value)) {
      return [string]$property.Value
    }
  }

  return $null
}

function Normalize-ToolName([string]$toolName) {
  switch ($toolName) {
    # Claude: AskUserQuestion, Copilot: ask_user, Devin: ask_user_question.
    { $_ -in @("AskUserQuestion", "ask_user", "ask_user_question") } { return "ask_user" }
    { $_ -in @("ExitPlanMode", "exit_plan_mode") } { return "exit_plan_mode" }
    default { return $toolName.ToLowerInvariant() }
  }
}

# Copilot ignores `matcher`, so every hook runs for every event there. Each filtered hook therefore
# re-checks the real payload and does nothing on a mismatch.
# Fails closed: a missing or unparsable payload fails every filter except None.
function Test-PayloadFilter($payload, [string]$filter) {
  switch ($filter) {
    "None" { return $true }
    "InteractiveTool" {
      $toolName = Get-PayloadValue -payload $payload -names @("tool_name", "toolName")
      if ([string]::IsNullOrWhiteSpace($toolName)) {
        return $false
      }

      return (Normalize-ToolName $toolName) -in @("ask_user", "exit_plan_mode")
    }
    # Devin tools that block until the user approves or refuses (a permission decision, not a question).
    "PermissionTool" {
      $toolName = Get-PayloadValue -payload $payload -names @("tool_name", "toolName")
      if ([string]::IsNullOrWhiteSpace($toolName)) {
        return $false
      }

      return (Normalize-ToolName $toolName) -in @("request_scope", "add_workspace_directory")
    }
    "PermissionPrompt" {
      # Claude/Copilot: Notification permission_prompt. Devin has no Notification event; its native
      # PermissionRequest event is the equivalent.
      $notificationType = Get-PayloadValue -payload $payload -names @("notification_type", "notificationType")
      if ($notificationType -eq "permission_prompt") {
        return $true
      }

      # Only Devin: other tools that read these hooks (VS Code Copilot Chat) also send PermissionRequest for tools that
      # need no decision. Claude Code and Copilot CLI are covered by the Notification above.
      $eventName = Get-PayloadValue -payload $payload -names @("hook_event_name", "hookEventName")
      if ($eventName -ne "PermissionRequest" -or [string]::IsNullOrWhiteSpace($env:DEVIN_PROJECT_DIR)) {
        return $false
      }

      # A PermissionRequest for AskUserQuestion / ExitPlanMode is the question or plan dialog, which the
      # InteractiveTool hook already reports; here it would only be a second, redundant red LED trigger.
      $toolName = Get-PayloadValue -payload $payload -names @("tool_name", "toolName")
      if (-not [string]::IsNullOrWhiteSpace($toolName) -and (Normalize-ToolName $toolName) -in @("ask_user", "exit_plan_mode")) {
        return $false
      }

      return $true
    }
    "ElicitationDialog" {
      $notificationType = Get-PayloadValue -payload $payload -names @("notification_type", "notificationType")
      return $notificationType -eq "elicitation_dialog"
    }
  }

  return $false
}

# A message that really waits for the user ends with the question or request, so only the closing
# paragraph is classified. Keywords earlier on ("permission", a quoted "should I", ...) are just
# prose; matching them lit the red LED for a message that merely described this classifier.
function Get-LastParagraph([string]$text) {
  if ([string]::IsNullOrWhiteSpace($text)) {
    return ""
  }

  $paragraphs = @($text.Trim() -split "\r?\n[ \t]*\r?\n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
  if ($paragraphs.Count -eq 0) {
    return ""
  }

  return [string]$paragraphs[$paragraphs.Count - 1]
}

function Get-MessageStatus($payload) {
  $text = (Get-LastParagraph (Get-TextFromPayload $payload)).ToLowerInvariant()
  if ([string]::IsNullOrWhiteSpace($text)) {
    return "done"
  }

  $allowPattern = "\b(allow|approve|permission|confirm|should i|may i|can i proceed|do you want me to|want me to proceed)\b"
  if ($text -match $allowPattern) {
    return "allow_action"
  }

  $needActionPattern = "\b(need you to|you need to|please (run|check|flash|verify|provide|send|look|test|press|click|type|confirm)|manual step|required from you|waiting for you|enter |turn on|connect the device)\b"
  if ($text -match $needActionPattern) {
    return "need_user_action"
  }

  return "done"
}

# A command that never ends by itself (a log tail, a server) is nothing the agent waits for; counting it
# would hold the light on Reasoning for the rest of the session. "timeout 60 esphome logs ..." does end.
function Test-Awaited([string]$command) {
  $endless = "\besphome\b.*\s(logs|dashboard)(\s|$)|\btail\s+(-\S+\s+)*-f\b|\b(npm|pnpm|yarn)\s+(run\s+)?(dev|start|serve|watch)\b|\bhttp\.server\b"
  return ($command -match "\btimeout\s+\d") -or ($command -notmatch $endless)
}

# Copilot's Stop payload does not list background work, but its transcript (events.jsonl) records it.
# Returns the command lines of the shells that are still running. The format is not documented (taken from
# the files in ~/.copilot/session-state), so anything unrecognised counts as not running.
function Get-CopilotRunningShells([string]$path) {
  $running = @{}   # shellId -> command line
  $commands = @{}  # toolCallId -> command line of a shell call that is not detached
  # Parsing every line is too slow for a long session, so only lines that can matter are parsed.
  $relevant = '"toolName":\s*"(stop_)?(powershell|bash)"|started in background|is still running|with exit code|shell(_detached)?_completed|"type":\s*"session\.(start|resume|shutdown)"'

  # Copilot is still writing the file.
  $stream = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
  $reader = New-Object IO.StreamReader($stream)
  try {
    while ($null -ne ($line = $reader.ReadLine())) {
      if ($line -notmatch $relevant) { continue }
      try { $event = $line | ConvertFrom-Json } catch { continue }
      $data = $event.data

      switch ($event.type) {
        "tool.execution_start" {
          if ($data.toolName -in @("powershell", "bash") -and -not $data.arguments.detach) {
            $commands[[string]$data.toolCallId] = [string]$data.arguments.command
          } elseif ($data.toolName -in @("stop_powershell", "stop_bash")) {
            $running.Remove([string]$data.arguments.shellId)
          }
        }
        "tool.execution_complete" {
          $lastLine = (([string]$data.result.content).TrimEnd() -split "\n")[-1].Trim()
          if ($lastLine -match '^<command (started in background with shellId: (?<id>[^>]+)>|with shellId: (?<id>\S+) is still running)') {
            $callId = [string]$data.toolCallId
            if ($commands.ContainsKey($callId)) { $running[$Matches.id] = $commands[$callId] }
          } elseif ($lastLine -match '^<(shellId: (?<id>.+?) completed|command with id: (?<id>.+?) exited) with exit code') {
            $running.Remove($Matches.id)
          }
        }
        "system.notification" {
          if ($data.kind.type -in @("shell_completed", "shell_detached_completed")) {
            $running.Remove([string]$data.kind.shellId)
          }
        }
        # Shells do not survive the Copilot process.
        { $_ -in @("session.start", "session.resume", "session.shutdown") } { $running.Clear() }
      }
    }
  } finally {
    $reader.Dispose()
  }

  return @($running.Values)
}

# Background work that will wake the agent again: its turn has ended, the task has not.
function Get-AwaitedWork($payload) {
  if ($null -eq $payload) {
    return
  }

  if ($payload.PSObject.Properties["background_tasks"]) {
    # Claude Code lists it. Subagents and the like have no command line, so they always count.
    return @($payload.background_tasks | Where-Object {
        $_ -and $_.status -notin @("completed", "failed", "killed") -and (Test-Awaited ([string]$_.command))
      })
  }

  $transcript = Get-PayloadValue -payload $payload -names @("transcript_path", "transcriptPath")
  if ($transcript -and (Split-Path -Leaf $transcript) -eq "events.jsonl" -and (Test-Path -LiteralPath $transcript)) {
    return @(Get-CopilotRunningShells $transcript | Where-Object { Test-Awaited $_ })
  }
}

function Resolve-Status($mode, $payload) {
  switch ($mode) {
    "reasoning" { return "reasoning" }
    "need_user_action" { return "need_user_action" }
    "allow_action" { return "allow_action" }
    "done" { return "done" }
    "idle" { return "idle" }
    "classify-stop" {
      $status = Get-MessageStatus $payload
      # A question to the user wins over background work: the user has to act either way.
      if ($status -eq "done") {
        try {
          $script:AwaitedCount = @(Get-AwaitedWork $payload).Count
        } catch {
          Write-HookLog "background check failed: $($_.Exception.Message)"
        }
        if ($script:AwaitedCount -gt 0) {
          return "reasoning"
        }
      }

      return $status
    }
  }

  return "reasoning"
}

# The USB transport (ESP32-C3 semaphore on a COM port, ai-helper-usb.ps1) is shared with the usage script and is
# optional: without the file everything below runs as before, over the HTTP webhook only.
$usbHelper = Join-Path $PSScriptRoot "ai-helper-usb.ps1"
if (Test-Path -LiteralPath $usbHelper) {
  . $usbHelper
} else {
  function Get-AiHelperTransport { return "http" }
  function Get-AiHelperWebhookHost { return "172.16.1.15" }
  function Find-AiHelperUsbPort { return $null }
  function Test-AiHelperDelivered([string]$Via) { return ($Via -like "*http*") }
  function Invoke-AiHelperSend([string[]]$UsbLines, [scriptblock]$Http, [switch]$Force) {
    $ok = $false
    try { $ok = [bool](& $Http) } catch {}
    return @{ sent = $ok; via = $(if ($ok) { "http" } else { "" }); why = $(if ($ok) { "" } else { "http: unreachable" }) }
  }
}

# USB first (the device is on the desk, no network involved); the HTTP webhook when USB is missing or busy.
# AI_HELPER_TRANSPORT=http|usb|both overrides that, see ai-helper-usb.ps1.
function Invoke-StatusWebhook($status) {
  $endpointMap = @{
    reasoning = "webhook_reasoning"
    need_user_action = "webhook_need_user_action"
    allow_action = "webhook_allow_action"
    done = "webhook_done"
    idle = "webhook_idle"
  }

  if (-not $endpointMap.ContainsKey($status)) {
    return "ignored"
  }

  $stateFile = Get-StateFile
  # An empty state file (e.g. caught mid-write by a parallel hook) reads as $null.
  # It holds "<status>|<transport that delivered it>"; older versions wrote just "<status>".
  $previous = if (Test-Path $stateFile) { Get-Content $stateFile -Raw } else { $null }
  $parts = ([string]$previous).Trim() -split "\|", 2
  if (-not $Force -and $parts[0] -eq $status) {
    # Skipped only when the last delivery reached every device the transport asks for (see Test-AiHelperDelivered):
    # a status that only reached USB is sent again to the HTTP device with "both", and the other way round.
    $via = if ($parts.Count -gt 1) { $parts[1] } else { "http" }
    if (Test-AiHelperDelivered $via) {
      return "unchanged"
    }
  }

  # A question (AskUserQuestion / ExitPlanMode) is also a permission request for Claude Code: a few seconds after the
  # red "need user action" it sends a permission_prompt notification, which would turn the light to "allow action" while the
  # question is still open. A permission prompt cannot be waiting for the user while the question is: it never replaces a
  # recent "need user action" (any later prompt of the agent starts with "reasoning" again, so nothing stays stuck).
  if (-not $Force -and $status -eq "allow_action" -and $parts[0] -eq "need_user_action" -and
      (Test-Path $stateFile) -and ((Get-Item $stateFile).LastWriteTime -gt (Get-Date).AddMinutes(-5))) {
    return "kept need_user_action"
  }

  $uri = "http://{0}/button/{1}/press" -f (Get-AiHelperWebhookHost), $endpointMap[$status]
  $http = {
    try {
      Invoke-WebRequest -Uri $uri -Method Post -Body "" -TimeoutSec 5 -UseBasicParsing | Out-Null
      return $true
    } catch {
      return $false
    }
  }.GetNewClosure()

  $sent = Invoke-AiHelperSend -UsbLines @($status) -Http $http -Force:$Force
  $note = if ($sent.why) { " ($($sent.why))" } else { "" }
  if ($sent.sent) {
    Set-Content -Path $stateFile -Value ("{0}|{1}" -f $status, $sent.via) -NoNewline
    return "sent via=$($sent.via)$note"
  }

  # Status sync must never block the agent.
  return "device unreachable$note"
}

# Run from ~/.claude/settings.json (user level, every workspace). Copilot CLI turns a failing
# permission-related hook into a denial, so nothing may escape: always exit 0.
# Nothing is ever written to stdout: UserPromptSubmit stdout is injected into Claude's context.
try {
  $payload = Read-HookPayload -raw $PayloadJson
  $script:HookCwd = Get-PayloadValue -payload $payload -names @("cwd")
  if ([string]::IsNullOrWhiteSpace($script:HookCwd) -and -not [string]::IsNullOrWhiteSpace($env:DEVIN_PROJECT_DIR)) {
    $script:HookCwd = $env:DEVIN_PROJECT_DIR
  }
  if (-not (Test-PayloadFilter -payload $payload -filter $PayloadFilter)) {
    $toolName = Get-PayloadValue -payload $payload -names @("tool_name", "toolName")
    $notificationType = Get-PayloadValue -payload $payload -names @("notification_type", "notificationType")
    Write-HookLog "mode=$Mode filter=$PayloadFilter payloadLength=$($PayloadJson.Length) tool=$toolName notification=$notificationType result=ignored"
    exit 0
  }

  $status = Resolve-Status -mode $Mode -payload $payload
  $result = if ($DryRun) { "dry-run" } else { Invoke-StatusWebhook -status $status }
  $awaiting = if ($script:AwaitedCount) { " awaiting=$($script:AwaitedCount)" } else { "" }
  Write-HookLog "mode=$Mode filter=$PayloadFilter status=$status result=$result$awaiting"
} catch {
  Write-HookLog "mode=$Mode filter=$PayloadFilter error=$($_.Exception.Message)"
}
exit 0
