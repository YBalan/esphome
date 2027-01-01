# Tests tools/codex-hooks/install.ps1 in a SANDBOX folder (-CodexDir), on Windows (PowerShell 5.1 and 7), macOS and Linux (the
# Docker test runs it too). Codex is not needed and not started; nothing outside the sandbox is written (HOME and TEMP point
# into it). Codex trusts a hook by its position (event, group, hook), so the point is that nothing moves on a second install.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\tools\unix-test\codex-test.ps1 -Tools ai-helper\tools
#   pwsh -NoProfile -File ai-helper/tools/unix-test/codex-test.ps1 -Tools ai-helper/tools [-PsHost <powershell exe>] [-Keep]
# Keep this file ASCII (Windows PowerShell 5.1 reads a file without a BOM as ANSI).
param(
  [Parameter(Mandatory = $true)][string]$Tools,
  [string]$PsHost,
  [switch]$Keep
)
$ErrorActionPreference = 'Continue'
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows
if (-not $PsHost) { $PsHost = (Get-Process -Id $PID).Path }
$psArgs = if ($onWindows) { @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File') } else { @('-NoProfile', '-File') }
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:fail = 0
$script:count = 0

function Check([string]$name, [bool]$ok, [string]$detail = '') {
  $script:count++
  if ($ok) { Write-Host "  ok    $name" } else { Write-Host "  FAIL  $name  $detail"; $script:fail++ }
}

$installer = Join-Path (Resolve-Path -LiteralPath $Tools).Path 'codex-hooks/install.ps1'
if (-not (Test-Path -LiteralPath $installer)) { Write-Host "Not in -Tools: codex-hooks/install.ps1"; exit 2 }

$root = Join-Path ([IO.Path]::GetTempPath()) ('ai-helper-codex-test-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$envNames = 'HOME', 'TEMP', 'TMP', 'TMPDIR', 'CODEX_HOME', 'AI_HELPER_CODEX_DETECT', 'CLAUDECODE', 'CLAUDE_PROJECT_DIR', 'DEVIN_PROJECT_DIR'
$savedEnv = @{}
foreach ($n in $envNames) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n) }

function Invoke-Script([string]$path, [string[]]$arguments = @()) {
  $out = (& $PsHost @psArgs $path @arguments 2>&1 | Out-String)
  return [pscustomobject]@{ Rc = $LASTEXITCODE; Out = $out }
}
function Invoke-Codex([string[]]$arguments = @()) { return (Invoke-Script $installer (@('-CodexDir', $codexDir) + $arguments)) }
function Read-Hooks { return ((Get-Content -Raw -Encoding UTF8 -LiteralPath $hooksPath) | ConvertFrom-Json) }
function Save-Hooks($object) { [IO.File]::WriteAllText($hooksPath, ($object | ConvertTo-Json -Depth 20), $utf8NoBom) }
# the Stop event as one line: groups separated by "|", the hooks of a group by "+"; "ours" for ours
function Get-Layout {
  return ((@((Read-Hooks).hooks.Stop) | ForEach-Object {
        (@($_.hooks) | ForEach-Object { if ([string]$_.command -match 'ai-helper-status-sync') { 'ours' } else { [string]$_.command } }) -join '+'
      }) -join '|')
}
function New-Foreign([string]$command) { return [pscustomobject]@{ type = 'command'; command = $command; timeout = 10 } }

