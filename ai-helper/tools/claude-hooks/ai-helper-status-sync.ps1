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
$script:Clock = [Diagnostics.Stopwatch]::StartNew()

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
    return ConvertFrom-HookJson $raw
  } catch {
    return $null
  }
}

# Keeping a hook quick: Windows PowerShell 5.1 takes about half a second to load each of the modules behind the everyday
# cmdlets (Microsoft.PowerShell.Utility: ConvertFrom-Json, Get-Date, Invoke-WebRequest, New-Object;
# Microsoft.PowerShell.Management: Join-Path, Test-Path, Get-Content), and Codex gives its Interrupt and SessionEnd hooks
# 3 seconds in all. So what runs on every hook here and in ai-helper-usb.ps1 calls .NET instead.
function ConvertFrom-HookJson([string]$text) {
  # PowerShell 7 has no JavaScriptSerializer, and its ConvertFrom-Json is quick.
  if ($PSVersionTable.PSEdition -eq "Core") { return $text | ConvertFrom-Json }
  [void][Reflection.Assembly]::LoadWithPartialName("System.Web.Extensions")
  $parser = [System.Web.Script.Serialization.JavaScriptSerializer]::new()     # what ConvertFrom-Json of 5.1 uses
  $parser.MaxJsonLength = [int]::MaxValue
  return ConvertTo-HookObject $parser.DeserializeObject($text)
}

