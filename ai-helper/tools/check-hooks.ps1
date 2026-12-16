#!/usr/bin/env pwsh
<#
Checks that the hook definitions of every agent say the same thing, so a change made for one agent cannot silently be
missing for another (a merge once left a hard-coded powershell.exe in the Claude template and no bash command in the
Copilot one). Static: it reads the files, changes nothing and needs no agent installed.

  powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\tools\check-hooks.ps1        (VS Code task: "AI Helper: check hooks consistency")
  pwsh -NoProfile -File ai-helper/tools/check-hooks.ps1                                        exit 1 = something is inconsistent

Agents and where they get their hooks:
  Claude Code  claude-hooks/settings-hooks.json   {{POWERSHELL}} / {{HOME}} become powershell.exe or the absolute path of pwsh per OS (install.ps1)
  Devin        the same ~/.claude hooks (it reads Claude's settings.json), so it is covered by the Claude checks
  Copilot      copilot-hooks/ai-helper.json       a "powershell" command (Windows) and a "bash" command (macOS/Linux, {{PWSH}} = the absolute path of pwsh) per hook
  Codex        codex-hooks/hooks.template.json    {{POWERSHELL}} -File "{{SCRIPT}}" per OS (install.ps1)
What it checks:
  1. every command runs the status script (or, for Claude, the usage script) with a -Mode / -PayloadFilter the script accepts
  2. the events all agents have (SessionStart, UserPromptSubmit, PostToolUse, Stop, SessionEnd) map to the same mode
  3. Claude and Codex commands start with {{POWERSHELL}} (no hard-coded shell); every Copilot hook has both the
     powershell and the bash command ({{PWSH}}, never a bare pwsh: the PATH of an agent started from Finder / the Dock
     lacks Homebrew), and they agree on mode and filter
  4. events that only some agents have are the ones listed under $knownDifferences below (a new one must be added there on purpose)
  5. timeouts: 10 s everywhere, except the Codex events that Codex caps at 3 s
  6. every .ps1 under tools/ is ASCII (Windows PowerShell 5.1 reads a file without a BOM as ANSI) and parses
Works on Windows PowerShell 5.1 and PowerShell 7. Keep this file ASCII.
#>
$ErrorActionPreference = 'Stop'
$tools = $PSScriptRoot
$problems = New-Object System.Collections.Generic.List[string]
function Fail([string]$m) { $script:problems.Add($m); Write-Host "  FAIL  $m" -ForegroundColor Red }
function Pass([string]$m) { Write-Host "  ok    $m" }

# what the status script accepts
$statusText = [IO.File]::ReadAllText((Join-Path $tools 'claude-hooks/ai-helper-status-sync.ps1'))
$validModes = [regex]::Match($statusText, '(?s)ValidateSet\(([^)]*)\)\]\s*\[string\]\$Mode').Groups[1].Value -split ',' | ForEach-Object { $_.Trim().Trim('"').Trim("'") } | Where-Object { $_ }
$validFilters = [regex]::Match($statusText, '(?s)ValidateSet\(([^)]*)\)\]\s*\[string\]\$PayloadFilter').Groups[1].Value -split ',' | ForEach-Object { $_.Trim().Trim('"').Trim("'") } | Where-Object { $_ }
if (-not $validModes -or -not $validFilters) { throw 'Could not read the ValidateSet of -Mode / -PayloadFilter from ai-helper-status-sync.ps1' }

function Get-Hook([string]$agent, [string]$event, $matcher, [string]$command, $timeout, [string]$bash) {
  $script = if ($command -match 'ai-helper-usage-sync\.ps1') { 'usage' } elseif ($command -match 'ai-helper-status-sync\.ps1|\{\{SCRIPT\}\}') { 'status' }   # Codex: {{SCRIPT}} is the status script else { 'other' }
  $mode = [regex]::Match($command, '-Mode\s+(\S+)').Groups[1].Value
  $filter = [regex]::Match($command, '-PayloadFilter\s+(\S+)').Groups[1].Value
  [pscustomobject]@{ Agent = $agent; Event = $event; Matcher = [string]$matcher; Script = $script; Mode = $mode; Filter = $(if ($filter) { $filter } else { 'None' }); Timeout = $timeout; Command = $command; Bash = $bash }
}

$hooks = New-Object System.Collections.Generic.List[object]
foreach ($pair in @(@('claude', 'claude-hooks/settings-hooks.json'), @('codex', 'codex-hooks/hooks.template.json'))) {
  $json = Get-Content -Raw -Encoding UTF8 (Join-Path $tools $pair[1]) | ConvertFrom-Json
  foreach ($e in $json.hooks.PSObject.Properties) {
    foreach ($g in @($e.Value)) { foreach ($h in @($g.hooks)) { $hooks.Add((Get-Hook $pair[0] $e.Name $g.matcher ([string]$h.command) $h.timeout $null)) } }
  }
}
$copilotJson = Get-Content -Raw -Encoding UTF8 (Join-Path $tools 'copilot-hooks/ai-helper.json') | ConvertFrom-Json
foreach ($e in $copilotJson.hooks.PSObject.Properties) {
  foreach ($h in @($e.Value)) { $hooks.Add((Get-Hook 'copilot' $e.Name $h.matcher ([string]$h.powershell) $h.timeoutSec ([string]$h.bash))) }
}

Write-Host 'Hook definitions (agent / event / matcher -> script mode filter):'
$hooks | Sort-Object Agent, Event | ForEach-Object { Write-Host ('  {0,-8} {1,-18} {2,-36} -> {3,-6} {4} {5}' -f $_.Agent, $_.Event, $_.Matcher, $_.Script, $_.Mode, $(if ($_.Filter -ne 'None') { $_.Filter } else { '' })) }
Write-Host ''

# 1. every command runs one of our scripts with values the script accepts
foreach ($h in $hooks) {
  $where = "$($h.Agent) $($h.Event) $($h.Matcher)".Trim()
  if ($h.Script -eq 'other') { Fail "$where does not run ai-helper-status-sync.ps1 or ai-helper-usage-sync.ps1"; continue }
  if ($h.Script -eq 'usage') { if ($h.Agent -ne 'claude') { Fail "$where runs the usage script (Claude plan gauge); only Claude has it" }; continue }
  if ($h.Mode -notin $validModes) { Fail "$where uses -Mode '$($h.Mode)', which the status script does not accept ($($validModes -join ', '))" }
  if ($h.Filter -notin $validFilters) { Fail "$where uses -PayloadFilter '$($h.Filter)', which the status script does not accept" }
  if ($h.Agent -eq 'copilot' -and $h.Bash) {
    $bm = [regex]::Match($h.Bash, '-Mode\s+(\S+)').Groups[1].Value
    $bf = [regex]::Match($h.Bash, '-PayloadFilter\s+(\S+)').Groups[1].Value
    if (-not $bf) { $bf = 'None' }
    if ($bm -ne $h.Mode -or $bf -ne $h.Filter) { Fail "${where}: the bash command ($bm $bf) differs from the powershell command ($($h.Mode) $($h.Filter))" }
  }
}
if (-not $problems.Count) { Pass 'every command runs a script of ours with an accepted -Mode / -PayloadFilter (Copilot: bash = powershell)' }

# 2. the common events map to the same mode everywhere
$common = [ordered]@{ SessionStart = 'idle'; UserPromptSubmit = 'reasoning'; PostToolUse = 'reasoning'; Stop = 'classify-stop'; SessionEnd = 'idle' }
$before = $problems.Count
foreach ($agent in 'claude', 'copilot', 'codex') {
  foreach ($ev in $common.Keys) {
    $m = @($hooks | Where-Object { $_.Agent -eq $agent -and $_.Event -eq $ev -and $_.Script -eq 'status' })
    if ($m.Count -ne 1) { Fail "$agent has $($m.Count) status hooks for $ev (expected 1)" }
    elseif ($m[0].Mode -ne $common[$ev]) { Fail "$agent $ev uses -Mode $($m[0].Mode); the other agents use $($common[$ev])" }
  }
}
if ($problems.Count -eq $before) { Pass ('the common events map identically: ' + (($common.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ', ')) }

# 3. no hard-coded shell, both Copilot commands present
$before = $problems.Count
foreach ($h in ($hooks | Where-Object { $_.Agent -in 'claude', 'codex' })) {
  if (-not $h.Command.StartsWith('{{POWERSHELL}}')) { Fail "$($h.Agent) $($h.Event): the command must start with {{POWERSHELL}} (install.ps1 picks powershell.exe or pwsh), found: $($h.Command.Substring(0, [Math]::Min(40, $h.Command.Length)))" }
  if ($h.Command -match 'USERPROFILE|\\Users\\' ) { Fail "$($h.Agent) $($h.Event): the command has a hard-coded Windows home; use {{HOME}} (Claude) or {{SCRIPT}} (Codex)" }
}
foreach ($h in ($hooks | Where-Object { $_.Agent -eq 'copilot' })) {
  if (-not $h.Command) { Fail "copilot $($h.Event) $($h.Matcher): no powershell command (Windows)" }
  if (-not $h.Bash) { Fail "copilot $($h.Event) $($h.Matcher): no bash command (macOS/Linux)" }
  elseif (-not $h.Bash.Contains('{{PWSH}} -NoProfile')) { Fail "copilot $($h.Event) $($h.Matcher): the bash command must start PowerShell as {{PWSH}} (install.ps1 puts in its absolute path; a bare pwsh is not found by an agent started from Finder / the Dock)" }
  elseif ($h.Bash -match '(^|[\s;&|(])pwsh\b') { Fail "copilot $($h.Event) $($h.Matcher): the bash command has a bare pwsh; use {{PWSH}}" }
}
if ($problems.Count -eq $before) { Pass 'no hard-coded shell in the Claude/Codex templates; every Copilot hook has a powershell and a bash command' }

# 4. events only some agents have, on purpose
$knownDifferences = @{
  'claude'  = @('PreToolUse', 'PermissionRequest', 'Notification')   # question/plan tools, Devin permission events, permission_prompt / elicitation_dialog
  'copilot' = @('Notification')                                      # no PreToolUse / PermissionRequest: fail-closed there (see copilot-hooks/README.md)
  'codex'   = @('PermissionRequest', 'Interrupt')                    # Codex has no question event and no Notification; Interrupt exists only there
}
$before = $problems.Count
$allEvents = $hooks | ForEach-Object { $_.Event } | Sort-Object -Unique
foreach ($ev in $allEvents) {
  if ($common.Contains($ev)) { continue }
  foreach ($agent in 'claude', 'copilot', 'codex') {
    $has = [bool]($hooks | Where-Object { $_.Agent -eq $agent -and $_.Event -eq $ev })
    if ($has -and $knownDifferences[$agent] -notcontains $ev) { Fail "$agent has an event ($ev) that is not in `$knownDifferences: add it there on purpose (and to the agent's README) or remove it" }
  }
}
if ($problems.Count -eq $before) { Pass ('events that only some agents have are the known ones: ' + (($knownDifferences.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name): $($_.Value -join '/')" }) -join '; ')) }

# 5. timeouts
$before = $problems.Count
foreach ($h in $hooks) {
  $expected = if ($h.Agent -eq 'codex' -and $h.Event -in 'Interrupt', 'SessionEnd') { 3 } else { 10 }
  if ([int]$h.Timeout -ne $expected) { Fail "$($h.Agent) $($h.Event): timeout $($h.Timeout), expected $expected" }
}
if ($problems.Count -eq $before) { Pass 'timeouts: 10 s, Codex Interrupt/SessionEnd 3 s (its maximum)' }

# 6. every script is ASCII and parses
$before = $problems.Count
foreach ($f in Get-ChildItem -Path $tools -Filter *.ps1 -Recurse) {
  $bytes = [IO.File]::ReadAllBytes($f.FullName)
  if (@($bytes | Where-Object { $_ -gt 127 }).Count) { Fail "$($f.FullName.Substring($tools.Length + 1)) has non-ASCII characters (Windows PowerShell 5.1 would misread them)" }
  $errors = $null
  [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errors)
  if ($errors) { Fail "$($f.Name) does not parse: $($errors[0].Message)" }
}
if ($problems.Count -eq $before) { Pass 'every .ps1 under tools/ is ASCII and parses' }

Write-Host ''
if ($problems.Count) { Write-Host "$($problems.Count) problem(s)." -ForegroundColor Red; exit 1 }
Write-Host 'All hook definitions are consistent.' -ForegroundColor Green
exit 0
