#!/bin/sh
# macOS / Linux twin of diagnose-remote.bat: checks the whole chain and says where it breaks (changes nothing except a
# 3 second Reasoning / Idle test of the light).
HERE="$(cd "$(dirname "$0")" && pwd)"
if ! command -v pwsh >/dev/null 2>&1; then
  echo "PowerShell 7 (pwsh) is needed on macOS/Linux. Install it once:"
  echo "  macOS:  brew install powershell"
  echo "  Linux:  https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-linux"
  echo "Then run this script again."
  exit 1
fi
exec pwsh -NoProfile -File "$HERE/diagnose-remote.ps1" "$@"