# dictionaries -> objects with properties, as ConvertFrom-Json returns them
function ConvertTo-HookObject($value) {
  if ($value -is [System.Collections.IDictionary]) {
    $object = [psobject]::new()
    foreach ($key in $value.Keys) { $object.PSObject.Properties.Add([psnoteproperty]::new($key, (ConvertTo-HookObject $value[$key]))) }
    return $object
  }
  if ($value -is [System.Collections.IList]) { return , @(foreach ($item in $value) { ConvertTo-HookObject $item }) }
  return $value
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

function Get-StateDir {
  $dir = [IO.Path]::Combine((Get-HookTempDir), "ai-helper-status-hooks")
  if (-not [IO.Directory]::Exists($dir)) { [IO.Directory]::CreateDirectory($dir) | Out-Null }
  return $dir
}

function Get-StateFile {
  # What the device was last told: one file for every workspace, there is one device.
  return [IO.Path]::Combine((Get-StateDir), "ai-helper-status.txt")
}

# Only a guess, for the log tag and to keep the conversations of different agents apart: Codex and Copilot run their own
# installed copy (<CODEX_HOME>/hooks/ai-helper and <COPILOT_HOME>/hooks/ai-helper, whatever the home is called: the
# hooks.json next to "hooks", or hooks/ai-helper.json, names this script). The copy counts before the environment, which
# does not tell them apart: Copilot in VS Code sets the Claude variables too. Devin sets DEVIN_PROJECT_DIR and also runs
# Claude hooks it finds in ~/.claude, Claude Code sets CLAUDE_PROJECT_DIR/CLAUDECODE.
function Get-AgentName {
  if ($script:AgentName) { return $script:AgentName }
  $codex = $PSScriptRoot -match '[\\/]\.codex[\\/]'
  $copilot = $false
  if (-not $codex) {
    try {
      $codexHooks = [IO.Path]::Combine($PSScriptRoot, "..", "..", "hooks.json")   # never throws, however shallow the folder
      $codex = [IO.File]::Exists($codexHooks) -and [IO.File]::ReadAllText($codexHooks).Contains("ai-helper-status-sync.ps1")
      $copilotHooks = [IO.Path]::Combine($PSScriptRoot, "..", "ai-helper.json")
      $copilot = [IO.File]::Exists($copilotHooks) -and [IO.File]::ReadAllText($copilotHooks).Contains("ai-helper-status-sync.ps1")
    } catch {}
  }
  $script:AgentName = if ($codex) { "codex" }
                      elseif ($copilot) { "copilot" }
                      elseif ($env:DEVIN_PROJECT_DIR) { "devin" }
                      elseif ($env:CLAUDE_PROJECT_DIR -or $env:CLAUDECODE) { "claude" }
                      else { "other" }
  return $script:AgentName
}

function Write-HookLog($message) {
  # Small log so a misbehaving hook can be diagnosed from any agent (Claude Code, Copilot, Codex, Devin).
  # The hooks are user-level and run for every workspace, so each line says which one (cwd from the payload).
  # It never gets prompts or answers: statuses, event names, the ends of the session / turn ids, the folder.
  try {
    $log = [IO.Path]::Combine((Get-StateDir), "hook.log")
    if ([IO.File]::Exists($log) -and [IO.FileInfo]::new($log).Length -gt 100KB) {
      try { [IO.File]::Delete("$log.1"); [IO.File]::Move($log, "$log.1") } catch {}   # another hook may be doing the same
    }
    $where = if ($script:HookCwd) { " cwd=$($script:HookCwd)" } else { "" }
    $line = ("{0:yyyy-MM-ddTHH:mm:ss.fff} [{1}] {2}{3}" -f [DateTime]::Now, (Get-AgentName), $message, $where) + [Environment]::NewLine
    # Several hooks run at once: a line is not lost because another one has the file open.
    for ($i = 0; $i -lt 10; $i++) {
      try { [IO.File]::AppendAllText($log, $line); break } catch { [Threading.Thread]::Sleep(15) }
    }
  } catch {
    # Logging is best effort.
  }
}

# How long this hook took: "ms" inside the script, "proc" since its process started (that is what an agent's hook
# timeout counts; left out when the script runs inside a long-lived process such as the desktop watcher).
function Get-Timing {
  $text = " ms=$($script:Clock.ElapsedMilliseconds)"
  try {
    $age = ([DateTime]::Now - [Diagnostics.Process]::GetCurrentProcess().StartTime).TotalMilliseconds
    if ($age -lt 60000) { $text += " proc=$([int]$age)" }
  } catch {}
  return $text
}

# ---- one status per conversation -----------------------------------------------------------------------------
# There is one device and any number of conversations: Codex, Claude Code, Copilot and Devin, several at once. Each
# one's status is kept under its session id (never the folder: two conversations often share one), and the device shows
# the most urgent. So a conversation that starts or ends never wipes what another one reports.
$script:Rank = @{ need_user_action = 4; allow_action = 3; reasoning = 2; done = 1; idle = 0 }

# How long a status is believed without a new event of its conversation. Nothing runs a hook when an agent is killed
# (or when Claude Code is stopped with Esc), and such a leftover must not hide the other conversations for good.
function Get-StatusMinutes([string]$status) {
  switch ($status) {
    "done" { return 240 }
    "idle" { return 10 }     # kept only so that a late event of the finished turn is recognised
  }
  # working, or waiting for the user: long enough for a long command that reports nothing while it runs
  if ($env:AI_HELPER_SESSION_MINUTES -match '^\d{1,6}$') { return [int]$env:AI_HELPER_SESSION_MINUTES }
  return 60
}

# key -> @{ status; turn; ended (last finished turn); endedAt; at }. One tab separated line each; expired ones are left out.
function Read-Sessions([string]$path) {
  $table = @{}
  $now = [DateTime]::UtcNow.Ticks
  $lines = @()
  # A table that cannot be read is not an empty one: writing over it would forget every conversation. So try again
  # (a virus scanner may hold the file), and give the error up to the log after a while.
  for ($i = 0; [IO.File]::Exists($path); $i++) {
    try { $lines = [IO.File]::ReadAllLines($path); break }
    catch { if ($i -ge 20) { throw }; [Threading.Thread]::Sleep(10) }
  }
  foreach ($line in $lines) {
    $f = $line.Split("`t")
    if ($f.Length -ne 6 -or -not $script:Rank.ContainsKey($f[1])) { continue }
    $endedAt = [long]0; $at = [long]0
    if (-not [long]::TryParse($f[4], [ref]$endedAt) -or -not [long]::TryParse($f[5], [ref]$at)) { continue }
    if (($now - $at) -ge [TimeSpan]::TicksPerMinute * (Get-StatusMinutes $f[1])) { continue }
    $table[$f[0]] = @{ status = $f[1]; turn = $f[2]; ended = $f[3]; endedAt = $endedAt; at = $at }
  }
  return $table
}

# Written beside the file and then swapped in: a hook killed half way leaves the old table, not a broken one.
function Write-Sessions([string]$path, $table) {
  $lines = @(foreach ($key in $table.Keys) { $e = $table[$key]; ($key, $e.status, $e.turn, $e.ended, $e.endedAt, $e.at) -join "`t" })
  $temp = "$path.$PID.tmp"
  [IO.File]::WriteAllLines($temp, [string[]]$lines)
  for ($i = 0; ; $i++) {
    try {
      if ([IO.File]::Exists($path)) { [IO.File]::Replace($temp, $path, [NullString]::Value) } else { [IO.File]::Move($temp, $path) }
      return
    } catch {
      if ($i -ge 20) { try { [IO.File]::Delete($temp) } catch {}; throw }
      [Threading.Thread]::Sleep(10)
    }
  }
}

function Get-ShownStatus($table) {
  $shown = "idle"
  foreach ($entry in $table.Values) { if ($script:Rank[$entry.status] -gt $script:Rank[$shown]) { $shown = $entry.status } }
  return $shown
}

# Hooks of several conversations run at the same moment: one at a time reads, changes and writes the table. A locked
# file, not a named mutex: it is freed when a hook is killed, and it works the same on every OS. Nothing slow (no
# network, no serial port) happens while it is held, but on a busy machine a hook still holds it for some tenths of a
# second, so ten that start together need seconds to get through. Each waits up to $script:LockWaitMs; only if it stays
# busy longer does a hook go on without it, and may then lose what another one writes.
function Open-SessionLock([string]$dir) {
  $path = [IO.Path]::Combine($dir, "ai-helper-sessions.lock")
  $waited = [Diagnostics.Stopwatch]::StartNew()
  do {
    try { return [IO.File]::Open($path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
    catch { [Threading.Thread]::Sleep(15) }
  } while ($waited.ElapsedMilliseconds -lt $script:LockWaitMs)
  return $null
}

# Records what this conversation reports and returns what the device has to show:
# @{ shown = <status>; active = <conversations that are not idle>; note = "" or why the event changed nothing;
#    fresh = this is a new completion (not a second report of the same one) }
function Update-Sessions([string]$key, [string]$anonymous, [string]$status, [string]$turn, [bool]$endsTurn, [bool]$clearAll) {
  $dir = Get-StateDir
  $path = [IO.Path]::Combine($dir, "ai-helper-sessions.txt")
  $lock = Open-SessionLock $dir
  try {
    $now = [DateTime]::UtcNow.Ticks
    $table = if ($clearAll) { @{} } else { Read-Sessions $path }
    $old = $table[$key]
    $note = ""
    # Hooks run side by side: the PostToolUse of a turn can get here after its Stop or Interrupt did.
    if ($turn -and $old -and $old.ended -eq $turn -and $status -in @("reasoning", "allow_action", "need_user_action") -and
        ($now - $old.endedAt) -lt [TimeSpan]::TicksPerSecond * 30) {
      $note = "ignored reason=turn_already_completed"
    } elseif ($status -eq "allow_action") {
      # A question (AskUserQuestion / ExitPlanMode) is also a permission request for Claude Code: a few seconds after the
      # red "need user action" it sends a permission_prompt notification. The question is still open: it stays.
      foreach ($entry in @($old, $table[$anonymous])) {
        if ($entry -and $entry.status -eq "need_user_action" -and ($now - $entry.at) -lt [TimeSpan]::TicksPerMinute * 5) {
          $note = "kept need_user_action"
        }
      }
    }
    $fresh = (-not $note) -and $status -eq "done" -and (-not $old -or $old.status -ne "done" -or ($turn -and $old.turn -ne $turn))
    if (-not $note) {
      if ($key -ne $anonymous) { $table.Remove($anonymous) }
      if (-not $clearAll) {
        $ended = if ($endsTurn -and $turn) { $turn } elseif ($old) { $old.ended } else { "" }
        $endedAt = if ($endsTurn -and $turn) { $now } elseif ($old) { $old.endedAt } else { 0 }
        $table[$key] = @{ status = $status; turn = $turn; ended = $ended; endedAt = $endedAt; at = $now }
      }
      if (-not $DryRun) { Write-Sessions $path $table }
    }
    $active = @($table.Values | Where-Object { $_.status -ne "idle" }).Count
    return @{ shown = (Get-ShownStatus $table); active = $active; note = $note; fresh = $fresh
              previous = $(if ($old) { $old.status } else { "none" }) }
  } finally {
    if ($lock) { $lock.Dispose() }
  }
}

# what the light has to show now
function Get-CurrentStatus {
  $dir = Get-StateDir
  $lock = Open-SessionLock $dir
  try { return Get-ShownStatus (Read-Sessions ([IO.Path]::Combine($dir, "ai-helper-sessions.txt"))) }
  finally { if ($lock) { $lock.Dispose() } }
}

function Get-ShortId([string]$id) {
  if ($id.Length -le 6) { return $id }
  return $id.Substring($id.Length - 6)    # the end: Codex ids start with the time, so their beginnings look alike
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

# "nothing you need to do", "no manual step is required": the same words, but nothing is asked
function Test-Asked([string]$sentence, [string]$pattern) {
  foreach ($match in [regex]::Matches($sentence, $pattern)) {
    $clause = ($sentence.Substring(0, $match.Index) -split '[,;:()\u2013\u2014]| but ')[-1]
    if ($clause -notmatch "\b(nothing|nobody|no one|none|no|not|never|without)\b|n't\b") { return $true }
  }
  return $false
}

# Within that paragraph a word counts only in a sentence that asks for something: a question, or a request
# ("please confirm", "I need your approval"). "There's nothing to approve" is neither.
function Get-MessageStatus($payload) {
  $text = (Get-LastParagraph (Get-TextFromPayload $payload)).ToLowerInvariant().Replace([string][char]0x2019, "'")
  if ([string]::IsNullOrWhiteSpace($text)) {
    return "done"
  }

  # quoted text and code are mentioned, not asked
  $text = $text -replace '`[^`\r\n]*`|"[^"\r\n]*"|\u201c[^\u201d\r\n]*\u201d', ' '
  # a line that merely wraps belongs to the line before it; then one sentence or list item each
  $text = $text -replace '\r?\n(?![ \t]*(?:[-*+>|#]|\d+[.)])[ \t])', ' '
  $sentences = $text -split '\r?\n|(?<=[.!?][*_)\]]{0,3})(?<![a-z]\.[a-z]\.)[ \t]+'

  $start = '^[ \t]*(?:(?:[-*+>]|\d+[.)])[ \t]+)?[*_ \t]*(?:(?:then|now|just|first|next),? )?'    # also after a list marker
  $clauseStart = "(?:$start|[,;:] +(?:(?:then|now|just),? )?)"
  $needVerbs = "run|check|flash|verify|provide|send|look|test|press|click|type|confirm|enter|turn on|connect"

  $allowQuestion = "\b(allow|approve|approval|permission|confirm|confirmation|proceed|should i|shall i|may i|(?:do you )?want me to|would you like me to)\b"
  $allowRequest = @("\bplease (?:allow|approve|confirm)\b",
    "$start(?:approve|confirm|allow (?:the|this|it|me))\b",
    "$start(?:reply|type|press|click|say)\b.*\b(?:allow|approve|confirm)\b",
    "$start(?:should i|shall i|may i|(?:do you )?want me to|would you like me to)\b") -join "|"
  $allowUnlessNegated = @("\b(?:i|we) (?:still )?need (?:your )?(?:permission|approval|confirmation)\b",
    "\b(?:needs?|requires?|awaiting|waiting (?:for|on)) your (?:permission|approval|confirmation|ok|okay|go-ahead)\b",
    "\b(?:once|after|if) you (?:allow|approve|confirm)\b",
    "\b(?:you(?:'ll| will)? (?:need|have) to|needs? you to) (?:allow|approve|confirm)\b") -join "|"
  $needQuestion = "\b(?:enter|turn on|connect the device)\b|\b(?:can|could|would|will) you (?:please )?(?:$needVerbs)\b"
  $needRequest = "\bplease (?:$needVerbs)\b|$clauseStart(?:enter|turn on|connect the device)\b"
  $needUnlessNegated = "\b(?:need you to|you need to|manual step|required from you|waiting for you)\b"

  $status = "done"
  foreach ($sentence in $sentences) {
    $question = $sentence -match '\?[*_)\] \t]*$'
    if (($question -and $sentence -match $allowQuestion) -or $sentence -match $allowRequest -or (Test-Asked $sentence $allowUnlessNegated)) {
      return "allow_action"
    }
    if (($question -and $sentence -match $needQuestion) -or $sentence -match $needRequest -or (Test-Asked $sentence $needUnlessNegated)) {
      $status = "need_user_action"
    }
  }

  return $status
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

# ---- the Codex transcript -------------------------------------------------------------------------------------
# It grows to many megabytes, so what is looked for is searched backwards from its end. One byte is read as one
# character, so a read may start or end anywhere. Inside a message or a tool output the quotes are escaped: a key with
# plain quotes is one of Codex's own records.
function Open-Transcript([string]$path) {
  return [IO.FileStream]::new($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
}

function Read-TranscriptText($stream, [long]$from, [int]$length) {
  $bytes = [byte[]]::new([int][Math]::Min([long]$length, $stream.Length - $from))
  $stream.Position = $from
  $count = 0
  while ($count -lt $bytes.Length) {
    $read = $stream.Read($bytes, $count, $bytes.Length - $count)
    if ($read -le 0) { break }
    $count += $read
  }
  return [Text.Encoding]::GetEncoding(28591).GetString($bytes, 0, $count)
}

# Where the last $key that starts before $end is, or -1.
function Find-InTranscript($stream, [string]$key, [long]$end) {
  for (; $end -gt 0; $end -= 1MB) {
    $start = [Math]::Max([long]0, $end - 1MB)
    # a block reaches into the one after it: the key may span both
    $at = (Read-TranscriptText $stream $start ($end - $start + $key.Length - 1)).LastIndexOf($key, [StringComparison]::Ordinal)
    if ($at -ge 0) { return $start + $at }
  }
  return -1
}

# Codex can have a reviewer agent decide the approvals ("auto_review"). Its PermissionRequest hook runs all the same,
# though nobody is asked, and the payload does not say which of the two it is. The transcript does: every turn writes
# its settings there. The last one counts.
function Test-CodexAutoReview([string]$path) {
  if (-not $path) { return $false }
  try {
    $stream = Open-Transcript $path
    try {
      $key = '"approvals_reviewer":"'
      $at = Find-InTranscript $stream $key $stream.Length
      if ($at -ge 0) { return (Read-TranscriptText $stream ($at + $key.Length) 40) -match '^(auto_review|guardian_subagent)"' }
    } finally {
      $stream.Dispose()
    }
  } catch {}
  return $false       # not known: the light asks for you, as it did before
}

# Codex writes its plan limits to the transcript after every answer (a "token_count" record with "rate_limits"), so the
# usage gauge needs no request. Returns @{ time = <ticks>; used = <percent of the 5 hour window>; resets = <unix seconds> }.
function Get-CodexRateLimit([string]$path) {
  if (-not $path) { return $null }
  try {
    $stream = Open-Transcript $path
    try {
      $end = $stream.Length
      for ($i = 0; $i -lt 3; $i++) {       # a record of another kind can hold the same key: then look further back
        $at = Find-InTranscript $stream '"rate_limits":{' $end
        if ($at -lt 0) { break }
        $from = [Math]::Max([long]0, $at - 16KB)
        $text = Read-TranscriptText $stream $from 32KB
        $start = $text.LastIndexOf([char]10, [int]($at - $from)) + 1
        $stop = $text.IndexOf([char]10, [int]($at - $from))
        if ($stop -lt 0) { $stop = $text.Length }
        try {
          $record = ConvertFrom-HookJson $text.Substring($start, $stop - $start)
          $window = $record.payload.rate_limits.primary
          if ($record.payload.type -eq "token_count" -and $null -ne $window.used_percent -and $window.resets_at) {
            return @{ time = ([DateTime]$record.timestamp).ToUniversalTime().Ticks
                      used = [double]$window.used_percent; resets = [long]$window.resets_at }
          }
        } catch {}
        $end = $at
      }
    } finally {
      $stream.Dispose()
    }
  } catch {}
  return $null
}

# What is left of the 5 hour window, to the device's usage gauge, tagged "Codex". The newest record seen wins: a
# conversation that was idle for a while must not take the gauge back to what it knew then. Returns the note for the log.
function Sync-CodexUsage([string]$transcript) {
  $usageScript = [IO.Path]::Combine($PSScriptRoot, "ai-helper-usage-sync.ps1")
  if (-not [IO.File]::Exists($usageScript)) { return "" }

  $limit = Get-CodexRateLimit $transcript
  $memory = [IO.Path]::Combine((Get-StateDir), "ai-helper-codex-usage.txt")
  try {
    $f = [IO.File]::ReadAllText($memory).Split("|")
    if (-not $limit -or [long]$f[0] -gt $limit.time) { $limit = @{ time = [long]$f[0]; used = [double]$f[1]; resets = [long]$f[2] } }
  } catch {}
  if (-not $limit) { return "" }
  try { [IO.File]::WriteAllText($memory, "$($limit.time)|$($limit.used)|$($limit.resets)") } catch {}
  if ($limit.resets -le [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) { return "" }    # that window is over

  $left = [Math]::Max(0, [Math]::Min(100, [int][Math]::Round(100 - $limit.used)))
  try { $null = & $usageScript -Override $left -Source "Codex" } catch { return " usage=failed" }
  return " usage=$left"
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
  if ($transcript -and [IO.Path]::GetFileName($transcript) -eq "events.jsonl" -and [IO.File]::Exists($transcript)) {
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
  $previous = $null
  try { if ([IO.File]::Exists($stateFile)) { $previous = [IO.File]::ReadAllText($stateFile) } } catch {}
  $parts = ([string]$previous).Trim() -split "\|", 2
  if (-not $Force -and -not $script:Refresh -and $parts[0] -eq $status) {
    # Skipped only when the last delivery reached every device the transport asks for (see Test-AiHelperDelivered):
    # a status that only reached USB is sent again to the HTTP device with "both", and the other way round.
    $via = if ($parts.Count -gt 1) { $parts[1] } else { "http" }
    if (Test-AiHelperDelivered $via) {
      return "unchanged"
    }
  }

  $uri = "http://{0}/button/{1}/press" -f (Get-AiHelperWebhookHost), $endpointMap[$status]
  $timeout = $script:SendTimeoutMs
  $http = {
    try {
      # the request Invoke-WebRequest -Method Post -Body "" makes, without loading its module
      $request = [System.Net.WebRequest]::Create($uri)
      $request.Method = "POST"
      $request.ContentType = "application/x-www-form-urlencoded"
      $request.ContentLength = 0
      $request.Timeout = $timeout
      $request.GetResponse().Close()
      return $true
    } catch {
      return $false
    }
  }.GetNewClosure()

  # Noted as not delivered first: if this process is killed while sending (Codex gives its Interrupt and SessionEnd
  # hooks 3 seconds), the next hook must not take the older status for what the device shows.
  try { [IO.File]::WriteAllText($stateFile, "$status|") } catch {}
  $sent = Invoke-AiHelperSend -UsbLines @($status) -Http $http -Force:$Force
  $note = if ($sent.why) { " ($($sent.why))" } else { "" }
  if ($sent.sent) {
    try { [IO.File]::WriteAllText($stateFile, ("{0}|{1}" -f $status, $sent.via)) } catch {}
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

  $agent = Get-AgentName
  $eventName = Get-PayloadValue -payload $payload -names @("hook_event_name", "hookEventName")
  $sessionId = Get-PayloadValue -payload $payload -names @("session_id", "sessionId")
  $turnId = Get-PayloadValue -payload $payload -names @("turn_id", "turnId")
  $ids = ""
  if ($eventName) { $ids += " event=$eventName" }
  if ($sessionId) { $ids += " session=$(Get-ShortId $sessionId)" }
  if ($turnId) { $ids += " turn=$(Get-ShortId $turnId)" }

  # Codex Desktop runs short hidden conversations of its own next to yours: after an answer one starts, gets a prompt
  # and is interrupted, and it never stops. They are not saved to disk, so their hooks carry no transcript.
  if ($agent -eq "codex" -and $payload -and $payload.PSObject.Properties["transcript_path"] -and
      -not $payload.transcript_path -and $env:AI_HELPER_CODEX_EPHEMERAL -ne "show") {
    Write-HookLog "mode=$Mode filter=$PayloadFilter result=ignored reason=hidden_codex_thread$ids$(Get-Timing)"
    exit 0
  }

  $status = Resolve-Status -mode $Mode -payload $payload
  if ($agent -eq "codex" -and $status -eq "allow_action" -and
      (Test-CodexAutoReview (Get-PayloadValue -payload $payload -names @("transcript_path")))) {
    $status = "reasoning"
    $ids += " reason=auto_review"
  }
  # Codex ends these two after 3 seconds: do not wait long for a device that does not answer, nor for the other hooks.
  $brief = $agent -eq "codex" -and $eventName -in @("Interrupt", "SessionEnd")
  $script:SendTimeoutMs = if ($brief) { 1000 } else { 5000 }
  $script:LockWaitMs = if ($brief) { 1500 } else { 5000 }

  # Put it on record first: that is quick. Loading the transport and reaching the device is the slow part.
  # -Force without a conversation is somebody by hand (set-idle, diagnose-mqtt): idle forgets every conversation, any
  # other status is sent as asked.
  $manual = $Force -and -not $sessionId
  $useTable = -not ($manual -and $status -ne "idle")
  $state = @{ shown = $status; active = 0; note = ""; fresh = $false; previous = "none" }
  if ($useTable) {
    $anonymous = "${agent}:-"
    $key = if ($sessionId) { "${agent}:$($sessionId -replace '\s', '_')" } else { $anonymous }
    $endsTurn = ($Mode -in @("classify-stop", "done", "idle")) -and ($status -ne "reasoning")
    $state = Update-Sessions -key $key -anonymous $anonymous -status $status -turn ([string]$turnId -replace '\s', '_') `
      -endsTurn $endsTurn -clearAll ($manual -and $status -eq "idle")
  }
  $shown = $state.shown
  # The device can change what it shows by itself ("Done Auto Idle", its web page), so a new completion is sent even
  # when done was the last thing it was told.
  $script:Refresh = $state.fresh -and $shown -eq "done"

  # The USB transport (ESP32-C3 semaphore on a COM port, ai-helper-usb.ps1) is shared with the usage script and is
  # optional: without the file everything below runs as before, over the HTTP webhook only.
  $usbHelper = [IO.Path]::Combine($PSScriptRoot, "ai-helper-usb.ps1")
  if ([IO.File]::Exists($usbHelper)) {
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

  if ($DryRun) {
    $result = "dry-run"
  } else {
    $result = Invoke-StatusWebhook -status $shown
    # Another conversation may have reported while this one was sending (that can take seconds), and its send may have
    # arrived first: look again and send what holds now, so the last one to reach the device is not out of date.
    for ($i = 0; $i -lt 2 -and $useTable -and $result -like "sent*"; $i++) {
      $current = Get-CurrentStatus
      if ($current -eq $shown) { break }
      $shown = $current
      $script:Refresh = $false
      $result = Invoke-StatusWebhook -status $shown
    }
  }
  if ($state.note) { $result = if ($result -eq "unchanged") { $state.note } else { "$($state.note); $result" } }
  $awaiting = if ($script:AwaitedCount) { " awaiting=$($script:AwaitedCount)" } else { "" }
  # The same two events as Claude Code's usage hook. Not when the device did not answer: that would be a second wait.
  $usage = ""
  if ($agent -eq "codex" -and $eventName -in @("UserPromptSubmit", "Stop") -and -not $DryRun -and $result -notlike "*unreachable*") {
    $usage = Sync-CodexUsage (Get-PayloadValue -payload $payload -names @("transcript_path"))
  }
  Write-HookLog "mode=$Mode filter=$PayloadFilter status=$status result=$result$usage$awaiting$ids previous=$($state.previous) device=$shown sessions=$($state.active)$(Get-Timing)"
} catch {
  Write-HookLog "mode=$Mode filter=$PayloadFilter error=$($_.Exception.Message)"
}
exit 0
