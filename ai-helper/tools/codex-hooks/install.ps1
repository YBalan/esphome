<#
Installs the AI Helper Codex hooks at USER level (Codex desktop app and Codex CLI; installing needs neither of them to run).

  Windows:        powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1           install / update
                  powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1 -Check    report only (exit 1 = not in sync); also
                  what Codex has recorded: which hooks have a trust record, and the last [codex] line of the hook log
                  install.ps1 -Detect    is there a Codex on this computer? exit 0 and the reason / exit 1 (the device installers ask)
  macOS / Linux:  pwsh -NoProfile -File install.ps1 [-Check]       (PowerShell 7: macOS 'brew install --cask powershell')
  Uninstall:      install.ps1 -Uninstall [-Check]     take the AI Helper out again (see "Uninstall" below); tools/uninstall.ps1 does it for every agent

What it does:
  1. copies ai-helper-status-sync.ps1, ai-helper-usage-sync.ps1 and ai-helper-usb.ps1 (the shared scripts of
     ..\claude-hooks\) and this folder's README to <CodexDir>\hooks\ai-helper\
  2. merges hooks.template.json into <CodexDir>\hooks.json. The {{SCRIPT}} placeholder becomes the absolute path of the
     installed status script (forward slashes, so the command works whichever shell Codex uses on Windows), and
     {{POWERSHELL}} the command that runs it on this OS (Windows: pwsh.exe where PowerShell 7 is installed, because it
     starts in about half the time and Codex ends Interrupt and SessionEnd after 3 seconds; else powershell.exe.
     macOS/Linux: the absolute path of pwsh, quoted for the shell: an agent started from Finder / the Dock has no
     Homebrew in its PATH). Hooks
     whose command runs ai-helper-status-sync.ps1 or ai-helper-usage-sync.ps1 (from any folder) are replaced; every
     other hook, also one that shares a group with ours, and every other key of hooks.json is kept. A missing
     hooks.json is created. Hooks in config.toml ([hooks] tables) are never touched.
     Ours are replaced WHERE THEY ARE: Codex files its trust by position (event, group, hook), so moving a group would
     make it ask again, for ours and for the hooks of the tool that moved. New ones go after what is there.
  3. whatever it changes is first copied to <CodexDir>\backups\ai-helper-install-<time>\
<CodexDir> is $env:CODEX_HOME when set, otherwise ~\.codex.
Running it again when nothing differs changes nothing. An unreadable hooks.json is never touched. The usage-sync
script has no hook of its own here: the status script reads Codex's limits from the transcript and calls it to post them.
Uninstall (-Uninstall): removes ONLY what the install added: the four files in <CodexDir>\hooks\ai-helper\ (any other file you
  put there stays, and so does the folder) and the hooks of hooks.json whose command runs ai-helper-status-sync.ps1 /
  ai-helper-usage-sync.ps1. Every other hook (also one that shares a group with ours), every other event and every other key
  stays; an emptied group, event or "hooks" block goes, and hooks.json itself only when nothing else is left in it. The files are
  first copied to <CodexDir>\backups\ai-helper-uninstall-<time>\ and hooks.json is read back and compared afterwards (the old
  file is put back on a difference). An unreadable hooks.json stops it before anything is changed. config.toml is never touched
  (the trust that /hooks recorded there stays and does no harm). With -Check it only lists what it would remove: exit 0 =
  nothing of ours is installed, exit 3 = there is something to remove. Safe to run again.
After installing, restart Codex, then review and trust the AI Helper hooks (desktop app: Settings > Hooks; CLI: /hooks).
Codex does not run a hook it has not been told to trust, and a changed hook has to be trusted again.
Works on Windows PowerShell 5.1 (what a fresh Windows has) and on PowerShell 7 on Windows, macOS and Linux, and so do the
installed scripts. Keep this file ASCII.
#>
param(
  [string]$CodexDir = $(if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $(if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }) '.codex' }),
  [switch]$Check,
  [switch]$Uninstall,
  [switch]$Detect
)

