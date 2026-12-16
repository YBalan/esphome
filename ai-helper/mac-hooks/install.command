#!/bin/bash
# AI Helper installer for macOS (USB semaphore). Double-click it, or in Terminal:
#   bash install.command                   Claude Code and GitHub Copilot hooks
#   bash install.command claude            only the Claude Code hooks
#   bash install.command copilot           only the Copilot hooks
#   bash install.command codex             only the OpenAI Codex hooks
# It only finds a Python 3 and runs install.py, which does the work.
cd "$(dirname "$0")" || exit 1

# /usr/bin/python3 is only real when Apple's developer tools are installed (otherwise running it just opens a
# dialog), so ask xcode-select first. These paths stay valid across updates, which the hooks rely on.
PYTHON=""
if [ -x /usr/bin/python3 ] && /usr/bin/xcode-select -p >/dev/null 2>&1; then
  PYTHON=/usr/bin/python3
else
  for candidate in /opt/homebrew/bin/python3 /usr/local/bin/python3; do
    if [ -x "$candidate" ]; then PYTHON="$candidate"; break; fi
  done
fi

if [ -z "$PYTHON" ]; then
  echo "Python 3 is needed. Install Apple's Command Line Tools with this command:"
  echo "    xcode-select --install"
  echo "and run this installer again."
  STATUS=1
else
  "$PYTHON" install.py --python "$PYTHON" "$@"
  STATUS=$?
fi

# A double-clicked window: keep the messages readable.
if [ -t 0 ] && [ "$#" -eq 0 ]; then
  echo
  read -r -p "Press Return to finish." _
fi
exit "$STATUS"
