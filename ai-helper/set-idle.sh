#!/bin/sh
# macOS / Linux twin of set-idle.bat: puts the semaphore back to Idle (e.g. after Ctrl+C in an agent: no hook runs then).
# Uses the status script the hook installer put in your home directory, so it goes the same way as the hooks do.
S="$HOME/.claude/hooks/ai-helper/ai-helper-status-sync.ps1"
[ -f "$S" ] || S="${COPILOT_HOME:-$HOME/.copilot}/hooks/ai-helper/ai-helper-status-sync.ps1"
if [ ! -f "$S" ]; then echo "The hook scripts are not installed. Run install-usb-only.sh (or install-remote.sh) first."; exit 1; fi
if ! command -v pwsh >/dev/null 2>&1; then
  echo "PowerShell 7 (pwsh) is needed on macOS/Linux. Install it once:"
  echo "  macOS:  brew install powershell"
  echo "  Linux:  https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-linux"
  echo "Then run this script again."
  exit 1
fi
# -PayloadJson '{}' matters: without a payload the script waits for hook input on stdin (forever in a terminal)
pwsh -NoProfile -File "$S" -Mode idle -Force -PayloadJson '{}'
LOG="$HOME/.ai-helper/state/ai-helper-status-hooks/hook.log"
LAST="$(tail -n 1 "$LOG" 2>/dev/null)"
case "$LAST" in
  *result=sent*) echo "Idle sent." ;;
  *) echo "The semaphore did not get the command: $LAST"; exit 2 ;;
esac