$ErrorActionPreference = 'Stop'
$src          = $PSScriptRoot
$claudeHooks  = Join-Path (Split-Path -Parent $src) 'claude-hooks'
$scriptDir    = Join-Path (Join-Path $CodexDir 'hooks') 'ai-helper'
$hooksPath    = Join-Path $CodexDir 'hooks.json'
$templatePath = Join-Path $src 'hooks.template.json'
$ownedScript  = 'ai-helper-(status|usage)-sync\.ps1'     # a hook running one of our scripts is ours, wherever it lives
$backupDir    = Join-Path (Join-Path $CodexDir 'backups') ('ai-helper-install-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
$utf8NoBom    = New-Object System.Text.UTF8Encoding($false)
$todo         = New-Object System.Collections.Generic.List[string]

function Read-Text([string]$path) { ([IO.File]::ReadAllText($path)) -replace "`r`n", "`n" }

# The hook command line of this OS. Windows: see $powershell below. Elsewhere PowerShell 7 is pwsh,
# by its ABSOLUTE path: an agent started from Finder / the Dock / a desktop launcher does not get the shell's PATH
# (Homebrew's /opt/homebrew/bin is not in it), so a bare pwsh would install fine and then no hook would ever start.
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows

# Is there a Codex on this computer? The device installers ask (-Detect) whether their default includes it.
# AI_HELPER_CODEX_DETECT=home looks at the folders only, so the sandbox tests do not see the programs of the real computer.
function Find-Codex {
  if ($env:CODEX_HOME) { return 'CODEX_HOME is set' }
  if (Test-Path -LiteralPath $CodexDir -PathType Container) { return "$CodexDir exists" }
  if ($env:AI_HELPER_CODEX_DETECT -eq 'home') { return $null }
  if (Get-Command codex -CommandType Application, ExternalScript -ErrorAction SilentlyContinue) { return 'codex is on the PATH' }
  if ($onWindows) {
    # the desktop app of the Microsoft Store puts nothing on the PATH and, before its first start, has no ~/.codex
    try { if (Get-AppxPackage -Name 'OpenAI.Codex' -ErrorAction Stop) { return 'the Microsoft Store app is installed' } } catch {}
  }
  return $null
}
if ($Detect) {
  $found = Find-Codex
  if ($found) { Write-Output $found; exit 0 }
  exit 1
}

# macOS / Linux: where PowerShell 7 is. The PATH entry (a stable symlink) wins over the real, possibly versioned file
# (snap and Homebrew move that on every upgrade); then the usual install places; last, the pwsh running this installer.
function Get-PwshPath {
  $cmd = Get-Command pwsh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($cmd -and ([string]$cmd.Source).StartsWith('/')) { return [string]$cmd.Source }
  foreach ($c in '/opt/homebrew/bin/pwsh', '/usr/local/bin/pwsh', '/usr/local/microsoft/powershell/7/pwsh', '/usr/bin/pwsh', '/snap/bin/pwsh') {
    if (Test-Path -LiteralPath $c) { return $c }
  }
  return (Get-Process -Id $PID).Path
}
# one word for a POSIX shell (sh, bash, zsh): single quotes, an embedded ' becomes '\''
function ConvertTo-ShellWord([string]$s) { return "'" + $s.Replace("'", "'\''") + "'" }
# text that goes inside a JSON string
function ConvertTo-JsonText([string]$s) { return $s.Replace('\', '\\').Replace('"', '\"') }

# Windows: PowerShell 7 where there is one, else Windows PowerShell (5.1 is always there). Codex ends the Interrupt and
# SessionEnd hooks after 3 seconds, the most it allows, and Windows PowerShell needs about half of that only to start;
# PowerShell 7 is about twice as quick, which the other hooks gain too. By name, not by path: the Store version moves on
# every update.
$powershell = if (-not $onWindows) { (ConvertTo-ShellWord (Get-PwshPath)) + ' -NoProfile' }
  elseif (Get-Command pwsh.exe -CommandType Application -ErrorAction SilentlyContinue) { 'pwsh.exe -NoProfile -ExecutionPolicy Bypass' }
  else { 'powershell.exe -NoProfile -ExecutionPolicy Bypass' }

function Backup([string]$path, [string]$relative) {
  if (-not (Test-Path $path)) { return }
  $to = Join-Path $backupDir $relative
  New-Item -ItemType Directory -Force -Path (Split-Path $to) | Out-Null
  Copy-Item $path $to -Force
}

function Test-OwnedHook($hook) { return ([string]$hook.command -match $ownedScript) }

function Test-Owned($group) {
  foreach ($h in @($group.hooks)) { if (Test-OwnedHook $h) { return $true } }
  return $false
}

# Windows PowerShell 5.1 writes ' & < > as ' & < >: valid JSON but unreadable. Undo that.
function ConvertTo-ReadableJson($object) {
  $json = $object | ConvertTo-Json -Depth 20
  $json = [regex]::Replace($json, '(?<!\\)\\u0027', "'")
  $json = [regex]::Replace($json, '(?<!\\)\\u0026', '&')
  $json = [regex]::Replace($json, '(?<!\\)\\u003c', '<')
  [regex]::Replace($json, '(?<!\\)\\u003e', '>')
}

# -Check only: what Codex itself has recorded. Information for the reader, never part of the exit code.
function Show-CodexState {
  try {
    if (-not (Test-Path -LiteralPath $hooksPath)) { return }
    $json = (Get-Content -Raw -Encoding UTF8 $hooksPath) | ConvertFrom-Json
    if (-not $json -or -not $json.hooks) { return }

    # Codex records trust in config.toml as [hooks.state.'<hooks.json>:<event>:<group>:<hook>'] (seen in Codex, not in
    # its documentation). Only that a record exists can be told: whether it fits today's definition needs Codex's hash.
    $records = @{}                                            # keys compare without case, as Windows paths do
    $configPath = Join-Path $CodexDir 'config.toml'
    if (Test-Path -LiteralPath $configPath) {
      foreach ($line in [IO.File]::ReadAllLines($configPath)) {
        if ($line -match "^\s*\[hooks\.state\.'([^']*)'\]") { $records[$Matches[1].Replace('\', '/')] = $true }
        elseif ($line -match '^\s*\[hooks\.state\."((?:\\.|[^"\\])*)"\]') { $records[($Matches[1] -replace '\\(.)', '$1').Replace('\', '/')] = $true }
      }
    }
    $with = @(); $without = @()
    foreach ($p in $json.hooks.PSObject.Properties) {
      $eventKey = ($p.Name -creplace '(?<!^)([A-Z])', '_$1').ToLowerInvariant()
      $g = 0
      foreach ($group in @($p.Value)) {
        $h = 0
        foreach ($hook in @($group.hooks)) {
          if (Test-OwnedHook $hook) {
            $key = ('{0}:{1}:{2}:{3}' -f $hooksPath, $eventKey, $g, $h).Replace('\', '/')
            if ($records.ContainsKey($key)) { $with += $p.Name } else { $without += $p.Name }
          }
          $h++
        }
        $g++
      }
    }
    $total = $with.Count + $without.Count
    if ($total -gt 0) {
      Write-Host "trust:   $($with.Count) of $total AI Helper hooks have a trust record in config.toml (a record does not show it is current or enabled; only Codex can tell)"
      if ($without.Count -gt 0) { Write-Host "trust:   no record for $($without -join ', '): review them in Codex (Settings > Hooks, or /hooks in the CLI)" }
    }

    # the last run of a Codex hook, from the log the status script writes
    $logRoot = if ($onWindows) { $env:TEMP } else { Join-Path $(if ($env:HOME) { $env:HOME } else { [Environment]::GetFolderPath('UserProfile') }) '.ai-helper/state' }
    $log = Join-Path (Join-Path $logRoot 'ai-helper-status-hooks') 'hook.log'
    $last = $null
    foreach ($file in $log, "$log.1") {             # hook.log.1: what the log held before it grew over 100 KB
      if (-not $last -and (Test-Path -LiteralPath $file)) { $last = Get-Content -LiteralPath $file | Where-Object { $_ -match ' \[codex\] ' } | Select-Object -Last 1 }
    }
    if ($last) { Write-Host ('last:    ' + ($last -replace ' cwd=.*$', '')) }
    else { Write-Host "last:    no [codex] line in $log" }
  } catch {
    Write-Host "Could not read what Codex recorded: $($_.Exception.Message)"
  }
}

# ---- uninstall: take out what this installer put in, nothing else -----------------------------------------------
if ($Uninstall) {
  $backupDir = Join-Path (Join-Path $CodexDir 'backups') ('ai-helper-uninstall-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
  # what the install copies to hooks/ai-helper
  $files = 'ai-helper-status-sync.ps1', 'ai-helper-usage-sync.ps1', 'ai-helper-usb.ps1', 'README.md'
  function Get-HookList($group) { return @(@($group.hooks) | Where-Object { $_ }) }
  function Remove-EmptyDir([string]$dir) {
    if ((Test-Path -LiteralPath $dir) -and @(Get-ChildItem -LiteralPath $dir -Force).Count -eq 0) { Remove-Item -LiteralPath $dir -Force }
  }

  # plan first: nothing is changed until everything that has to be read has been read
  $present = @($files | Where-Object { Test-Path -LiteralPath (Join-Path $scriptDir $_) })
  $merged = $null; $newHooks = $null; $deleteHooks = $false; $removed = 0; $foreign = 0
  if (Test-Path -LiteralPath $hooksPath) {
    try { $current = (Get-Content -Raw -Encoding UTF8 $hooksPath) | ConvertFrom-Json }
    catch { throw "$hooksPath is not valid JSON, not touching it (nothing was changed): $($_.Exception.Message)" }
    if ($null -ne $current -and $current.PSObject.Properties['hooks'] -and $null -ne $current.hooks) {
      $merged = ($current | ConvertTo-Json -Depth 20 -Compress) | ConvertFrom-Json          # private copy to edit
      foreach ($name in @($merged.hooks.PSObject.Properties | ForEach-Object { $_.Name })) {
        $kept = @()
        foreach ($g in @($merged.hooks.$name)) {
          if (-not (Test-Owned $g)) { $kept += $g; $foreign += @(Get-HookList $g).Count; continue }
          $rest = @(Get-HookList $g | Where-Object { -not (Test-OwnedHook $_) })
          $removed += @(Get-HookList $g).Count - $rest.Count
          if ($rest.Count -gt 0) { $g.hooks = [object[]]$rest; $kept += $g; $foreign += $rest.Count }
        }
        if ($kept.Count -eq 0) { $merged.hooks.PSObject.Properties.Remove($name) } else { $merged.hooks.$name = [object[]]$kept }
      }
      if ($removed -gt 0) {
        if (@($merged.hooks.PSObject.Properties).Count -eq 0) { $merged.PSObject.Properties.Remove('hooks') }
        if (@($merged.PSObject.Properties).Count -eq 0) { $deleteHooks = $true } else { $newHooks = ConvertTo-ReadableJson $merged }
      }
    }
  }

  $todo = New-Object System.Collections.Generic.List[string]
  if ($removed -gt 0) { $todo.Add("remove  $removed hook(s) of the AI Helper from hooks.json (kept: $foreign hook(s) of other tools)") }
  if ($deleteHooks) { $todo.Add('remove  hooks.json (nothing else was in it)') }
  foreach ($f in $present) { $todo.Add("remove  hooks/ai-helper/$f") }
  if ($todo.Count -eq 0) { Write-Host "Nothing of the AI Helper in $CodexDir"; exit 0 }
  if ($Check) { $todo | ForEach-Object { Write-Host "would:   $_" }; exit 3 }

  # hooks.json first (and checked): when it fails the scripts are still there and the old hooks keep working
  if ($newHooks -or $deleteHooks) { Backup $hooksPath 'hooks.json' }
  foreach ($f in $present) { Backup (Join-Path $scriptDir $f) "hooks/ai-helper/$f" }
  if ($newHooks) {
    [IO.File]::WriteAllText($hooksPath, $newHooks, $utf8NoBom)
    $ok = $true
    try {
      $written = (Get-Content -Raw -Encoding UTF8 $hooksPath) | ConvertFrom-Json
      if (($written | ConvertTo-Json -Depth 20 -Compress) -cne ($merged | ConvertTo-Json -Depth 20 -Compress)) { $ok = $false }
      if ($written.PSObject.Properties['hooks']) { foreach ($p in $written.hooks.PSObject.Properties) { foreach ($g in @($p.Value)) { if (Test-Owned $g) { $ok = $false } } } }
    } catch { $ok = $false }
    if (-not $ok) {
      Copy-Item (Join-Path $backupDir 'hooks.json') $hooksPath -Force
      throw 'hooks.json did not read back as expected; the previous file was restored and nothing was removed.'
    }
  } elseif ($deleteHooks) {
    Remove-Item -LiteralPath $hooksPath -Force
  }
  foreach ($f in $present) { Remove-Item -LiteralPath (Join-Path $scriptDir $f) -Force }
  Remove-EmptyDir $scriptDir
  Remove-EmptyDir (Split-Path -Parent $scriptDir)

  $todo | ForEach-Object { Write-Host "done: $_" }
  if (Test-Path -LiteralPath $scriptDir) { Write-Host "kept: $scriptDir (it holds files that are not the AI Helper's)" }
  if (Test-Path -LiteralPath $backupDir) { Write-Host "previous versions: $backupDir" }
  Write-Host 'Restart Codex sessions: hooks are read when a session starts.'
  exit 0
}

# ---- 1. scripts + README -------------------------------------------------------------------------------------
$map = @(
  @{ from = (Join-Path $claudeHooks 'ai-helper-status-sync.ps1'); name = 'ai-helper-status-sync.ps1' },
  @{ from = (Join-Path $claudeHooks 'ai-helper-usage-sync.ps1');  name = 'ai-helper-usage-sync.ps1' },
  @{ from = (Join-Path $claudeHooks 'ai-helper-usb.ps1');         name = 'ai-helper-usb.ps1' },
  @{ from = (Join-Path $src 'README.md');                         name = 'README.md' }
)
$copy = @()
foreach ($m in $map) {
  if (-not (Test-Path $m.from)) { throw "Missing source file: $($m.from)" }
  $to = Join-Path $scriptDir $m.name
  if (-not (Test-Path $to)) { $todo.Add("add     hooks/ai-helper/$($m.name)"); $copy += $m }
  elseif ((Read-Text $m.from).TrimEnd() -cne (Read-Text $to).TrimEnd()) { $todo.Add("update  hooks/ai-helper/$($m.name)"); $copy += $m }
}

# ---- 2. hooks.json -------------------------------------------------------------------------------------------
$statusScript = (Join-Path $scriptDir 'ai-helper-status-sync.ps1') -replace '\\', '/'
$templateText = (Get-Content -Raw -Encoding UTF8 $templatePath).Replace('{{POWERSHELL}}', (ConvertTo-JsonText $powershell)).Replace('{{SCRIPT}}', $statusScript)
$snippet = $templateText | ConvertFrom-Json
if (-not $snippet.hooks) { throw 'hooks.template.json has no "hooks" block' }

$createFile   = -not (Test-Path $hooksPath)
$hooksText    = $null
if ($createFile) {
  $hooksText = $templateText
  $todo.Add('add     hooks.json (new file)')
} else {
  try { $current = (Get-Content -Raw -Encoding UTF8 $hooksPath) | ConvertFrom-Json }
  catch { throw "$hooksPath is not valid JSON, not touching it: $($_.Exception.Message)" }
  if ($null -eq $current) { $current = New-Object psobject }

  $before = $current | ConvertTo-Json -Depth 20 -Compress
  $merged = $before | ConvertFrom-Json                       # private copy to edit
  if (-not $merged.PSObject.Properties['hooks'] -or $null -eq $merged.hooks) {
    $merged | Add-Member -Force -NotePropertyName hooks -NotePropertyValue (New-Object psobject)
  }

  # replace our hooks where they are, keep everything that is not ours. Codex trusts a hook by its position, so nothing
  # may move: a group of ours is swapped for the template's; in a group shared with someone else's hook ours is swapped
  # inside the group (when the matcher is the template's, else it is taken out and ours gets its own group at the end).
  # Surplus copies of ours are dropped; what is new goes after what is there.
  foreach ($name in @($merged.hooks.PSObject.Properties | ForEach-Object { $_.Name })) {
    $new = @()
    if ($snippet.hooks.PSObject.Properties[$name]) { $new = @($snippet.hooks.$name) }
    $next = 0                                                  # the next group of the template to place
    $kept = @()
    foreach ($g in @($merged.hooks.$name)) {
      if (-not (Test-Owned $g)) { $kept += $g; continue }
      $rest = @(@($g.hooks) | Where-Object { -not (Test-OwnedHook $_) })
      if ($rest.Count -eq 0) {
        if ($next -lt $new.Count) { $kept += $new[$next]; $next++ }
        continue
      }
      if ($next -lt $new.Count -and [string]$g.matcher -ceq [string]$new[$next].matcher) {
        $inside = @(); $placed = $false
        foreach ($h in @($g.hooks)) {
          if (-not (Test-OwnedHook $h)) { $inside += $h }
          elseif (-not $placed) { $inside += @($new[$next].hooks); $placed = $true }
        }
        $g.hooks = [object[]]$inside
        $next++
      } else { $g.hooks = [object[]]$rest }
      $kept += $g
    }
    while ($next -lt $new.Count) { $kept += $new[$next]; $next++ }
    if ($kept.Count -eq 0) { $merged.hooks.PSObject.Properties.Remove($name) }
    else { $merged.hooks.$name = [object[]]$kept }
  }
  foreach ($p in $snippet.hooks.PSObject.Properties) {
    if (-not $merged.hooks.PSObject.Properties[$p.Name]) {
      Add-Member -InputObject $merged.hooks -NotePropertyName $p.Name -NotePropertyValue ([object[]]@($p.Value))
    }
  }

  if (($merged | ConvertTo-Json -Depth 20 -Compress) -cne $before) {
    $todo.Add('update  hooks.json')
    $hooksText = ConvertTo-ReadableJson $merged
  }
}

# ---- report / apply ------------------------------------------------------------------------------------------
if ($todo.Count -eq 0) { Write-Host "Already in sync: $CodexDir"; if ($Check) { Show-CodexState }; exit 0 }
if ($Check) { $todo | ForEach-Object { Write-Host "differs: $_" }; Show-CodexState; exit 1 }

foreach ($m in $copy) { Backup (Join-Path $scriptDir $m.name) "hooks/ai-helper/$($m.name)" }
if ($hooksText) { Backup $hooksPath 'hooks.json' }

New-Item -ItemType Directory -Force -Path $scriptDir | Out-Null
foreach ($m in $copy) { Copy-Item $m.from (Join-Path $scriptDir $m.name) -Force }

if ($hooksText) {
  New-Item -ItemType Directory -Force -Path $CodexDir | Out-Null
  [IO.File]::WriteAllText($hooksPath, $hooksText, $utf8NoBom)
  # read it back: every event of the template must now have one of our groups, otherwise put the old file back
  $ok = $true
  try {
    $written = (Get-Content -Raw -Encoding UTF8 $hooksPath) | ConvertFrom-Json
    foreach ($p in $snippet.hooks.PSObject.Properties) {
      $mine = @(@($written.hooks.($p.Name)) | Where-Object { $_ -and (Test-Owned $_) })
      if ($mine.Count -ne @($p.Value).Count) { $ok = $false }
    }
  } catch { $ok = $false }
  if (-not $ok) {
    $old = Join-Path $backupDir 'hooks.json'
    if (Test-Path $old) { Copy-Item $old $hooksPath -Force } else { Remove-Item $hooksPath -Force -ErrorAction SilentlyContinue }
    throw 'hooks.json did not read back correctly; the previous file was restored.'
  }
}

$todo | ForEach-Object { Write-Host "done: $_" }
if (Test-Path $backupDir) { Write-Host "previous versions: $backupDir" }
if ($hooksText) {
  Write-Host 'Next: quit Codex completely and start it again, then review and trust the AI Helper hooks (Codex does not run them before that):'
  Write-Host '  desktop app: Settings > Hooks, or "Review hooks" in the composer'
  Write-Host '  Codex CLI:   /hooks'
} else {
  Write-Host 'hooks.json did not change. Restart Codex sessions: hooks are read when a session starts.'
}
exit 0