try {
  New-Item -ItemType Directory -Force -Path $root, (Join-Path $root 'tmp') | Out-Null
  $env:HOME = $root; $env:TEMP = Join-Path $root 'tmp'; $env:TMP = $env:TEMP; $env:TMPDIR = $env:TEMP
  foreach ($n in 'CODEX_HOME', 'CLAUDECODE', 'CLAUDE_PROJECT_DIR', 'DEVIN_PROJECT_DIR') { Remove-Item "Env:$n" -ErrorAction SilentlyContinue }
  $env:AI_HELPER_CODEX_DETECT = 'home'

  $codexDir = Join-Path $root 'codex home'             # not named .codex, and with a space
  $hooksPath = Join-Path $codexDir 'hooks.json'

  Write-Host '=== detection'
  $r = Invoke-Codex @('-Detect')
  Check '-Detect without a Codex: exit 1' ($r.Rc -eq 1) $r.Out
  $r = Invoke-Codex
  Check 'install into a new folder exits 0 and says how to trust the hooks' (($r.Rc -eq 0) -and ($r.Out -match 'Settings > Hooks') -and ($r.Out -match '/hooks')) $r.Out
  $r = Invoke-Codex @('-Detect')
  Check '-Detect with the folder there: exit 0 and the reason' (($r.Rc -eq 0) -and ($r.Out -match 'exists')) $r.Out

  # Codex ends Interrupt and SessionEnd after 3 seconds: PowerShell 7 for those where Windows has it
  $hooks = (Read-Hooks).hooks
  $quick = if ($onWindows -and (Get-Command pwsh.exe -CommandType Application -ErrorAction SilentlyContinue)) { '^pwsh\.exe ' } elseif ($onWindows) { '^powershell\.exe ' } else { "^'.*pwsh' " }
  $normal = if ($onWindows) { '^powershell\.exe ' } else { "^'.*pwsh' " }
  Check 'Interrupt and SessionEnd start the quickest PowerShell there is, the others the usual one' (
    ($hooks.Interrupt[0].hooks[0].command -match $quick) -and ($hooks.SessionEnd[0].hooks[0].command -match $quick) -and
    ($hooks.Stop[0].hooks[0].command -match $normal) -and ($hooks.PostToolUse[0].hooks[0].command -match $normal)) ($hooks.Interrupt[0].hooks[0].command + ' | ' + $hooks.Stop[0].hooks[0].command)

  Write-Host '=== ours stay where they are'
  $stop = (Read-Hooks).hooks.Stop[0].hooks[0].command
  $j = Read-Hooks; $j.hooks.Stop = @($j.hooks.Stop) + [pscustomobject]@{ hooks = @(New-Foreign 'after') }; Save-Hooks $j
  $r = Invoke-Codex @('-Check')
  Check 'a hook of another tool after ours: -Check says in sync' (($r.Rc -eq 0) -and ($r.Out -match 'Already in sync')) $r.Out
  [void](Invoke-Codex)
  Check '... and installing again leaves it behind ours' ((Get-Layout) -ceq 'ours|after') (Get-Layout)

  $j = Read-Hooks; $j.hooks.Stop = @([pscustomobject]@{ hooks = @(New-Foreign 'before') }) + @($j.hooks.Stop); $j.hooks.Stop[1].hooks[0].timeout = 99; Save-Hooks $j
  $r = Invoke-Codex
  Check 'an outdated hook of ours between two others is renewed in place' (($r.Rc -eq 0) -and ((Get-Layout) -ceq 'before|ours|after') -and ((Read-Hooks).hooks.Stop[1].hooks[0].timeout -eq 10)) (Get-Layout)

  $j = Read-Hooks; $j.hooks.Stop = @([pscustomobject]@{ hooks = @((New-Foreign 'first'), $j.hooks.Stop[1].hooks[0], (New-Foreign 'last')) }); $j.hooks.Stop[0].hooks[1].timeout = 99; Save-Hooks $j
  [void](Invoke-Codex)
  Check 'in a group shared with others ours keeps its place too' (((Get-Layout) -ceq 'first+ours+last') -and ((Read-Hooks).hooks.Stop[0].hooks[1].timeout -eq 10)) (Get-Layout)

  $j = Read-Hooks; $mine = [pscustomobject]@{ hooks = @(New-Foreign $stop) }
  $j.hooks.Stop = @($mine, [pscustomobject]@{ hooks = @(New-Foreign 'between') }, $mine); Save-Hooks $j
  [void](Invoke-Codex)
  Check 'a doubled hook of ours becomes one, at the first place' ((Get-Layout) -ceq 'ours|between') (Get-Layout)

  Write-Host '=== log tag and -Check'
  $status = Join-Path $codexDir 'hooks/ai-helper/ai-helper-status-sync.ps1'
  [void](Invoke-Script $status @('-Mode', 'idle', '-DryRun', '-PayloadJson', '{}'))
  $stateRoot = if ($onWindows) { $env:TEMP } else { Join-Path $root '.ai-helper/state' }
  $log = Join-Path $stateRoot 'ai-helper-status-hooks/hook.log'
  Check 'a CODEX_HOME that is not named .codex is tagged [codex] all the same' ((Test-Path $log) -and ((Get-Content -Raw $log) -match '\[codex\] mode=idle')) $(if (Test-Path $log) { Get-Content -Raw $log } else { 'no log' })

  $r = Invoke-Codex @('-Check')
  Check '-Check without trust records: says none of 7, and shows the last run' (($r.Rc -eq 0) -and ($r.Out -match '0 of 7') -and ($r.Out -match 'last:\s+\S+ \[codex\] mode=idle')) $r.Out
  # the two ways TOML can write such a key; the Stop hook of ours is group 0, hook 0 here
  $basic = $hooksPath.Replace('\', '\\')
  [IO.File]::WriteAllText((Join-Path $codexDir 'config.toml'), "[hooks.state]`n[hooks.state.'$($hooksPath):stop:0:0']`ntrusted_hash = `"x`"`n[hooks.state.`"$($basic):session_start:0:0`"]`n[hooks.state.'$($hooksPath):interrupt:5:0']`n", $utf8NoBom)
  $r = Invoke-Codex @('-Check')
  Check '-Check counts the records that fit a position: 2 of 7, and names the others' (($r.Out -match '2 of 7') -and ($r.Out -match 'no record for .*Interrupt') -and ($r.Out -notmatch 'no record for .*Stop')) $r.Out
  Check '-Check changed nothing' ((Get-Layout) -ceq 'ours|between') (Get-Layout)
}
finally {
  foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n]) }
  if (-not $Keep) { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue } else { Write-Host "sandbox kept: $root" }
}

Write-Host ''
if ($script:fail) { Write-Host "codex-test: $($script:fail) of $($script:count) checks failed."; exit 1 }
Write-Host "codex-test: all $($script:count) checks passed"
exit 0
