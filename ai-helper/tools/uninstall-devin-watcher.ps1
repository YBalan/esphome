#!/usr/bin/env pwsh
<#
Removes the Devin Desktop window watcher (install-devin-watcher.ps1), including its record log and button settings.
-Check only lists what would be removed (exit 3 = something is installed, else 0). Keep this file ASCII.
#>
param([switch]$Check)

& (Join-Path $PSScriptRoot 'install-desktop-watcher.ps1') -App devin -Uninstall -Check:$Check
exit $LASTEXITCODE
