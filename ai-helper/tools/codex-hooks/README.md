# AI Helper hooks for OpenAI Codex

User-level [Codex hooks](https://developers.openai.com/codex/hooks) that drive the AI Helper semaphore, the same
light the [Claude Code](../claude-hooks/README.md) and [Copilot](../copilot-hooks/README.md) hooks drive: the
ESP32-C3 on a COM port and/or the WiFi device, as chosen by `AI_HELPER_TRANSPORT`
([USB semaphore](../../README.md#usb-semaphore-esp32-c3)). The Codex desktop app and the Codex CLI read the same
`hooks.json`, so one install serves both. Plain ChatGPT chat has no hook or status API, so there is nothing to hook
there. **Installing does not need the Codex CLI.**

> **Status.** Tried on Windows with the Codex desktop app from the Microsoft Store and the WiFi semaphore: `idle`,
> `reasoning` and `done` arrived. In that test the hooks were trusted with `/hooks` in the CLI that comes with the app.
> Seen there too: Codex's own log showed `Interrupt` and `SessionEnd` being cut off at their 3 second limit with Windows
> PowerShell, and the app running hidden threads after each answer. Both are handled now, and the hidden threads were seen
> to be ignored in the app (see [Several conversations](#several-conversations)). Not seen yet: an approval that you give
> yourself (`allow_action`). Not tried: macOS, Linux.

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

1. copies `ai-helper-status-sync.ps1`, `ai-helper-usage-sync.ps1` and `ai-helper-usb.ps1` (shared with the Claude
   hooks) and this README to `~/.codex/hooks/ai-helper/` (`$CODEX_HOME` instead of `~/.codex` when it is set),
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
| `result=ignored reason=hidden_codex_thread` | a thread that is not saved to disk (no `transcript_path`) |
| `result=ignored reason=turn_already_completed` | a tool event that arrived after its turn ended |
| `usage=51` | the usage gauge was told that 51 % of the 5-hour window is left ([Usage gauge](#usage-gauge)) |
| `error=...` | the script failed; the message says why |
| `device=...` | what the light shows now, from all conversations (`status=` is only this event's) |

To test the semaphore **without** Codex use [`set-idle`](../set-idle.ps1) (and for the USB board
[`test-usb-semaphore.ps1`](../test-usb-semaphore.ps1)); that shows the device works, not that Codex runs the hooks.

## Troubleshooting

| What you see | What to do |
|---|---|
| The light does not react after the install | Quit Codex completely and start it again, trust the hooks, send a message, then run `install.ps1 -Check`. |
| No `[codex]` line in `hook.log` | Codex has run no hook: not trusted yet, disabled, or not restarted since the install. |
| `[codex]` lines, but `device unreachable` | The hooks work. Check the semaphore: power, network or COM port, address (`install-webhook` again). |
| The light stays on Reasoning | Look at `device=` and `sessions=` in the last lines: another conversation (also of another agent) may still count as working, see [Several conversations](#several-conversations). `set-idle` forgets them all. |
| Codex reports a failed `Interrupt` / `SessionEnd` hook | The 3 second limit. Install PowerShell 7 and run the installer again; `proc=` in the log is how long the hook took. |
| Windows: every hook fails since you removed PowerShell 7 | The commands still start `pwsh.exe`: run the installer again and trust the hooks again. |
| Every line is `reason=hidden_codex_thread`, also for your own prompts | Your Codex sends no `transcript_path`: set the user variable `AI_HELPER_CODEX_EPHEMERAL=show` and restart Codex. |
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
| `PermissionRequest` (Codex wants an approval) | `allow_action` | `Allow Action`; `Reasoning` when a reviewer agent decides it ([below](#several-conversations)) |
| `Stop` | `classify-stop` | `Done`, or `Allow Action` / `Need User Action` when the closing paragraph of `last_assistant_message` asks the user for something (the words it looks for are English) |
| `Interrupt` (you interrupted a turn) | `idle` | `Idle` (Claude Code has no such event: Ctrl+C there leaves the light on Reasoning) |
| `SessionEnd` | `idle` | `Idle` |

That is the status of **one conversation**. The light shows the most urgent status of all of them (next section).

## Usage gauge

On `UserPromptSubmit` and `Stop` the semaphore's `Usage Remaining` is set to what is left of your **Codex 5-hour
window**, and `Usage Source` to `Codex`. No request is made for it: Codex writes its limits into the transcript after
every answer, and the status script reads the newest record and hands it to `ai-helper-usage-sync.ps1`.

- There is **one gauge** on the device: it shows whichever of Claude Code and Codex reported last.
- The newest record any conversation has seen counts (`ai-helper-codex-usage.txt` next to `hook.log`), so going back to
  an old conversation does not turn the gauge back. Once the 5-hour window of that record is over, nothing is sent until
  Codex writes a new one.
- The transcript's format is not documented. If Codex changes it, the gauge is no longer updated by Codex; the light
  works as before.
- The weekly window is not shown.

## Several conversations

Each conversation (`session_id`) has its own status; the light shows `Need User Action`, else `Allow Action`, else
`Reasoning`, else `Done`, else `Idle`, whatever conversation or agent it comes from. The rules, the log and the limits are
in the [main README](../../README.md#several-conversations-at-once).

Codex specifics:

- **Hidden threads are ignored.** After an answer the desktop app starts threads of its own: `SessionStart`,
  `UserPromptSubmit`, `Interrupt`, no `Stop`. They are not saved to disk, and Codex then sends `transcript_path: null`
  (checked with Codex 0.180.0-alpha.5.1: saved and resumed threads send the path, `codex exec --ephemeral` sends null).
  So every Codex event without a transcript is ignored. `AI_HELPER_CODEX_EPHEMERAL=show` counts them again.
- **Auto review: nobody is asked, so no `Allow Action`.** With approvals set to have a reviewer agent decide
  (`approvals_reviewer = auto_review`), `PermissionRequest` runs all the same, and its payload does not say so. The script
  reads the turn's setting from the transcript (the last `approvals_reviewer` in the file) and shows `Reasoning`
  (`reason=auto_review` in the log). The transcript's format is not documented: if it cannot be read that way, the light
  shows `Allow Action` as before.
- Codex has no event for "you approved it": after your own approval the light stays on `Allow Action` until the command
  has finished (`PostToolUse`).
- **`turn_id`** tells a late `PostToolUse` of a finished or interrupted turn from a new request.
- Codex runs no hook for a question it asks you in the middle of a turn.

Not mapped: a question to the user (Codex lists no event for it) and background shells that outlive a turn (the
script only knows how to read Claude's and Copilot's).

## How the hook commands look

```
pwsh.exe -NoProfile -ExecutionPolicy Bypass -File "C:/Users/<you>/.codex/hooks/ai-helper/ai-helper-status-sync.ps1" -Mode idle          (Windows)
'/opt/homebrew/bin/pwsh' -NoProfile -File "/Users/<you>/.codex/hooks/ai-helper/ai-helper-status-sync.ps1" -Mode idle                      (macOS / Linux)
```

On Windows every hook starts `pwsh.exe` when PowerShell 7 is installed (it starts in about half the time, see the timeouts
below), else `powershell.exe`. The installer decides, so run it again after you add or remove PowerShell 7; the commands
change then, and Codex asks you to trust the hooks again.

`hooks.template.json` has `{{POWERSHELL}} -File "{{SCRIPT}}" -Mode ...`; the installer fills in the shell of the OS it runs
on. On macOS / Linux that is the **absolute path** of PowerShell 7 (the one on the PATH,
else the usual install places, else the pwsh running the installer), quoted for the shell: a desktop app started from Finder
or the Dock does not get Homebrew's folder in its PATH, so a bare `pwsh` would never start. If you move PowerShell, run the
installer again.

Absolute path with forward slashes in double quotes, so it runs the same whether Codex starts hooks through cmd,
PowerShell or bash (the docs do not say which it uses on Windows). The script reads Codex's JSON payload from stdin
itself, writes nothing to stdout (stdout of `SessionStart`/`UserPromptSubmit` hooks becomes model context) and always
exits 0 (exit 2 would block the agent). `commandWindows` is not used.

Timeouts: 10 s, and **3 s for `Interrupt` and `SessionEnd`** (Codex defaults them to 1 s, maximum 3). Measured on one
Windows 11 PC, outside Codex, an `Interrupt` hook that sends over the network (process start to exit, median of 9 runs,
measured twice):

| | Time |
|---|---|
| Windows PowerShell 5.1, before | 2.8 to 3.1 s (1 to 7 of 9 over 3 s) |
| Windows PowerShell 5.1, now (the hook loads no PowerShell module) | 2.3 to 2.6 s |
| PowerShell 7 (`pwsh`), now | 1.3 to 1.5 s |

Inside the Codex app hooks took some 0.7 s longer, so **on Windows without PowerShell 7 these two hooks can still be cut
off**. The conversation is recorded before anything is sent, and a send that was cut off is not remembered as delivered,
so the next event of any conversation puts the light right. These two wait at most 1 s for the device, and at most 1.5 s
for another hook that is writing the table of conversations (the other hooks wait up to 5 s for it).

The `[codex]` tag in `hook.log` comes from where the script is installed (a `.codex` folder, or a folder whose
`hooks.json` runs it), so a `CODEX_HOME` with another name is tagged too.
