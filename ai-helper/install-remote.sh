#!/bin/sh
# macOS / Linux twin of install-remote.bat: for a machine that runs your coding agents but has NO semaphore attached.
# Installs the Claude Code and Copilot hooks and points them at an MQTT broker (guide: remote/README.md).
#
#   ./install-remote.sh                 Claude Code and Copilot hooks (asks for the broker settings)
#   ./install-remote.sh claude          only Claude Code   (also: copilot, or a list: claude,copilot)
#   ./install-remote.sh uninstall       back to the default transport
HERE="$(cd "$(dirname "$0")" && pwd)"
if ! command -v pwsh >/dev/null 2>&1; then
  echo "PowerShell 7 (pwsh) is needed on macOS/Linux. Install it once:"
  echo "  macOS:  brew install powershell"
  echo "  Linux:  https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-linux"
  echo "Then run this script again."
  exit 1
fi
case "${1:-}" in
  uninstall) exec pwsh -NoProfile -File "$HERE/install-remote.ps1" -Uninstall ;;
  "")        exec pwsh -NoProfile -File "$HERE/install-remote.ps1" ;;
  *)         exec pwsh -NoProfile -File "$HERE/install-remote.ps1" -Agents "$@" ;;
esac