# Runs inside the container as the unprivileged user "tester": what a person does on a Mac or Linux box, and what an agent then does.
#   A. unzip the package and run its launcher
#   B. what the install left behind (private folder, transport, hook definitions with an absolute pwsh path)
#   C. run every installed hook command the way an agent started from Finder / the Dock would (empty environment,
#      PATH=/usr/bin:/bin) and look at the log it writes
#   D. the uninstall launcher in its read-only mode (-Check): it sees the install and changes nothing (the real uninstall runs in step 5)
param([string]$Platform = 'mac')
$ErrorActionPreference = 'Stop'
$script:fail = 0
function Check([string]$name, [bool]$ok, [string]$detail = '') {
  if ($ok) { Write-Host "  ok    $name  $detail" } else { Write-Host "  FAIL  $name  $detail"; $script:fail++ }
}
function Get-Mode([string]$path) { return ([string](& stat -c '%a' $path 2>$null)).Trim() }

$home_ = $env:HOME
$zip = Join-Path $home_ "ai-helper-$Platform.zip"
$pkg = Join-Path $home_ "ai-helper-$Platform"

Write-Host "=== A. unzip as a user and run the launcher ($Platform)"
& unzip -q $zip -d $home_
Check 'the zip unpacked into one folder' (Test-Path -LiteralPath $pkg)
Check 'tools/install-usb.ps1 is executable (unzip kept the permissions)' ((Get-Mode (Join-Path $pkg 'tools/install-usb.ps1')) -eq '755') ('mode ' + (Get-Mode (Join-Path $pkg 'tools/install-usb.ps1')))
if ($Platform -eq 'mac') {
  Check 'install-usb.command is executable' ((Get-Mode (Join-Path $pkg 'install-usb.command')) -eq '755')
  $launch = @('sh', './install-usb.command')                      # as README.txt says: "sh install-usb.command"
} else {
  $launch = @('pwsh', '-NoProfile', '-File', 'tools/install-usb.ps1')
}
Push-Location $pkg
$out = (& $launch[0] $launch[1..($launch.Count - 1)] 2>&1 | Out-String)
$rc = $LASTEXITCODE
Pop-Location
Write-Host ($out.TrimEnd())
Check ('"' + ($launch -join ' ') + '" exits 0') ($rc -eq 0) "exit $rc"
Check 'it installed the Claude and Copilot hooks' (($out -match '=== claude hooks') -and ($out -match '=== copilot hooks') -and ($out -notmatch 'Something failed'))
Check 'it selected the usb transport' ($out -match 'usb transport is selected')
Check 'it looked for the board and found none (there is none in a container)' ($out -match 'No answer from the USB semaphore: no usb device')

Write-Host ''
Write-Host '=== B. what the install left behind'
$data = Join-Path $home_ '.ai-helper'
Check '~/.ai-helper is private (mode 700)' ((Get-Mode $data) -eq '700') ('mode ' + (Get-Mode $data))
Check '~/.ai-helper/transport says usb' (([string](Get-Content -LiteralPath (Join-Path $data 'transport') -TotalCount 1)).Trim() -eq 'usb')

$claude = Get-Content -Raw -LiteralPath (Join-Path $home_ '.claude/settings.json') | ConvertFrom-Json
$claudeCmds = New-Object System.Collections.Generic.List[object]
foreach ($e in $claude.hooks.PSObject.Properties) { foreach ($g in @($e.Value)) { foreach ($h in @($g.hooks)) { if ([string]$h.command -match 'ai-helper') { $claudeCmds.Add([pscustomobject]@{ Event = $e.Name; Command = [string]$h.command }) } } } }
$copilot = Get-Content -Raw -LiteralPath (Join-Path $home_ '.copilot/hooks/ai-helper.json') | ConvertFrom-Json
$copilotCmds = New-Object System.Collections.Generic.List[object]
foreach ($e in $copilot.hooks.PSObject.Properties) { foreach ($h in @($e.Value)) { $copilotCmds.Add([pscustomobject]@{ Event = $e.Name; Command = [string]$h.bash }) } }
$claudeCmds = $claudeCmds.ToArray()
$copilotCmds = $copilotCmds.ToArray()
$allCmds = @($claudeCmds) + @($copilotCmds)

$pwshPaths = @($allCmds | ForEach-Object { [regex]::Match($_.Command, "'(/[^']+)' -NoProfile").Groups[1].Value } | Sort-Object -Unique)
Check ('Claude: ' + $claudeCmds.Count + ' hook commands installed') ($claudeCmds.Count -ge 10)
Check ('Copilot: ' + $copilotCmds.Count + ' bash hook commands installed') ($copilotCmds.Count -ge 5)
Check 'every command starts pwsh by an absolute, quoted path' (@($allCmds | Where-Object { $_.Command -notmatch "'/[^']+' -NoProfile" }).Count -eq 0) ('path: ' + ($pwshPaths -join ' '))
Check 'that path exists and is executable' (($pwshPaths.Count -eq 1) -and (Test-Path -LiteralPath $pwshPaths[0])) ''
Check 'no powershell.exe / USERPROFILE in the Unix hook commands' (@($allCmds | Where-Object { $_.Command -match 'powershell\.exe|USERPROFILE' }).Count -eq 0)
Check 'the scripts the hooks run were copied under ~/.claude and ~/.copilot' ((Test-Path -LiteralPath (Join-Path $home_ '.claude/hooks/ai-helper/ai-helper-status-sync.ps1')) -and (Test-Path -LiteralPath (Join-Path $home_ '.copilot/hooks/ai-helper/ai-helper-usb.ps1')))
foreach ($agent in 'claude', 'copilot') {
  & pwsh -NoProfile -File (Join-Path $pkg "tools/$agent-hooks/install.ps1") -Check *> $null
  Check "$agent install.ps1 -Check: installed copy is in sync with the package" ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE"
}

