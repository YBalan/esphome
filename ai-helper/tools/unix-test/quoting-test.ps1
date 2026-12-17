# The macOS/Linux hook command: rendered by the REAL functions of claude-hooks/install.ps1 (taken from the package under
# test) for a pwsh whose path has a space and an apostrophe, then run through /bin/sh. The pwsh that sh starts is a stub that
# records its arguments, so this proves what the agent's shell hands to PowerShell: -NoProfile, -Command, and ONE argument
# with the script text, $HOME untouched. Also: Get-PwshPath finds an absolute, existing pwsh.
param([Parameter(Mandatory)][string]$InstallScript, [Parameter(Mandatory)][string]$Template)
$ErrorActionPreference = 'Stop'
$script:fail = 0
function Check([string]$name, [bool]$ok, [string]$detail = '') {
  if ($ok) { Write-Host "  ok    $name  $detail" } else { Write-Host "  FAIL  $name  $detail"; $script:fail++ }
}

# the functions of the installer, without running the installer
$ast = [System.Management.Automation.Language.Parser]::ParseFile($InstallScript, [ref]$null, [ref]$null)
foreach ($fn in 'Get-PwshPath', 'ConvertTo-ShellWord', 'ConvertTo-JsonText', 'Get-SnippetText') {
  $def = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $fn }, $true)
  if (-not $def) { Write-Host "  FAIL  $fn is not in $InstallScript"; exit 1 }
  . ([scriptblock]::Create($def.Extent.Text))
}
$onWindows = $false
$snippetPath = $Template

Write-Host 'where PowerShell is'
$real = Get-PwshPath
Check 'Get-PwshPath: an absolute path of an existing file' ($real.StartsWith('/') -and (Test-Path -LiteralPath $real)) "-> $real"

Write-Host ''
Write-Host 'the command, through /bin/sh, with a pwsh path that needs quoting'
$work = '/tmp/quoting-test'
Remove-Item -Recurse -Force -LiteralPath $work -ErrorAction SilentlyContinue
$fakeDir = Join-Path $work "fake bin's"
New-Item -ItemType Directory -Force -Path $fakeDir | Out-Null
$argsFile = Join-Path $work 'args.txt'
$fakePwsh = Join-Path $fakeDir 'pwsh'
$stub = "#!/bin/sh`necho `"argc=`$#`" > '$argsFile'`ni=0`nfor a in `"`$@`"; do i=`$((i+1)); printf 'arg%s=[%s]\n' `$i `"`$a`" >> '$argsFile'; done`n"
[IO.File]::WriteAllText($fakePwsh, $stub, (New-Object System.Text.UTF8Encoding($false)))
& chmod 755 $fakePwsh
function Get-PwshPath { return $fakePwsh }                         # the installer's lookup, answered with the stub

$json = Get-SnippetText | ConvertFrom-Json
$count = 0
foreach ($e in $json.hooks.PSObject.Properties) {
  foreach ($g in @($e.Value)) {
    foreach ($h in @($g.hooks)) {
      $count++
      $cmdFile = Join-Path $work "cmd$count.sh"
      [IO.File]::WriteAllText($cmdFile, ([string]$h.command + "`n"), (New-Object System.Text.UTF8Encoding($false)))
      if (Test-Path -LiteralPath $argsFile) { Remove-Item -LiteralPath $argsFile }
      '{}' | & sh $cmdFile *> $null
      $lines = if (Test-Path -LiteralPath $argsFile) { @(Get-Content -LiteralPath $argsFile) } else { @() }
      # the script text is what follows "-Command '" up to the closing quote of the command
      $text = [string]$h.command
      $want = $text.Substring($text.IndexOf("-Command '") + 10)
      $want = $want.Substring(0, $want.Length - 1)
      $ok = ($lines.Count -eq 4) -and $lines[0] -ceq 'argc=3' -and $lines[1] -ceq 'arg1=[-NoProfile]' -and $lines[2] -ceq 'arg2=[-Command]' -and $lines[3] -ceq "arg3=[$want]"
      $kept = ($lines.Count -eq 4) -and $lines[3].Contains('$HOME') -and ($lines[3] -notmatch 'USERPROFILE')
      Check ('{0,-17} -NoProfile -Command <one argument, $HOME left to PowerShell>' -f $e.Name) ($ok -and $kept) $(if (-not ($ok -and $kept)) { $lines -join ' | ' } else { '' })
    }
  }
}
$expected = @($json.hooks.PSObject.Properties | ForEach-Object { @($_.Value | ForEach-Object { $_.hooks }) }).Count
Check 'every hook of the template was rendered and run' ($count -eq $expected -and $count -gt 0) "-> $count of $expected"

if ($script:fail) { Write-Host "quoting-test: $($script:fail) check(s) failed."; exit 1 }
Write-Host 'quoting-test: all passed'
exit 0
