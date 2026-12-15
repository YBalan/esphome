#!/bin/sh
# macOS / Linux twin of install-usb-only.bat: installs the AI Helper hooks for Claude Code and GitHub Copilot on a computer
# that talks only to the USB semaphore (the ESP32-C3 plugged into this computer).
#
#   ./install-usb-only.sh            Claude Code and Copilot hooks
#   ./install-usb-only.sh claude     only the Claude Code hooks
#   ./install-usb-only.sh copilot    only the Copilot hooks
#
# It also selects the USB-only transport (~/.ai-helper/transport) so the hooks never use the WiFi webhook.
HERE="$(cd "$(dirname "$0")" && pwd)"
WHAT="${1:-all}"
case "$WHAT" in all|claude|copilot) ;; *) echo "Unknown argument $WHAT. Use: ./install-usb-only.sh [claude|copilot]"; exit 1 ;; esac
if ! command -v pwsh >/dev/null 2>&1; then
  echo "PowerShell 7 (pwsh) is needed on macOS/Linux. Install it once:"
  echo "  macOS:  brew install powershell"
  echo "  Linux:  https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-linux"
  echo "Then run this script again."
  exit 1
fi
FAILED=0
if [ "$WHAT" != copilot ]; then
  echo; echo "=== Claude Code hooks"
  pwsh -NoProfile -File "$HERE/claude-hooks/install.ps1" || FAILED=1
fi
if [ "$WHAT" != claude ]; then
  echo; echo "=== GitHub Copilot hooks"
  pwsh -NoProfile -File "$HERE/copilot-hooks/install.ps1" || FAILED=1
fi
if [ "$FAILED" = 0 ]; then
  echo; echo "=== Transport: USB only"
  mkdir -p "$HOME/.ai-helper" && chmod 700 "$HOME/.ai-helper"
  echo usb > "$HOME/.ai-helper/transport"
  echo "Selected the USB transport ($HOME/.ai-helper/transport)."
  echo; echo "=== Looking for the USB semaphore"
  pwsh -NoProfile -Command ". '$HERE/claude-hooks/ai-helper-usb.ps1'; \$r = Send-AiHelperUsb -Lines 'ping'; if (\$r.ok) { 'The USB semaphore answered on ' + \$r.detail } else { 'No answer from the USB semaphore: ' + \$r.detail + '. Plug the ESP32-C3 in (and close any program that has its serial port open), then run this check again.' }"
fi
echo
if [ "$FAILED" = 1 ]; then echo "Something failed, see the messages above."; exit 1; fi
echo "Done. Restart Claude Code and Copilot: the hooks and the transport setting are read when a session starts."