Write-Host ''
Write-Host '=== C. run every installed hook command with an empty environment (PATH=/usr/bin:/bin), payload on stdin'
$cmdDir = Join-Path $home_ 'hookcmds'
New-Item -ItemType Directory -Force -Path $cmdDir | Out-Null
$files = New-Object System.Collections.Generic.List[string]
$n = 0
foreach ($c in $allCmds) {
  $n++
  $f = Join-Path $cmdDir ('{0:00}-{1}.sh' -f $n, $c.Event)
  [IO.File]::WriteAllText($f, $c.Command + "`n", (New-Object System.Text.UTF8Encoding($false)))
  $files.Add($f)
}
Remove-Item -Recurse -Force -LiteralPath (Join-Path $data 'state') -ErrorAction SilentlyContinue
$payload = '{"hook_event_name":"Test","cwd":"' + $home_ + '"}'
$bad = New-Object System.Collections.Generic.List[string]
foreach ($f in $files) {
  $payload | & sh -c 'env -i HOME="$HOME" PATH=/usr/bin:/bin /bin/sh "$1" >/tmp/hook-out.txt 2>/tmp/hook-err.txt' _ $f
  $rc = $LASTEXITCODE
  $printed = if (Test-Path -LiteralPath /tmp/hook-out.txt) { [IO.File]::ReadAllText('/tmp/hook-out.txt').Trim() } else { '' }
  if ($rc -ne 0 -or $printed) { $bad.Add(("{0}: exit {1}, stdout [{2}]" -f (Split-Path -Leaf $f), $rc, $printed)) }
}
Check ("all $($files.Count) hook commands exit 0 and print nothing (a UserPromptSubmit stdout would reach the agent's context)") ($bad.Count -eq 0) ($bad -join ' | ')

$stateDir = Join-Path $data 'state'
$log = Join-Path $stateDir 'ai-helper-status-hooks/hook.log'
Check 'the state folder is ~/.ai-helper/state, private (mode 700), not the shared /tmp' ((Get-Mode $stateDir) -eq '700' -and (Test-Path -LiteralPath $log)) ('mode ' + (Get-Mode $stateDir))
$lines = @(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue)
Write-Host ("  hook.log: {0} lines, e.g.: {1}" -f $lines.Count, ($lines | Select-Object -First 1))
Check 'hook.log has a result on every line' (($lines.Count -ge 10) -and (@($lines | Where-Object { $_ -notmatch 'result=' }).Count -eq 0)) ("lines: " + $lines.Count)
Check 'each hook either reached "usb: no usb device" (transport=usb, no board) or was ignored by its payload filter' (@($lines | Where-Object { $_ -notmatch 'usb: no usb device|result=ignored' }).Count -eq 0) (($lines | Where-Object { $_ -notmatch 'usb: no usb device|result=ignored' } | Select-Object -First 2) -join ' | ')
Check 'the payload filter ignored the interactive-tool hook (no tool_name in the payload)' (@($lines | Where-Object { $_ -match 'filter=InteractiveTool.*result=ignored' }).Count -ge 1)

Write-Host ''
Write-Host '=== D. the uninstall launcher, -Check only'
$before = (& sh -c 'cd "$HOME" && find .claude .copilot .ai-helper -type f -exec cksum {} + 2>/dev/null | sort' | Out-String)
if ($Platform -eq 'mac') {
  Check 'uninstall.command is executable' ((Get-Mode (Join-Path $pkg 'uninstall.command')) -eq '755')
  $launch = @('sh', './uninstall.command', '-Check')
} else {
  $launch = @('pwsh', '-NoProfile', '-File', 'tools/uninstall.ps1', '-Check')
}
Push-Location $pkg
$out = (& $launch[0] $launch[1..($launch.Count - 1)] 2>&1 | Out-String)
$rc = $LASTEXITCODE
Pop-Location
Write-Host ($out.TrimEnd())
Check ('"' + ($launch -join ' ') + '" exits 3 (there is something to remove)') ($rc -eq 3) "exit $rc"
Check 'it lists the Claude and Copilot hooks and the transport as to be removed' (($out -match 'would:.*hook\(s\) of the AI Helper from settings.json') -and ($out -match 'would:.*hooks/ai-helper.json') -and ($out -match 'would:.*transport'))
$after = (& sh -c 'cd "$HOME" && find .claude .copilot .ai-helper -type f -exec cksum {} + 2>/dev/null | sort' | Out-String)
Check 'and changed nothing (every file under ~/.claude, ~/.copilot, ~/.ai-helper has the same checksum)' (($before.Length -gt 0) -and ($before -ceq $after))

Write-Host ''
if ($script:fail) { Write-Host "as-user: $($script:fail) check(s) failed."; exit 1 }
Write-Host 'as-user: all passed'
exit 0
