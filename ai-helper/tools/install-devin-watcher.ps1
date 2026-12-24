#!/usr/bin/env pwsh
<#
Installs the window watcher for Devin Desktop (experimental; claude-desktop-watcher/README.md). Local Devin already
drives the semaphore through the Claude hooks: install those first, the watcher sends through their status script.
  Windows:       powershell -NoProfile -ExecutionPolicy Bypass -File install-devin-watcher.ps1
  macOS / Linux: pwsh -NoProfile -File install-devin-watcher.ps1
Keep this file ASCII.
#>
& (Join-Path $PSScriptRoot 'install-desktop-watcher.ps1') -App devin
exit $LASTEXITCODE
