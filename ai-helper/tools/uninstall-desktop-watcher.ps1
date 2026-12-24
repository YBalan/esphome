#!/usr/bin/env pwsh
<#
Removes the Claude desktop window watcher of the current user (install-desktop-watcher.ps1): stops it and removes its files
and its start at sign-in. The hooks stay.
  Windows:       powershell -NoProfile -ExecutionPolicy Bypass -File uninstall-desktop-watcher.ps1 [-Check]
  macOS / Linux: pwsh -NoProfile -File uninstall-desktop-watcher.ps1 [-Check]
-Check only lists what would be removed (exit 3 = something is installed, else 0). Keep this file ASCII.
#>
param([switch]$Check)

& (Join-Path $PSScriptRoot 'install-desktop-watcher.ps1') -Uninstall -Check:$Check
exit $LASTEXITCODE
