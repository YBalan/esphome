# Tests tools/uninstall.ps1 and the -Uninstall of the three agent installers in SANDBOX home folders, on Windows (PowerShell 5.1
# and 7), macOS and Linux (the Docker test runs it too). Nothing outside the sandbox is touched: every scenario points
# USERPROFILE, HOME, TEMP, LOCALAPPDATA at a throw-away folder and clears COPILOT_HOME / CODEX_HOME, and on Windows the transport
# variable under test is AI_HELPER_TRANSPORT_TEST, not the real one. As a guard the real hook files, the real transport files and
# the real AI_HELPER_TRANSPORT variable are fingerprinted before and after: any difference fails the test.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\tools\unix-test\uninstall-test.ps1 -Tools ai-helper\tools
#   pwsh -NoProfile -File ai-helper/tools/unix-test/uninstall-test.ps1 -Tools ai-helper/tools [-PsHost <powershell exe>] [-Keep]
# -Tools is the tools folder of the package under test (the repo's ai-helper/tools, or <unzipped zip>/tools).
# Scenarios: 1 other tools' hooks everywhere (also inside our groups) survive, check mode and a non-interactive run change nothing,
# backups, a second run changes nothing, reinstall works; 2 only our hooks: files that became empty go; 3 a transport you chose is
# kept; 4 uninstalling one agent keeps what the others use; 5 an unreadable settings.json stops everything; 6 -KeepSettings and a
# foreign file in ~/.ai-helper. Keep this file ASCII (Windows PowerShell 5.1 reads a file without a BOM as ANSI).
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
$ownedRe = 'ai-helper-(status|usage)-sync\.ps1'
$testVar = 'AI_HELPER_TRANSPORT_TEST'
$script:fail = 0
$script:count = 0

function Check([string]$name, [bool]$ok, [string]$detail = '') {
  $script:count++
  if ($ok) { Write-Host "  ok    $name" } else { Write-Host "  FAIL  $name  $detail"; $script:fail++ }
}

$Tools = (Resolve-Path -LiteralPath $Tools).Path
foreach ($need in 'uninstall.ps1', 'claude-hooks/install.ps1', 'copilot-hooks/install.ps1', 'codex-hooks/install.ps1') {
  if (-not (Test-Path -LiteralPath (Join-Path $Tools $need))) { Write-Host "Not in -Tools: $need"; exit 2 }
}
$realHome = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }

# ---- the sandbox and the guard ------------------------------------------------------------------------------------------
if (-not $SandboxRoot) { $SandboxRoot = Join-Path ([IO.Path]::GetTempPath()) ('ai-helper-uninstall-test-' + [Guid]::NewGuid().ToString('N').Substring(0, 8)) }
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
  $v = if ($onWindows) { [string][Environment]::GetEnvironmentVariable('AI_HELPER_TRANSPORT', 'User') } else { '' }
  return (@($lines) + "AI_HELPER_TRANSPORT=$v") -join "`n"
}
$fingerprintBefore = Get-Fingerprint

$envNames = 'USERPROFILE', 'HOME', 'TEMP', 'TMP', 'TMPDIR', 'LOCALAPPDATA', 'COPILOT_HOME', 'CODEX_HOME', 'AI_HELPER_TRANSPORT', 'AI_HELPER_USB_SERIAL', 'AI_HELPER_MQTT_CONFIG'
$savedEnv = @{}
foreach ($n in $envNames) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n) }

function Enter-Sandbox([string]$name) {
  $sb = Join-Path $SandboxRoot $name
  New-Item -ItemType Directory -Force -Path $sb, (Join-Path $sb 'tmp'), (Join-Path $sb 'local') | Out-Null
  $env:USERPROFILE = $sb; $env:HOME = $sb
  $env:TEMP = Join-Path $sb 'tmp'; $env:TMP = $env:TEMP; $env:TMPDIR = $env:TEMP
  $env:LOCALAPPDATA = Join-Path $sb 'local'
  foreach ($n in 'COPILOT_HOME', 'CODEX_HOME', 'AI_HELPER_TRANSPORT', 'AI_HELPER_USB_SERIAL', 'AI_HELPER_MQTT_CONFIG') { Remove-Item "Env:$n" -ErrorAction SilentlyContinue }
  Write-Host ''
  Write-Host "=== $name  ($sb)"
  return $sb
}

