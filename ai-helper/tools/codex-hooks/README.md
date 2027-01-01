# AI Helper hooks for OpenAI Codex

User-level [Codex hooks](https://developers.openai.com/codex/hooks) that drive the AI Helper semaphore, the same
light the [Claude Code](../claude-hooks/README.md) and [Copilot](../copilot-hooks/README.md) hooks drive: the
ESP32-C3 on a COM port and/or the WiFi device, as chosen by `AI_HELPER_TRANSPORT`
([USB semaphore](../../README.md#usb-semaphore-esp32-c3)). The Codex desktop app and the Codex CLI read the same
`hooks.json`, so one install serves both. Plain ChatGPT chat has no hook or status API, so there is nothing to hook
there. **Installing does not need the Codex CLI.**

> **Status.** Tried on Windows with the Codex desktop app from the Microsoft Store and the WiFi semaphore: `idle`,
> `reasoning` and `done` arrived. In that test the hooks were trusted with `/hooks` in the CLI that comes with the app.
> Not seen yet: an approval (`allow_action`), and whether `Interrupt` and `SessionEnd` run (they log the same `idle` as
> `SessionStart`). Not tried: reviewing the hooks in the app's settings, macOS, Linux.

## Quick start (desktop app)

1. Install the hooks with the installer for your semaphore, `install-usb`, `install-webhook` or `install-mqtt` (from the
   [install zips](../../README.md#install-on-another-computer-zips) or `tools/`). It includes Codex when it finds it.
2. Quit Codex completely and start it again.
3. Trust the AI Helper hooks: **Settings > Hooks**, or **Review hooks** in the composer. Codex does not run a hook before
   you trust it. (OpenAI's documentation names these two places in its section on plugin hooks; for hooks like these it
   mentions `/hooks` in the CLI. If the app does not list them, see [Troubleshooting](#troubleshooting).)
4. Send a message. The light shows Reasoning, then Done (or Allow Action / Need User Action when the answer ends by
   asking you for something).

## Install

The device installers add the Codex hooks to their default (Claude Code and Copilot) when this computer has Codex:
`CODEX_HOME` is set, `~/.codex` exists, `codex` is on the PATH, or (Windows) the Microsoft Store app is installed. Name
the agents to decide yourself: `claude,copilot` leaves Codex out, `codex` installs only Codex. If the Codex step fails in
such a default run (for example an unreadable `hooks.json`), the rest is still installed and a warning says so.

Only the Codex hooks (this does not choose a semaphore, see `AI_HELPER_TRANSPORT`):

```
powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1           install / update          (Windows)
powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1 -Check    report only (exit 1 = not in sync)
powershell -NoProfile -ExecutionPolicy Bypass -File install.ps1 -Detect   is there a Codex here? (exit 0 / 1)
pwsh -NoProfile -File install.ps1 [-Check]                                macOS / Linux (PowerShell 7)
```

or the VS Code tasks **`AI Helper: install Codex hooks`** / **`AI Helper: check Codex hooks (no changes)`**. The
installer

1. copies `ai-helper-status-sync.ps1` and `ai-helper-usb.ps1` (shared with the Claude hooks) and this README to
   `~/.codex/hooks/ai-helper/` (`$CODEX_HOME` instead of `~/.codex` when it is set),
2. **merges** [`hooks.template.json`](hooks.template.json) into `~/.codex/hooks.json`: your own hooks (also on the
   same events, with their matchers, also one that shares a group with ours) and every other key stay; only hooks that
   run `ai-helper-status-sync.ps1` / `ai-helper-usage-sync.ps1`, from any folder, are replaced, so nothing is doubled.
   The `{{SCRIPT}}` placeholder becomes the absolute path of the installed script,
3. copies whatever it changes to `~/.codex/backups/ai-helper-install-<time>/` first, never touches an unreadable
   `hooks.json`, and puts the old file back if the new one does not read back correctly.

**Nothing moves on an update.** Codex files its trust by position (event, group, hook), so the installer replaces our
hooks where they are and adds new ones after what is there. Another tool's hook that came after ours stays after ours.

Hooks in `config.toml` (`[hooks]` tables) are not touched. Codex loads both files and warns when a layer has both.

**Trust** is Codex's decision and yours: the installer never writes `config.toml`. It is tied to the hook definition, so a
changed hook has to be trusted again.

**Uninstall:** `install.ps1 -Uninstall` (add `-Check` to only list; usually run through
[`../uninstall.ps1`](../uninstall.ps1), or `uninstall codex` from the zips) removes the scripts in
`~/.codex/hooks/ai-helper/` and the hooks that run `ai-helper-status-sync.ps1` from `hooks.json`; your own hooks (also in
the same group), other keys such as `notify`, and `config.toml` stay, and `hooks.json` is deleted only when nothing else
was in it. The old files are copied to `~/.codex/backups/ai-helper-uninstall-<time>/` first. Taking ours out can move
another tool's hook that came after them; Codex may then ask you to review that one again.

## Check what is going on

`install.ps1 -Check` changes nothing. Besides the differences it shows what Codex has recorded:

```
Already in sync: C:\Users\<you>\.codex
trust:   7 of 7 AI Helper hooks have a trust record in config.toml (a record does not show it is current or enabled; only Codex can tell)
last:    <time> [codex] mode=classify-stop filter=None status=done result=sent via=http
```

A trust record is found by position; whether it still fits the hook only Codex knows. Every hook run appends a line to
`%TEMP%\ai-helper-status-hooks\hook.log` (`~/.ai-helper/state/ai-helper-status-hooks/` on macOS / Linux):

```powershell
Get-Content "$env:TEMP\ai-helper-status-hooks\hook.log" -Tail 20
```

| In a `[codex]` line | Meaning |
|---|---|
| `result=sent via=http` (or `usb`, `mqtt`, `usb+http`) | delivered to the semaphore |
| `result=unchanged` | the semaphore already got this status, not sent again |
| `result=device unreachable (...)` | the hook ran; the semaphore did not answer |
| `error=...` | the script failed; the message says why |

One state file is shared with the other agents, so whichever agent changes the status last wins. To test the semaphore
**without** Codex use [`set-idle`](../set-idle.ps1) (and for the USB board
[`test-usb-semaphore.ps1`](../test-usb-semaphore.ps1)); that shows the device works, not that Codex runs the hooks.

## Troubleshooting

| What you see | What to do |
|---|---|
| The light does not react after the install | Quit Codex completely and start it again, trust the hooks, send a message, then run `install.ps1 -Check`. |
| No `[codex]` line in `hook.log` | Codex has run no hook: not trusted yet, disabled, or not restarted since the install. |
| `[codex]` lines, but `device unreachable` | The hooks work. Check the semaphore: power, network or COM port, address (`install-webhook` again). |
| `-Check`: no trust record | Review the hooks in Codex. |
| Codex asks to review them again after an update | The hook definition changed; that is how Codex works. |
| **Settings > Hooks** is missing or does not list them | Use `/hooks` in the CLI, see below. |
| `codex` is not recognized | The desktop app does not put its CLI on the PATH. Installing does not need it; for `/hooks` see below. |
| Custom `CODEX_HOME` | Set it for your user, so that the installer and Codex both see it. |

**The CLI of the desktop app (only for `/hooks`, optional).** In PowerShell:

```powershell
$exe = Join-Path (Get-AppxPackage -Name OpenAI.Codex).InstallLocation 'app\resources\codex.exe'
& $exe --no-daemon
```

then type `/hooks` inside the CLI. Without `--no-daemon` it answered "This CLI has no complete local package" in our test.

## Event mapping

| Codex event | `-Mode` | Resulting status |
|---|---|---|
| `SessionStart` (matcher `startup\|resume\|clear\|fork`, not `compact`) | `idle` | `Idle` |
| `UserPromptSubmit`, `PostToolUse` | `reasoning` | `Reasoning` |
| `PermissionRequest` (Codex is about to ask for approval) | `allow_action` | `Allow Action` |
| `Stop` | `classify-stop` | `Done`, or `Allow Action` / `Need User Action` when the closing paragraph of `last_assistant_message` asks the user for something (the words it looks for are English) |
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
else the usual install places, else the pwsh running the installer), quoted for the shell: a desktop app started from Finder
or the Dock does not get Homebrew's folder in its PATH, so a bare `pwsh` would never start. If you move PowerShell, run the
installer again.

Absolute path with forward slashes in double quotes, so it runs the same whether Codex starts hooks through cmd,
PowerShell or bash (the docs do not say which it uses on Windows). The script reads Codex's JSON payload from stdin
itself, writes nothing to stdout (stdout of `SessionStart`/`UserPromptSubmit` hooks becomes model context) and always
exits 0 (exit 2 would block the agent). `commandWindows` is not used.

Timeouts: 10 s, and **3 s for `Interrupt` and `SessionEnd`** (Codex defaults them to 1 s, maximum 3). The script needs
about 1 to 2.5 s, so on a slow moment the close/interrupt hook can be cut off; the light then stays until the next
event. `set-idle` and the board's Done timer cover that.

The `[codex]` tag in `hook.log` comes from where the script is installed (a `.codex` folder, or a folder whose
`hooks.json` runs it), so a `CODEX_HOME` with another name is tagged too.
