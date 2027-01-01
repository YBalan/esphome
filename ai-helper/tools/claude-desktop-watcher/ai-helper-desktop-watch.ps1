<#
Drives the AI Helper from the Claude desktop app's Chat and Projects, which run no hooks.
It reads the NAMES OF THE BUTTONS in the Claude window through Windows UI Automation, never the conversation text:
  "Stop response" or "Stop" shown    -> reasoning
  an Allow / Deny button shown       -> allow_action
  a "Skip" button appears meanwhile  -> need_user_action  (question or connector card; one that was already on
                                        screen, left over in an old chat, does not count)
  none of these, after one of them   -> done
and hands the status to the installed ai-helper-status-sync.ps1 (claude-hooks/install.ps1), so USB / WiFi / MQTT
delivery is the same as for the hooks. Only a change is sent.
The button names come from UI Automation here on Windows, from a helper next to this file elsewhere:
  macOS  ai-helper-buttons-mac.swift (compiled by install-desktop-watcher.ps1; needs the Accessibility permission)
  Linux  ai-helper-buttons-linux.py  (AT-SPI)
A helper prints one line per poll: the names separated by tabs, or "!noapp" / "!unreadable" / "!untrusted".
Limits: it sees the conversation that is on screen; the button names are the English ones and can change with an app
update. -DryRun logs the changes without sending.
-App devin watches Devin Desktop instead. Its button names below are GUESSES: find the real ones with -Record (writes the
buttons that appear and disappear to record-<app>.log next to this file, sends nothing), then put them in
buttons-<app>.json next to this file, e.g. {"busy":"^Cancel$","allow":"^(Run|Accept)$","ask":"^Skip$"} (regular expressions;
only the keys to change).
 Keep this file ASCII (Windows PowerShell 5.1 and PowerShell 7).
#>
param(
  [ValidateSet('claude', 'devin')][string]$App = 'claude',
  [switch]$Record,
  [switch]$DryRun,
  [int]$PollMs = 700,
  [int]$RunSeconds = 0      # 0 = until stopped
)

$ErrorActionPreference = 'Stop'
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows
$userHome = if ($onWindows) { $env:USERPROFILE } else { $HOME }
$sync = Join-Path $userHome '.claude/hooks/ai-helper/ai-helper-status-sync.ps1'
if (-not $Record -and -not (Test-Path -LiteralPath $sync)) { throw "Not found: $sync (run claude-hooks/install.ps1 first)" }

$buttons = @{
  claude = @{ busy = '^(Stop response|Stop)$'; allow = '^(Allow|Allow once|Allow always|Always allow|Allow for this (chat|task)|Deny)$'; ask = '^Skip$' }
  devin  = @{ busy = '^(Stop|Stop generating|Cancel generation|Stop response)$'; allow = '^(Accept|Accept all|Run|Run command|Allow|Allow once|Always allow|Reject|Deny)$'; ask = '^Skip$' }
}[$App]
$custom = Join-Path $PSScriptRoot "buttons-$App.json"
if (Test-Path -LiteralPath $custom) {
  $json = Get-Content -Raw -LiteralPath $custom | ConvertFrom-Json
  foreach ($k in 'busy', 'allow', 'ask') { if ($json.$k) { $buttons[$k] = [string]$json.$k } }
}
# process / application names per OS
$appNames = @{ claude = @('claude', 'claude-desktop'); devin = @('devin', 'devin-desktop', 'windsurf') }[$App]

# one watcher per app and user session (-Record only looks, so it may run next to it)
$mutex = New-Object System.Threading.Mutex($false, "Local\AiHelperDesktopWatch-$App")
if (-not $Record -and -not $mutex.WaitOne(0)) { Write-Host 'Already running.'; exit 0 }

# This process runs for days: the stored settings must win over what it inherited when it was started, or a later
# install-usb / install-webhook (which change the stored user variables) would not reach it.
if ($onWindows) {
  foreach ($v in 'AI_HELPER_TRANSPORT', 'AI_HELPER_WEBHOOK_HOST') {
    if ([Environment]::GetEnvironmentVariable($v, 'User')) { [Environment]::SetEnvironmentVariable($v, $null, 'Process') }
  }
}

$helper = $null
if ($onWindows) {
  Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
  $Auto = [System.Windows.Automation.AutomationElement]
  $isButton = New-Object System.Windows.Automation.PropertyCondition($Auto::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
}

# $null = no Claude app; otherwise the names of its buttons
function Get-WindowsButtonNames {
  # the Claude desktop app, not the claude.exe of Claude Code, which has the same process name
  $ids = @(Get-Process $appNames -ErrorAction SilentlyContinue | Where-Object { $App -ne 'claude' -or $_.Path -like '*\WindowsApps\Claude_*' } | ForEach-Object { $_.Id })
  if (-not $ids.Count) { return $null }
  $names = New-Object System.Collections.Generic.List[string]
  $all = $Auto::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition)
  foreach ($w in @($all | Where-Object { $ids -contains $_.Current.ProcessId })) {
    foreach ($b in $w.FindAll([System.Windows.Automation.TreeScope]::Descendants, $isButton)) { $names.Add([string]$b.Current.Name) }
  }
  return , $names.ToArray()
}

