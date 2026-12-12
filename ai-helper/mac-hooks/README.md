# AI Helper hooks for macOS

The USB semaphore (ESP32-C3) on a Mac. Users get the zip from the VS Code task **AI Helper: zip Mac USB installer**
(`tools/make-mac-installer-zip.py`); from a clone, `bash mac-hooks/install.command` does the same.

| File | What it is |
|---|---|
| `ai-helper-hook.py` | The hook: decides the status and sends it to the board (and/or the WiFi webhook) |
| `install.py` | Installs the script to `~/.ai-helper/` and the hooks for Claude Code, Copilot and Codex; `--check` only reports |
| `install.command` | Finds a Python 3 and runs `install.py` |

## It is a second implementation

Windows runs `claude-hooks/ai-helper-status-sync.ps1` and `ai-helper-usb.ps1`; a Mac has no PowerShell, so
`ai-helper-hook.py` repeats their rules. **Change them together:**

- the status rules (modes, payload filters, `classify-stop`, awaited background work, unchanged-status skipping)
- the hook events: `EVENTS` in `install.py` repeats `claude-hooks/settings-hooks.json`,
  `copilot-hooks/ai-helper.json` and `codex-hooks/hooks.template.json`

## Differences from Windows

- Settings are `KEY=VALUE` lines in `~/.ai-helper/config` (an environment variable wins): `AI_HELPER_TRANSPORT`,
  `AI_HELPER_HOST` (WiFi device address, default `172.16.1.15`), `AI_HELPER_USB_SERIAL`, `AI_HELPER_USB_PORT`.
- One copy of the script for all agents, in `~/.ai-helper/`, with the log (`hook.log`), last status, lock and backups.
- The board is found through `ioreg` by USB vendor/product id `303A:1001`.
- DTR/RTS are never set and `HUPCL` is off, so closing the port does not move them.
- No usage gauge: on a Mac Claude Code keeps its token in the Keychain.
- Hook commands end in `; exit 0`: a missing script would make `python3` exit 2, which blocks the agent's action.

## State of testing (2026-12-12)

Run in a Linux container (Python 3.9) with a simulated board on a pseudo-terminal and a stand-in `ioreg`: install
from the built zip, merging with existing hooks, every hook event, parallel hooks, a missing or silent board. The
status decisions matched the PowerShell script on 47 sample payloads.

**Not yet run on a real Mac.** Check there:

1. `python3 ~/.ai-helper/ai-helper-hook.py --ping` finds the board (the `ioreg` parsing).
2. Run it twice: the `up ... s` number must grow. If it starts over, opening the port resets the board.
3. `tail ~/.ai-helper/hook.log` after one agent turn shows `sent via=usb`.
