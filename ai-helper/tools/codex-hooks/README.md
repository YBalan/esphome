# AI Helper hooks for OpenAI Codex

User-level [Codex hooks](https://developers.openai.com/codex/hooks) that drive the AI Helper semaphore, the same
light the [Claude Code](../claude-hooks/README.md) and [Copilot](../copilot-hooks/README.md) hooks drive: the
ESP32-C3 on a COM port and/or the WiFi device, as chosen by `AI_HELPER_TRANSPORT`
([USB semaphore](../../README.md#usb-semaphore-esp32-c3)). They apply to the Codex CLI and to the Codex (Coding) part of
the ChatGPT desktop app, which reads the same `hooks.json`. Plain ChatGPT chat has no hook or status API, so there is
nothing to hook there.

> **Status: written from OpenAI's documentation and not yet run against a real Codex.** The installer and the
> command lines are tested here (merge into an existing `hooks.json`, the commands in cmd, PowerShell and bash with a
> Codex-style payload on stdin), but Codex itself was not available. See [What to check](#what-to-check-the-first-time).

## Install

```
powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1          install / update          (Windows)
powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1 -Check   differences only (exit 1 = not in sync)
pwsh -NoProfile -File install.ps1 [-Check]                               macOS / Linux (PowerShell 7)
```

or the VS Code tasks **`AI Helper: install Codex hooks`** / **`AI Helper: check Codex hooks (no changes)`**, or
`install-usb codex` / `install-mqtt codex` from the install zips (`install-usb.bat codex`, `install-usb.command codex`,
`pwsh -NoProfile -File tools/install-usb.ps1 codex`). The installer

1. copies `ai-helper-status-sync.ps1` and `ai-helper-usb.ps1` (shared with the Claude hooks) and this README to
   `~/.codex/hooks/ai-helper/` (`$CODEX_HOME` instead of `~/.codex` when it is set),
2. **merges** [`hooks.template.json`](hooks.template.json) into `~/.codex/hooks.json`: your own hooks (also on the
   same events, with their matchers, also one that shares a group with ours) and every other key stay, ours are added
   after them; only hooks that run `ai-helper-status-sync.ps1` / `ai-helper-usage-sync.ps1`, from any folder, are
   replaced, so nothing is doubled. The `{{SCRIPT}}` placeholder becomes the absolute path of the installed script,
3. copies whatever it changes to `~/.codex/backups/ai-helper-install-<time>/` first, never touches an unreadable
   `hooks.json`, and puts the old file back if the new one does not read back correctly.

Hooks in `config.toml` (`[hooks]` tables) are not touched. Codex loads both files and warns when a layer has both.

**Uninstall:** `install.ps1 -Uninstall` (add `-Check` to only list; usually run through [`../uninstall.ps1`](../uninstall.ps1), or
`uninstall codex` from the zips) removes the scripts in `~/.codex/hooks/ai-helper/` and the hooks that run
`ai-helper-status-sync.ps1` from `hooks.json`; your own hooks (also in the same group), other keys such as `notify`, and
`config.toml` stay, and `hooks.json` is deleted only when nothing else was in it. The old files are copied to
`~/.codex/backups/ai-helper-uninstall-<time>/` first.

**Then run `/hooks` in Codex and trust the AI Helper hooks.** Codex does not run a hook it has not reviewed, the trust
is tied to the hook's hash, and a changed hook (after re-running the installer with a changed template) must be
trusted again. Restart Codex sessions afterwards: hooks are read when a session starts.

## Event mapping

| Codex event | `-Mode` | Resulting status |
|---|---|---|
| `SessionStart` (matcher `startup\|resume\|clear\|fork`, not `compact`) | `idle` | `Idle` |
| `UserPromptSubmit`, `PostToolUse` | `reasoning` | `Reasoning` |
| `PermissionRequest` (Codex is about to ask for approval) | `allow_action` | `Allow Action` |
| `Stop` | `classify-stop` | `Done`, or `Allow Action` / `Need User Action` when the closing paragraph of `last_assistant_message` asks the user for something |
| `Interrupt` (you interrupted a turn) | `idle` | `Idle` (Claude Code has no such event: Ctrl+C there leaves the light on Reasoning) |
| `SessionEnd` | `idle` | `Idle` |

Not mapped: a question to the user (Codex lists no event for it) and background shells that outlive a turn (the
script only knows how to read Claude's and Copilot's).

## How the hook commands look

```
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:/Users/<you>/.codex/hooks/ai-helper/ai-helper-status-sync.ps1" -Mode idle    (Windows)
'/opt/homebrew/bin/pwsh' -NoProfile -File "/Users/<you>/.codex/hooks/ai-helper/ai-helper-status-sync.ps1" -Mode idle                      (macOS / Linux)
```

`hooks.template.json` has `{{POWERSHELL}} -File "{{SCRIPT}}" -Mode ...`; the installer fills in the shell of the OS it runs on,
the same way the Claude installer does. On macOS / Linux that is the **absolute path** of PowerShell 7 (the one on the PATH,
else the usual install places, else the pwsh running the installer), quoted for the shell: the ChatGPT desktop app, started
from Finder or the Dock, does not get Homebrew's folder in its PATH, so a bare `pwsh` would never start. If you move PowerShell,
run the installer again.

Absolute path with forward slashes in double quotes, so it runs the same whether Codex starts hooks through cmd,
PowerShell or bash (the docs do not say which it uses on Windows). The script reads Codex's JSON payload from stdin
itself, writes nothing to stdout (stdout of `SessionStart`/`UserPromptSubmit` hooks becomes model context) and always
exits 0 (exit 2 would block the agent). `commandWindows` is not used.

Timeouts: 10 s, and **3 s for `Interrupt` and `SessionEnd`** (Codex defaults them to 1 s, maximum 3). The script needs
about 1 to 2.5 s, so on a slow moment the close/interrupt hook can be cut off; the light then stays until the next
event. `set-idle` and the board's Done timer cover that.

## Diagnostics

Every run appends a line to `%TEMP%\ai-helper-status-hooks\hook.log`, tagged `[codex]` for this install (it runs from
a `.codex` folder), with the `cwd` Codex sent. One state file is shared with the other agents, so whichever agent
changes the status last wins and an unchanged status is not re-sent.

## What to check the first time

1. `/hooks` lists the AI Helper hooks and shows them trusted.
2. A prompt in Codex puts `[codex] mode=reasoning ...` and then `mode=classify-stop ... status=done` into `hook.log`.
3. A command that needs approval produces `mode=allow_action`.
4. Closing the session produces `mode=idle` (if not, see the timeouts above).

If hooks do not run at all, the likely causes are the missing trust step, or a Windows shell that cannot start
`powershell.exe` (then tell me what Codex logs and the `command` line gets adapted, e.g. with `commandWindows`).