function Start-Helper {
  $info = New-Object System.Diagnostics.ProcessStartInfo
  if ($IsMacOS) {
    $info.FileName = Join-Path $PSScriptRoot 'ai-helper-buttons-mac'
    $info.Arguments = "$PollMs $($appNames -join ' ')"
  } else {
    $info.FileName = 'python3'
    $info.Arguments = '"{0}" {1} {2}' -f (Join-Path $PSScriptRoot 'ai-helper-buttons-linux.py'), $PollMs, ($appNames -join ' ')
  }
  $info.UseShellExecute = $false
  $info.RedirectStandardOutput = $true
  return [System.Diagnostics.Process]::Start($info)
}

# 'none' when nothing is going on, $null when the window cannot be read right now (keep the previous state)
function Get-ButtonNames {
  if ($onWindows) {
    $names = Get-WindowsButtonNames
    if ($null -eq $names) { return 'noapp' }
  } else {
    if (-not $script:helper -or $script:helper.HasExited) { $script:helper = Start-Helper }
    $line = $script:helper.StandardOutput.ReadLine()
    if ($null -eq $line) { Start-Sleep -Seconds 5; return $null }
    if ($line -eq '!noapp') { return 'noapp' }
    if ($line -eq '!untrusted') { Write-Host 'No Accessibility permission yet: System Settings > Privacy & Security > Accessibility.'; return $null }
    if ($line.StartsWith('!')) { return $null }
    $names = $line -split "`t"
  }
  # no buttons, or only the window's own = the page is not exposed (yet)
  if (@($names).Count -le 3) { return $null }
  return , @($names)
}

function Get-DesktopState {
  $names = Get-ButtonNames
  if ($null -eq $names) { return $null }
  if ($names -is [string] -and $names -eq 'noapp') { return 'none' }
  if ($names -match $buttons.allow) { return 'allow_action' }
  # Claude: "Stop response" in a chat, "Stop" in a project session (both seen in the app)
  return Resolve-CardState ([bool]($names -match $buttons.busy)) ([bool]($names -match $buttons.ask))
}

# -Record: which buttons appear and disappear, to find the names of an app
if ($Record) {
  $log = Join-Path $PSScriptRoot "record-$App.log"
  $previous = @{}
  $end = (Get-Date).AddSeconds($(if ($RunSeconds -gt 0) { $RunSeconds } else { 240 }))
  Write-Host "Recording to $log. Use the app now: a long reply, then something that asks for approval."
  try {
    while ((Get-Date) -lt $end) {
      try { $names = Get-ButtonNames } catch { $names = $null }
      if ($null -ne $names -and -not ($names -is [string])) {
        $seen = @{}
        foreach ($n in $names) { if ($n) { $seen[$n.Substring(0, [Math]::Min(60, $n.Length))] = 1 } }
        $add = @($seen.Keys | Where-Object { -not $previous.ContainsKey($_) })
        $del = @($previous.Keys | Where-Object { -not $seen.ContainsKey($_) })
        if ($add.Count -or $del.Count) {
          $text = '{0:HH:mm:ss}  +[{1}]  -[{2}]' -f (Get-Date), ($add -join ' | '), ($del -join ' | ')
          Write-Host $text
          Add-Content -LiteralPath $log -Value $text -Encoding UTF8
        }
        $previous = $seen
      }
      if ($onWindows) { Start-Sleep -Milliseconds $PollMs }
    }
  } finally {
    if ($helper -and -not $helper.HasExited) { $helper.Kill() }
  }
  exit 0
}

# An unanswered card stays in its conversation for good, so only one that APPEARS while Claude is working counts.
$script:card = $false; $script:hadSkip = $false; $script:wasBusy = $false
function Resolve-CardState([bool]$busy, [bool]$skip) {
  if (-not $skip -or ($busy -and -not $script:wasBusy)) { $script:card = $false }
  if ($skip -and -not $script:hadSkip -and ($busy -or $script:wasBusy)) { $script:card = $true }
  $script:hadSkip = $skip; $script:wasBusy = $busy
  if ($script:card) { return 'need_user_action' }
  if ($busy) { return 'reasoning' }
  return 'none'
}

function Send-Status([string]$status) {
  Write-Host ('{0:HH:mm:ss}  {1}' -f (Get-Date), $status)
  if ($DryRun) { return }
  # a payload, so that the script does not wait on stdin; cwd names the source in hook.log, session_id keeps the
  # window's status apart from the conversations of the agents that run hooks
  & $sync -Mode $status -PayloadJson ('{{"cwd":"{0}-desktop-window","session_id":"{0}-desktop-window"}}' -f $App)
}

$state = 'none'
$quiet = 0
$until = if ($RunSeconds -gt 0) { (Get-Date).AddSeconds($RunSeconds) } else { [DateTime]::MaxValue }
try {
  while ((Get-Date) -lt $until) {
    try {
      $now = Get-DesktopState
      if ($now -eq 'none') {
        # two polls in a row: the buttons are redrawn now and then in the middle of a reply
        $quiet++
        if ($state -ne 'none' -and $quiet -ge 2) { $state = 'none'; Send-Status 'done' }
      } elseif ($now) {
        $quiet = 0
        if ($now -ne $state) { $state = $now; Send-Status $now }
      }
    } catch {
      # the window can go away while it is being read; try again at the next poll
    }
    # the helpers pace themselves; ReadLine waits for them
    if ($onWindows) { Start-Sleep -Milliseconds $PollMs }
  }
} finally {
  if ($helper -and -not $helper.HasExited) { $helper.Kill() }
  $mutex.ReleaseMutex()
}