# ---- helpers ----------------------------------------------------------------------------------------------------------
function Write-Text([string]$path, [string]$text) {
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
  [IO.File]::WriteAllText($path, $text, $utf8NoBom)
}
function Read-Json([string]$path) { return ((Get-Content -Raw -Encoding UTF8 -LiteralPath $path) | ConvertFrom-Json) }
function Save-Json([string]$path, $object) { Write-Text $path ($object | ConvertTo-Json -Depth 20) }
function Get-Hash([string]$path) { if (Test-Path -LiteralPath $path) { return (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash } else { return '(absent)' } }
function Get-TreeHash([string]$dir) {
  $base = (Resolve-Path -LiteralPath $dir).Path
  $dirs = @(Get-ChildItem -LiteralPath $base -Recurse -Force -Directory | Sort-Object FullName | ForEach-Object { 'D ' + $_.FullName.Substring($base.Length) })
  $files = @(Get-ChildItem -LiteralPath $base -Recurse -Force -File | Sort-Object FullName | ForEach-Object { $_.FullName.Substring($base.Length) + ' ' + (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash })
  return ($dirs + $files) -join "`n"
}
# every file and folder the tools can touch in a sandbox home (not the rest: PowerShell itself writes profile data and caches
# under HOME, TEMP and LOCALAPPDATA on every run)
function Get-HomeHash([string]$sb) {
  $parts = @()
  foreach ($d in '.claude', '.copilot', '.codex', '.ai-helper', 'tmp/ai-helper-status-hooks') {
    $p = Join-Path $sb $d
    if (Test-Path -LiteralPath $p) { $parts += ("## $d`n" + (Get-TreeHash $p)) } else { $parts += "## $d (absent)" }
  }
  return $parts -join "`n"
}
function Invoke-Tool([string]$relative, [string[]]$arguments = @(), [switch]$NoStdin) {
  $script = Join-Path $Tools $relative
  if ($NoStdin) { $out = ('' | & $PsHost @psArgs $script @arguments 2>&1 | Out-String) }
  else { $out = (& $PsHost @psArgs $script @arguments 2>&1 | Out-String) }
  return [pscustomobject]@{ Rc = $LASTEXITCODE; Out = $out }
}
function Invoke-Uninstall([string[]]$arguments = @(), [switch]$NoStdin) {
  return (Invoke-Tool 'uninstall.ps1' (@($arguments) + @('-TransportVariable', $testVar)) -NoStdin:$NoStdin)
}
function Install-Agents([string[]]$agents) {
  foreach ($a in $agents) {
    $r = Invoke-Tool "$a-hooks/install.ps1"
    Check "installed the $a hooks" ($r.Rc -eq 0) $r.Out
  }
}
# the commands of a Claude / Codex style file: ours and the others', and the same for a Copilot style file
function Get-Commands($json) {
  $own = @(); $other = @()
  if ($json -and $json.PSObject.Properties['hooks'] -and $json.hooks) {
    foreach ($e in $json.hooks.PSObject.Properties) {
      foreach ($g in @($e.Value)) {
        if (-not $g) { continue }
        foreach ($h in @($g.hooks)) {
          if (-not $h) { continue }
          if ([string]$h.command -match $ownedRe) { $own += [string]$h.command } else { $other += [string]$h.command }
        }
        if ($g.PSObject.Properties['powershell'] -or $g.PSObject.Properties['bash']) {         # Copilot: the entry is the hook
          if (([string]$g.powershell -match $ownedRe) -or ([string]$g.bash -match $ownedRe)) { $own += 'entry' } else { $other += ([string]$g.bash + '|' + [string]$g.powershell) }
        }
      }
    }
  }
  return @{ own = @($own); other = @(@($other) | Sort-Object) }
}
function Test-Same($a, $b) { return (($a | ConvertTo-Json -Depth 20 -Compress) -ceq ($b | ConvertTo-Json -Depth 20 -Compress)) }
function Find-Backup([string]$agentDir, [string]$relative) {
  $d = Join-Path $agentDir 'backups'
  if (-not (Test-Path -LiteralPath $d)) { return $null }
  $b = @(Get-ChildItem -LiteralPath $d -Directory -Filter 'ai-helper-uninstall-*' | Sort-Object Name | Select-Object -Last 1)
  if ($b.Count -eq 0) { return $null }
  $p = Join-Path $b[0].FullName $relative
  if (Test-Path -LiteralPath $p) { return $p } else { return $null }
}
function Set-TestVar($value) { if ($onWindows) { [Environment]::SetEnvironmentVariable($testVar, $value, 'User') } }
function Get-TestVar { if ($onWindows) { return [string][Environment]::GetEnvironmentVariable($testVar, 'User') } else { return '' } }
function Write-StateAndSettings([string]$sb, [string]$transport = 'usb') {
  if ($transport) { Write-Text (Join-Path $sb '.ai-helper/transport') "$transport`n" }
  Write-Text (Join-Path $sb '.ai-helper/mqtt.json') '{"host":"broker.example.com","port":8883,"username":"u","password":"plain:secret","base":"ai-helper/test1234"}'
  $state = if ($onWindows) { Join-Path (Join-Path $sb 'tmp') 'ai-helper-status-hooks' } else { Join-Path (Join-Path $sb '.ai-helper') 'state/ai-helper-status-hooks' }
  Write-Text (Join-Path $state 'hook.log') "2026-01-01T00:00:00 [other] mode=idle result=sent`n"
  return $state
}

# the test runs inside the sandbox: whatever a PowerShell with a redirected profile writes relative to the current folder
# (Windows PowerShell 5.1 once left a Microsoft\Windows\PowerShell\ModuleAnalysisCache next to the scripts) lands there, not in the repo
Push-Location -LiteralPath $SandboxRoot
try {
  # ==============================================================================================================================
  $sb = Enter-Sandbox 's1-other-tools-survive'
  Write-Text (Join-Path $sb '.claude/settings.json') @'
{
  "model": "opus",
  "permissions": { "allow": ["Bash(ls)"], "deny": [] },
  "env": { "FOO": "1" },
  "hooks": {
    "PostToolUse": [ { "matcher": "Write", "hooks": [ { "type": "command", "command": "echo foreign-post" } ] } ],
    "Stop": [ { "hooks": [ { "type": "command", "command": "echo foreign-stop" } ] } ],
    "PreCompact": [ { "hooks": [ { "type": "command", "command": "echo foreign-compact" } ] } ]
  }
}
'@
  Write-Text (Join-Path $sb '.copilot/hooks/other.json') '{"version":1,"hooks":{"Stop":[{"type":"command","bash":"echo other","powershell":"echo other","timeoutSec":5}]}}'
  Write-Text (Join-Path $sb '.codex/hooks.json') '{"hooks":{"PostToolUse":[{"hooks":[{"type":"command","command":"echo codex-foreign"}]}]},"notify":["notify-send"]}'
  Write-Text (Join-Path $sb '.codex/config.toml') "[hooks]`n# mine`n"
  Install-Agents 'claude', 'copilot', 'codex'

  # what a person may have done by hand afterwards: a hook of their own inside OUR group / next to ours in our file
  $cj = Read-Json (Join-Path $sb '.claude/settings.json')
  $ours = @($cj.hooks.Stop | Where-Object { $_.hooks | Where-Object { [string]$_.command -match $ownedRe } })[0]
  $ours.hooks = [object[]](@($ours.hooks) + [pscustomobject]@{ type = 'command'; command = 'echo foreign-in-our-group' })
  Save-Json (Join-Path $sb '.claude/settings.json') $cj
  $pj = Read-Json (Join-Path $sb '.copilot/hooks/ai-helper.json')
  $pj.hooks.Stop = [object[]](@($pj.hooks.Stop) + [pscustomobject]@{ type = 'command'; bash = 'echo foreign-in-our-file'; powershell = 'echo foreign-in-our-file'; timeoutSec = 5 })
  Save-Json (Join-Path $sb '.copilot/hooks/ai-helper.json') $pj
  Write-Text (Join-Path $sb '.claude/hooks/ai-helper/notes.txt') 'mine'
  $state = Write-StateAndSettings $sb 'usb'
  Set-TestVar 'usb'

  $claudeBefore = Read-Json (Join-Path $sb '.claude/settings.json')
  $copilotBefore = Read-Json (Join-Path $sb '.copilot/hooks/ai-helper.json')
  $codexBefore = Read-Json (Join-Path $sb '.codex/hooks.json')
  $claudeFileHash = Get-Hash (Join-Path $sb '.claude/settings.json')
  $otherHash = Get-Hash (Join-Path $sb '.copilot/hooks/other.json')
  $tomlHash = Get-Hash (Join-Path $sb '.codex/config.toml')
  Check 'setup: our hooks are in all three files' ((@((Get-Commands $claudeBefore).own).Count -ge 10) -and (@((Get-Commands $copilotBefore).own).Count -ge 5) -and (@((Get-Commands $codexBefore).own).Count -ge 5)) ''

  $t0 = Get-HomeHash $sb
  $r = Invoke-Uninstall @('-Check')
  Check '-Check lists what would go and exits 3' (($r.Rc -eq 3) -and ($r.Out -match 'would:')) ("rc=$($r.Rc) " + $r.Out)
  Check '-Check changed nothing (every file and folder identical)' ((Get-HomeHash $sb) -ceq $t0) ''
  Check '-Check changed no variable' ((Get-TestVar) -eq $(if ($onWindows) { 'usb' } else { '' })) ''
  $r = Invoke-Uninstall @() -NoStdin
  Check 'no console and no -Yes: refuses (exit 2) and changes nothing' (($r.Rc -eq 2) -and ((Get-HomeHash $sb) -ceq $t0)) ("rc=$($r.Rc) " + $r.Out)

  $r = Invoke-Uninstall @('-Yes')
  Check 'uninstall exits 0' ($r.Rc -eq 0) ("rc=$($r.Rc) " + $r.Out)
  Write-Host ($r.Out.TrimEnd() -split "`n" | ForEach-Object { '          | ' + $_.TrimEnd() } | Out-String).TrimEnd()

  # Claude
  $cs = Join-Path $sb '.claude/settings.json'
  $claudeAfter = Read-Json $cs
  Check 'claude: none of our hooks is left' (@((Get-Commands $claudeAfter).own).Count -eq 0) ''
  Check 'claude: every hook of other tools is there, also the one in our group' (((Get-Commands $claudeBefore).other -join '|') -ceq ((Get-Commands $claudeAfter).other -join '|')) ((Get-Commands $claudeAfter).other -join '|')
  Check 'claude: model, permissions and env are identical' ((Test-Same $claudeBefore.model $claudeAfter.model) -and (Test-Same $claudeBefore.permissions $claudeAfter.permissions) -and (Test-Same $claudeBefore.env $claudeAfter.env)) ''
  Check 'claude: our scripts are gone, the file of the user next to them and its folder stay' ((-not (Test-Path (Join-Path $sb '.claude/hooks/ai-helper/ai-helper-status-sync.ps1'))) -and (Test-Path (Join-Path $sb '.claude/hooks/ai-helper/notes.txt'))) ''
  $bk = Find-Backup (Join-Path $sb '.claude') 'settings.json'
  Check 'claude: settings.json was backed up as it was' ($bk -and ((Get-Hash $bk) -ceq $claudeFileHash)) "$bk"
  # Copilot
  $cp = Join-Path $sb '.copilot/hooks/ai-helper.json'
  Check 'copilot: ai-helper.json stays with only the hook of the user' ((Test-Path $cp) -and (@((Get-Commands (Read-Json $cp)).own).Count -eq 0) -and (@((Get-Commands (Read-Json $cp)).other).Count -eq 1)) ''
  Check 'copilot: the other *.json file is untouched' ((Get-Hash (Join-Path $sb '.copilot/hooks/other.json')) -ceq $otherHash) ''
  Check 'copilot: our scripts and their folder are gone' (-not (Test-Path (Join-Path $sb '.copilot/hooks/ai-helper'))) ''
  # Codex
  $cx = Read-Json (Join-Path $sb '.codex/hooks.json')
  Check 'codex: none of our hooks is left, the foreign hook and "notify" stay' ((@((Get-Commands $cx).own).Count -eq 0) -and ((Get-Commands $cx).other -join '|') -ceq 'echo codex-foreign' -and (Test-Same $codexBefore.notify $cx.notify)) ((Get-Commands $cx).other -join '|')
  Check 'codex: config.toml is untouched' ((Get-Hash (Join-Path $sb '.codex/config.toml')) -ceq $tomlHash) ''
  Check 'codex: our scripts and their folder are gone' (-not (Test-Path (Join-Path $sb '.codex/hooks/ai-helper'))) ''
  # shared
  Check 'the transport setting, the MQTT settings and the hook log are gone' ((-not (Test-Path (Join-Path $sb '.ai-helper/transport'))) -and (-not (Test-Path (Join-Path $sb '.ai-helper/mqtt.json'))) -and (-not (Test-Path $state))) ''
  Check '~/.ai-helper is gone (it was empty)' (-not (Test-Path (Join-Path $sb '.ai-helper'))) ''
  if ($onWindows) { Check 'the transport user variable (the test one) is gone' ((Get-TestVar) -eq '') (Get-TestVar) }

  $t1 = Get-HomeHash $sb
  $r = Invoke-Uninstall @('-Check')
  Check 'a second -Check: nothing left, exit 0' (($r.Rc -eq 0) -and ($r.Out -match 'nothing of the AI Helper')) ("rc=$($r.Rc) " + $r.Out)
  $r = Invoke-Uninstall @('-Yes')
  Check 'a second uninstall exits 0 and changes nothing' (($r.Rc -eq 0) -and ((Get-HomeHash $sb) -ceq $t1)) ("rc=$($r.Rc) " + $r.Out)
  $r = Invoke-Tool 'claude-hooks/install.ps1'
  Check 'installing again works, and keeps the hooks of other tools' (($r.Rc -eq 0) -and (@((Get-Commands (Read-Json $cs)).own).Count -ge 10) -and (((Get-Commands (Read-Json $cs)).other -join '|') -ceq ((Get-Commands $claudeBefore).other -join '|'))) $r.Out

  # ==============================================================================================================================
  $sb = Enter-Sandbox 's2-only-ours'
  Install-Agents 'claude', 'copilot', 'codex'
  $state = Write-StateAndSettings $sb 'mqtt'
  Set-TestVar 'mqtt'
  $r = Invoke-Uninstall @('-Yes')
  Check 'uninstall exits 0' ($r.Rc -eq 0) ("rc=$($r.Rc) " + $r.Out)
  Check 'claude: settings.json and hooks\ are gone (nothing else was in them), the backups stay' ((-not (Test-Path (Join-Path $sb '.claude/settings.json'))) -and (-not (Test-Path (Join-Path $sb '.claude/hooks'))) -and (Find-Backup (Join-Path $sb '.claude') 'settings.json')) ''
  Check 'copilot: hooks\ is gone, the backup stays' ((-not (Test-Path (Join-Path $sb '.copilot/hooks'))) -and (Find-Backup (Join-Path $sb '.copilot') 'hooks/ai-helper.json')) ''
  Check 'codex: hooks.json and hooks\ are gone, the backup stays' ((-not (Test-Path (Join-Path $sb '.codex/hooks.json'))) -and (-not (Test-Path (Join-Path $sb '.codex/hooks'))) -and (Find-Backup (Join-Path $sb '.codex') 'hooks.json')) ''
  Check 'transport (mqtt), MQTT settings, hook log and ~/.ai-helper are gone' ((-not (Test-Path (Join-Path $sb '.ai-helper'))) -and (-not (Test-Path $state))) ''
  if ($onWindows) { Check 'the transport user variable (mqtt) is gone' ((Get-TestVar) -eq '') (Get-TestVar) }

  # ==============================================================================================================================
  $sb = Enter-Sandbox 's3-your-own-transport'
  Install-Agents 'claude'
  $state = Write-StateAndSettings $sb 'both'
  Set-TestVar 'http'
  $r = Invoke-Uninstall @('-Yes')
  Check 'uninstall exits 0' ($r.Rc -eq 0) ("rc=$($r.Rc) " + $r.Out)
  Check 'a transport you chose (both) stays in ~/.ai-helper/transport' ((Test-Path (Join-Path $sb '.ai-helper/transport')) -and (([string](Get-Content -LiteralPath (Join-Path $sb '.ai-helper/transport') -TotalCount 1)).Trim() -eq 'both')) ''
  if ($onWindows) { Check 'a transport you chose (http) stays in the user variable' ((Get-TestVar) -eq 'http') (Get-TestVar) }
  Check 'the MQTT settings and the hook log are removed all the same' ((-not (Test-Path (Join-Path $sb '.ai-helper/mqtt.json'))) -and (-not (Test-Path $state))) ''
  Check '~/.ai-helper stays (the transport file is in it)' (Test-Path (Join-Path $sb '.ai-helper')) ''
  Set-TestVar $null

  # ==============================================================================================================================
  $sb = Enter-Sandbox 's4-one-agent-only'
  Install-Agents 'claude', 'copilot'
  $state = Write-StateAndSettings $sb 'usb'
  Set-TestVar 'usb'
  $copilotHash = Get-TreeHash (Join-Path $sb '.copilot')
  $r = Invoke-Uninstall @('claude', '-Yes')
  Check 'uninstall claude exits 0' ($r.Rc -eq 0) ("rc=$($r.Rc) " + $r.Out)
  Check 'claude is gone' ((-not (Test-Path (Join-Path $sb '.claude/settings.json'))) -and (-not (Test-Path (Join-Path $sb '.claude/hooks')))) ''
  Check 'copilot is untouched (every file identical)' ((Get-TreeHash (Join-Path $sb '.copilot')) -ceq $copilotHash) ''
  Check 'transport, MQTT settings and log stay: the Copilot hooks use them' ((Test-Path (Join-Path $sb '.ai-helper/transport')) -and (Test-Path (Join-Path $sb '.ai-helper/mqtt.json')) -and (Test-Path $state) -and ($r.Out -match 'still use them')) ''
  if ($onWindows) { Check 'the transport user variable stays' ((Get-TestVar) -eq 'usb') (Get-TestVar) }
  $r = Invoke-Uninstall @('copilot', '-Yes')
  Check 'uninstall copilot (the last one) exits 0' ($r.Rc -eq 0) ("rc=$($r.Rc) " + $r.Out)
  Check 'now the shared settings go too' ((-not (Test-Path (Join-Path $sb '.ai-helper'))) -and (-not (Test-Path (Join-Path $sb '.copilot/hooks')))) ''
  if ($onWindows) { Check 'and the transport user variable' ((Get-TestVar) -eq '') (Get-TestVar) }

  # ==============================================================================================================================
  $sb = Enter-Sandbox 's5-unreadable-settings'
  Install-Agents 'claude', 'copilot'
  Write-Text (Join-Path $sb '.claude/settings.json') '{ this is not json'
  $state = Write-StateAndSettings $sb 'usb'
  $t0 = Get-HomeHash $sb
  $r = Invoke-Uninstall @('-Yes')
  Check 'an unreadable settings.json: exit 1 and the message says so' (($r.Rc -eq 1) -and ($r.Out -match 'not valid JSON')) ("rc=$($r.Rc) " + $r.Out)
  Check 'nothing at all was changed (also not the Copilot hooks or the transport)' ((Get-HomeHash $sb) -ceq $t0) ''

  # ==============================================================================================================================
  $sb = Enter-Sandbox 's6-keep-settings'
  Install-Agents 'claude'
  $state = Write-StateAndSettings $sb 'usb'
  Write-Text (Join-Path $sb '.ai-helper/mine.txt') 'mine'
  $r = Invoke-Uninstall @('-Yes', '-KeepSettings')
  Check '-KeepSettings: hooks go, transport and MQTT settings stay' (($r.Rc -eq 0) -and (-not (Test-Path (Join-Path $sb '.claude/settings.json'))) -and (Test-Path (Join-Path $sb '.ai-helper/transport')) -and (Test-Path (Join-Path $sb '.ai-helper/mqtt.json'))) ("rc=$($r.Rc) " + $r.Out)
  $r = Invoke-Uninstall @('-Yes')
  Check 'a later full uninstall removes them' (($r.Rc -eq 0) -and (-not (Test-Path (Join-Path $sb '.ai-helper/transport'))) -and (-not (Test-Path (Join-Path $sb '.ai-helper/mqtt.json'))) -and (-not (Test-Path $state))) ("rc=$($r.Rc) " + $r.Out)
  Check 'a file of yours in ~/.ai-helper stays, and so does the folder' ((Test-Path (Join-Path $sb '.ai-helper/mine.txt')) -and ($r.Out -match 'kept:')) $r.Out
}
finally {
  Pop-Location
  foreach ($n in $envNames) { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n]) }
  Set-TestVar $null
  if (-not $Keep) { Remove-Item -LiteralPath $SandboxRoot -Recurse -Force -ErrorAction SilentlyContinue } else { Write-Host "sandbox kept: $SandboxRoot" }
}

Write-Host ''
$fingerprintAfter = Get-Fingerprint
$script:count++
if ($fingerprintBefore -ceq $fingerprintAfter) { Write-Host '  ok    the real hook files, transport files and AI_HELPER_TRANSPORT were not touched' }
else { Write-Host '  FAIL  the real configuration changed during the test!'; Write-Host $fingerprintBefore; Write-Host '--- after:'; Write-Host $fingerprintAfter; $script:fail++ }

Write-Host ''
if ($script:fail) { Write-Host "uninstall-test: $($script:fail) of $($script:count) checks failed."; exit 1 }
Write-Host "uninstall-test: all $($script:count) checks passed"
exit 0
