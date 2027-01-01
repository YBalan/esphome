# Entry point inside the container (root). Started by tools/test-unix-hooks.ps1; the zip under test is in /in.
#   1. as-user.ps1       the install and the installed hooks, as a normal user
#   2. ioreg-test.ps1    macOS port discovery against ioreg trees
#   3. quoting-test.ps1  the macOS/Linux hook command through /bin/sh
#   4. board-harness.ps1 the USB transport against a fake semaphore on a pseudo-terminal (macOS code path forced on; the replies the
#                        test-usb-semaphore.ps1 reads included)
#   5. uninstall-test.ps1 the uninstall: only our hooks go, hooks of other tools stay (sandbox homes, as a normal user)
#   6. webhook-test.ps1   install-webhook and the address the hooks send to, against a fake semaphore (HTTP on 127.0.0.1)
#   7. codex-test.ps1     the Codex installer: ours are replaced where they are, detection, -Check, the log tag
#   8. session-test.ps1   several conversations at once: which status the light gets, hidden Codex threads, late events,
#                         hooks side by side, a device that is down or silent (stub transport and localhost only)
# Exit code: 0 = every step passed, 1 = a step failed, 2 = the container was set up wrong (no zip).
param([ValidateSet('mac', 'linux')][string]$Platform = 'mac')
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$zip = "/in/ai-helper-$Platform.zip"
if (-not (Test-Path -LiteralPath $zip)) { Write-Host "No $zip in the container (docker cp it in first)."; exit 2 }

Write-Host ("PowerShell {0} on {1}; testing ai-helper-{2}.zip" -f $PSVersionTable.PSVersion, ([Runtime.InteropServices.RuntimeInformation]::OSDescription), $Platform)
Copy-Item -LiteralPath $zip -Destination /home/tester/
& chown tester /home/tester/$("ai-helper-$Platform.zip")
$pkg = "/home/tester/ai-helper-$Platform"
$results = New-Object System.Collections.Generic.List[object]
function Invoke-Step([string]$name, [scriptblock]$run) {
  Write-Host ''
  Write-Host ('#' * 100)
  Write-Host "# $name"
  Write-Host ('#' * 100)
  & $run
  $rc = $LASTEXITCODE
  $results.Add([pscustomobject]@{ Name = $name; Ok = ($rc -eq 0) })
}

Invoke-Step '1. install and hooks as a normal user' {
  & runuser -u tester -- env HOME=/home/tester USER=tester LOGNAME=tester pwsh -NoProfile -File (Join-Path $here 'as-user.ps1') -Platform $Platform
}
Invoke-Step '2. macOS port discovery (ioreg)' {
  & pwsh -NoProfile -File (Join-Path $here 'ioreg-test.ps1') -UsbScript "$pkg/tools/claude-hooks/ai-helper-usb.ps1"
}
Invoke-Step '3. hook command quoting through /bin/sh' {
  & pwsh -NoProfile -File (Join-Path $here 'quoting-test.ps1') -InstallScript "$pkg/tools/claude-hooks/install.ps1" -Template "$pkg/tools/claude-hooks/settings-hooks.json"
}
Invoke-Step '4. USB transport against a fake semaphore on a pseudo-terminal' {
  Remove-Item -Force -ErrorAction SilentlyContinue /tmp/board-ready, /tmp/board-rx.log
  New-Item -ItemType File -Force -Path /tmp/board-rx.log | Out-Null
  $socat = Start-Process -FilePath socat -ArgumentList @('PTY,raw,echo=0,link=/dev/cu.usbmodem1101,mode=666', "EXEC:$(Join-Path $here 'fake-board.ps1')") -PassThru -RedirectStandardOutput /tmp/socat.out -RedirectStandardError /tmp/socat.err
  $up = $false
  for ($i = 0; $i -lt 100; $i++) {
    if ((Test-Path -LiteralPath /tmp/board-ready) -and (Test-Path -LiteralPath /dev/cu.usbmodem1101)) { $up = $true; break }
    Start-Sleep -Milliseconds 200
  }
  if (-not $up) {
    Write-Host 'The fake board did not start. socat said:'
    Write-Host ([string](Get-Content -Raw -LiteralPath /tmp/socat.err -ErrorAction SilentlyContinue))
    $global:LASTEXITCODE = 1
    return
  }
  try { & pwsh -NoProfile -File (Join-Path $here 'board-harness.ps1') -UsbScript "$pkg/tools/claude-hooks/ai-helper-usb.ps1" }
  finally { Stop-Process -Id $socat.Id -Force -ErrorAction SilentlyContinue }
}
Invoke-Step '5. uninstall removes only our hooks (sandbox homes)' {
  # after step 1 the tester's real ~/.claude holds the hooks installed there: the test fingerprints them and fails if they change
  & runuser -u tester -- env HOME=/home/tester USER=tester LOGNAME=tester pwsh -NoProfile -File (Join-Path $here 'uninstall-test.ps1') -Tools "$pkg/tools"
}
Invoke-Step '6. install-webhook and the hooks against a fake WiFi semaphore (sandbox homes)' {
  & runuser -u tester -- env HOME=/home/tester USER=tester LOGNAME=tester pwsh -NoProfile -File (Join-Path $here 'webhook-test.ps1') -Tools "$pkg/tools"
}
Invoke-Step '7. Codex installer (sandbox folders)' {
  & runuser -u tester -- env HOME=/home/tester USER=tester LOGNAME=tester pwsh -NoProfile -File (Join-Path $here 'codex-test.ps1') -Tools "$pkg/tools"
}
Invoke-Step '8. several conversations at once (sandbox folders)' {
  & runuser -u tester -- env HOME=/home/tester USER=tester LOGNAME=tester pwsh -NoProfile -File (Join-Path $here 'session-test.ps1') -Tools "$pkg/tools"
}

Write-Host ''
Write-Host ('=' * 100)
foreach ($r in $results) { Write-Host ('  {0}  {1}' -f $(if ($r.Ok) { 'PASS' } else { 'FAIL' }), $r.Name) }
$failed = @($results | Where-Object { -not $_.Ok })
if ($failed.Count) { Write-Host "RESULT: FAIL ($($failed.Count) of $($results.Count) steps)"; exit 1 }
Write-Host "RESULT: PASS ($($results.Count) steps)"
exit 0
