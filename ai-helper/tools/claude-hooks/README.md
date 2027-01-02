# AI Helper hooks

These hooks are **user level**: the definition lives in `~/.claude/settings.json` and the scripts in
`~/.claude/hooks/ai-helper/`, so every repo and the Claude desktop app's Code tab run the same copy. Do **not**
add the same events to a repo's `.claude/settings.json`: user and project hooks are both applied, so each hook
would run twice (and the usage sync would ping the API twice).

**Source of truth: the esphome repo, `ai-helper/tools/claude-hooks/`.** `~/.claude/hooks/ai-helper/` is an installed
copy of it (edit the repo copy, not the installed one). After a Windows reinstall or on a new PC, clone the repo
and run

    powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\tools\claude-hooks\install.ps1

It copies the scripts and this README to `~/.claude/hooks/ai-helper/` and merges `settings-hooks.json` into
`~/.claude/settings.json`. **Existing hooks are merged, not overwritten:** only hooks whose command runs
`ai-helper-status-sync.ps1` or `ai-helper-usage-sync.ps1` (from any folder, `/` or `\` in the path, so an older
hand-written copy is replaced instead of doubled) are replaced; every other hook (also one that shares a group with
ours, and your own `matcher`s), every other event and every other setting is kept. Ours are added after yours on the
same event, and Claude runs all hooks of an event, so both run. Whatever it changes is first copied to `~/.claude/backups/ai-helper-install-<time>/`. Safe to run again
(changes nothing when already in sync). To change a hook, edit the repo copy and run it again;
`install.ps1 -Check` lists differences without changing anything (exit code 1 = not in sync). Claude sessions
read hooks at start, so restart them afterwards.

**Uninstall.** `install.ps1 -Uninstall` (add `-Check` to only list; usually run through `../uninstall.ps1`, which also
handles the transport setting and the other agents) removes the scripts it copied and the hooks whose command runs
`ai-helper-status-sync.ps1` / `ai-helper-usage-sync.ps1`, nothing else: your own hooks (also one in a group with ours),
other events and other settings stay; an emptied group, event or `settings.json` goes. An unreadable `settings.json` is
left alone (nothing is changed), the file is read back after writing and the backup restored on a difference, and what
changed is copied to `~/.claude/backups/ai-helper-uninstall-<time>/` first.

**Platforms.** Windows (PowerShell 5.1 or 7), macOS and Linux (PowerShell 7, `pwsh`). The scripts are the same everywhere; only the
hook command and a few OS details differ, and the installer picks them:

| | Windows | macOS / Linux |
|---|---|---|
| install | `install-usb` / `install-webhook` / `install-mqtt` (`.bat` in the zip; `tools/install-usb.ps1` from a clone) or `install.ps1` | `install-usb.command` / `install-webhook.command` / `install-mqtt.command` (macOS zip), `pwsh -File tools/install-usb.ps1` (Linux), or `pwsh -File install.ps1` (macOS: `brew install --cask powershell` once) |
| hook command (generated from the `{{POWERSHELL}}` / `{{HOME}}` template in `settings-hooks.json`) | `pwsh.exe -NoProfile -ExecutionPolicy Bypass -Command '... $env:USERPROFILE ...'` (`powershell.exe` without PowerShell 7; run the installer again after you add or remove it) | `'/opt/homebrew/bin/pwsh' -NoProfile -Command '... $HOME ...'` (the absolute path the installer found, see below) |
| the board's port | found through the registry (`COMn`) | macOS `/dev/cu.usbmodem*` (found with `ioreg`), Linux `/dev/ttyACM*` (found in `/sys`); VID 303A, PID 1001 |
| stored transport setting | `setx AI_HELPER_TRANSPORT` (user variable) | `~/.ai-helper/transport` (first line; also read on Windows) |
| MQTT password in `~/.ai-helper/mqtt.json` | DPAPI (this user, this PC) | `plain:` text in a file with mode 600 |
| log / state | `%TEMP%\ai-helper-status-hooks\` | `~/.ai-helper/state/ai-helper-status-hooks/` (private, mode 700; not the shared `/tmp`) |

**Agents x platforms.** All of them run the scripts of this folder; they differ only in where the hook definition lives and
how the command starts. `check-hooks.ps1` (VS Code task **AI Helper: check hooks consistency**) verifies that the table
and the three definition files agree: the same events map to the same `-Mode`, no command has a hard-coded shell, every
Copilot hook has both commands.

| Agent | Definition (installed by) | Windows command | macOS / Linux command |
|---|---|---|---|
| Claude Code | `settings-hooks.json` -> `~/.claude/settings.json` (`claude-hooks/install.ps1`) | `pwsh.exe ... -Command '...'` (`powershell.exe` without PowerShell 7) | `'<abs path>/pwsh' -NoProfile -Command '...'` |
| Devin (CLI, Desktop) | reads the same `~/.claude/settings.json`; `DEVIN_PROJECT_DIR` marks it | same as Claude | same as Claude |
| GitHub Copilot | `ai-helper.json` -> `~/.copilot/hooks/` (`copilot-hooks/install.ps1`) | its `powershell` field | its `bash` field (`'<abs path>/pwsh' -NoProfile -File ...`) |
| OpenAI Codex (desktop app, CLI) | `hooks.template.json` -> `~/.codex/hooks.json` (`codex-hooks/install.ps1`) | `pwsh.exe ... -File "<script>"` (`powershell.exe` without PowerShell 7) | `'<abs path>/pwsh' -NoProfile -File "<script>"` |

**Why the absolute path of `pwsh` (macOS / Linux).** An agent started from Finder, the Dock or a desktop launcher does not
inherit the PATH of your shell: Homebrew's `/opt/homebrew/bin` (and often `/usr/local/bin`) is not in it. The `.command`
launchers add those folders to the PATH of the *installer* only, so with a bare `pwsh` the install would succeed and then
no hook could start in a GUI-started agent. So each installer (`claude-hooks`, `codex-hooks`, `copilot-hooks`) looks up
PowerShell 7 and writes its absolute path, quoted for the shell (`'...'`, a `'` inside becomes `'\''`), into the hook
command: the `pwsh` found on the PATH (a stable symlink, e.g. `/opt/homebrew/bin/pwsh`), else the usual places
(`/usr/local/bin`, `/usr/local/microsoft/powershell/7`, `/usr/bin`, `/snap/bin`), else the pwsh that runs the installer. If you
move or reinstall PowerShell elsewhere, run the installer again (`install.ps1 -Check` reports the difference).
`diagnose-mqtt` runs the installed command with the PATH of such an app (`/usr/bin:/bin:/usr/sbin:/sbin`) to prove it.

Events that all four have: session start (`idle`), prompt and tool use (`reasoning`), stop (`classify-stop`), session end (`idle`).
A `-Mode` is the status of **one conversation**; the light shows the most urgent of all of them
([several conversations](../../README.md#several-conversations-at-once)).
The rest is deliberate: the question/plan tools and the Devin permission events only exist in the Claude format, Copilot has
`Notification` but no `PreToolUse`/`PermissionRequest` (fail-closed there), Codex has `PermissionRequest` and `Interrupt` but no
question event. Run live on a real Devin (Windows, USB semaphore, see [Devin](../../README.md#devin)); Codex: run live with the Windows desktop app ([its README](../codex-hooks/README.md)). Not run on a real Mac or Linux box yet; Windows is the tested platform. What is tested for
macOS and Linux: `tools/test-unix-hooks.ps1` (VS Code task **AI Helper: test Unix install + hooks in Docker**) installs the zip in an
Ubuntu container as a normal user, runs every installed hook command with the empty environment of an app started from Finder, and
drives the USB transport against a fake semaphore on a pseudo-terminal.

Unix limits: the Claude usage gauge (`ai-helper-usage-sync.ps1`) reads `~/.claude/.credentials.json`, but macOS keeps the Claude Code login in the
Keychain, so there the gauge stays untouched. The macOS port discovery has only run against a sample `ioreg` tree (the container test, and
by hand on a pseudo-terminal), the Linux one (`/sys`) never against a real board: check it once with a real board (`install-usb` prints the
port, or its error). Also check once that opening and closing the port does not reset the ESP32-C3 (on Windows it does not, 40 opens in a
row were tested): read the board's uptime, send a few hooks, read it again; it must keep counting up. On a Mac (replace the port):

    pwsh -NoProfile -Command '$p=New-Object IO.Ports.SerialPort "/dev/cu.usbmodemXXXX",115200; $p.DtrEnable=$false; $p.RtsEnable=$false; $p.ReadTimeout=1000; $p.Open(); $p.WriteLine("ping"); 1..20 | %{ try{ $l=$p.ReadLine(); if($l -like "@pong*"){ $l; break } }catch{} }; $p.Close()'

It prints `@pong <uptime seconds>`.

GitHub Copilot (CLI and the desktop app) has its **own user-level hooks** in `~/.copilot/hooks/`, installed
from the esphome repo's `ai-helper/tools/copilot-hooks/` — see its README for the mapping and installer. They reuse
`ai-helper-status-sync.ps1` from this folder (the Copilot installer copies it; there is no second
implementation), so every rule below about the script applies there too. Copilot does not read
`~/.claude/settings.json` and Claude does not read `~/.copilot/hooks/`, so the two pipelines never double-fire.

| Script | What it does |
|---|---|
| `ai-helper-status-sync.ps1 -Mode <status> [-Force]` | Sends the status to the USB semaphore and/or presses the status webhook on the WiFi device, per `AI_HELPER_TRANSPORT` (skips as `unchanged` only when the status equals the cached one **and** the wanted transport(s) already got it, so with `both` a USB-only delivery is still followed by the WiFi call; the last status and how it was delivered, `<status>\|<via>`, is cached in `%TEMP%\ai-helper-status-hooks\ai-helper-status.txt`, one file for every workspace). `-Force` sends even when the cache says it was delivered (`set-idle.bat` uses it). What is sent is the most urgent status of all conversations (`ai-helper-sessions.txt` in the same folder, [details](../../README.md#several-conversations-at-once)); `-Force` without a session id is you: `idle` forgets every conversation, any other status is sent as asked. Always exits 0 and logs to `%TEMP%\ai-helper-status-hooks\hook.log` (mode, filter, status, result, `cwd` of the workspace; the `[devin]`/`[claude]`/`[other]` tag is only a guess from environment variables, see below). |
| `ai-helper-usage-sync.ps1` | Pushes the Claude plan usage gauge. Does nothing unless run by Claude Code (`CLAUDE_PROJECT_DIR`/`CLAUDECODE` set), never under Devin (`DEVIN_PROJECT_DIR` set), or with `-Override`. Codex's status hook calls it with `-Override` to post [Codex's own figure](../codex-hooks/README.md#usage-gauge). |
| `ai-helper-usb.ps1` | **Not a hook.** The USB transport both scripts dot-source: finds the ESP32-C3 semaphore's COM port (`VID_303A&PID_1001`), sends the command lines under a named mutex, checks the `@ok` replies, and calls the script's HTTP webhook when USB is missing or busy. Protocol, board and environment variables (`AI_HELPER_TRANSPORT`, `AI_HELPER_USB_SERIAL`): [`../../README.md`](../../README.md#usb-semaphore-esp32-c3). `AI_HELPER_TRANSPORT` is read from the process environment and, when empty there, from the stored user value, so a `setx` also works for sessions that are already running. The default `auto` skips the WiFi device while USB works; use `both` to drive both. Without this file next to them the scripts work as before, HTTP only. |

Other agents run these scripts too: [Copilot](../copilot-hooks/README.md) and [Codex](../codex-hooks/README.md) have
their own installers that copy them, and **Devin** (CLI/Desktop) reads `~/.claude/settings.json` by default, so these
hooks fire in Devin sessions too (see [Devin](../../README.md#devin); tested live on a real Windows PC). The `[claude]`, `[codex]`,
`[copilot]`, `[devin]` or `[other]` tag in `hook.log` is a guess: first the installed folder (`.codex`, or one whose `hooks.json` runs the script, is Codex;
one with `hooks/ai-helper.json` running it is Copilot), then `DEVIN_PROJECT_DIR`, then `CLAUDE_PROJECT_DIR`/`CLAUDECODE`.

Event mapping in `~/.claude/settings.json`:

| Event | `-Mode` / script |
|---|---|
| `UserPromptSubmit` | status `reasoning`, plus usage sync |
| `PreToolUse` (matcher `AskUserQuestion\|ExitPlanMode\|ask_user\|ask_user_question\|exit_plan_mode`) | status `need_user_action` |
| `PreToolUse` (matcher `request_scope\|add_workspace_directory`; Devin permission tools) | status `allow_action` |
| `PostToolUse` | status `reasoning` |
| `PermissionRequest` (**Devin only**: the script ignores it unless `DEVIN_PROJECT_DIR` is set; Claude Code and Copilot use `Notification` above, but Claude Code still starts the script for this entry, see [what that costs](../../README.md#devin)) | status `allow_action` |
| `Notification` `permission_prompt` (Claude/Copilot; Devin has no `Notification`) | status `allow_action` |
| `Notification` `elicitation_dialog` | status `need_user_action` |
| `Stop` | status `classify-stop`, plus usage sync |
| `SessionStart` (matcher `startup\|resume\|clear`, not `compact`: a compaction happens in the middle of work) | status `idle` for this session (a new, resumed or cleared one starts from Idle; another session's `Done` stays on the light) |
| `SessionEnd` | status `idle` (the session was closed or cleared; goes to the USB and/or the WiFi semaphore like every other status, per `AI_HELPER_TRANSPORT`) |

`PreToolUse` and `Notification` commands also pass a `-PayloadFilter` to the status script. Copilot loads
Claude-style settings but ignores the `matcher` (observed: `preToolUse` fired for every tool call, so the
device flipped to `need_user_action` before each one). The script therefore re-checks the real payload and
exits without touching the device status when it does not match:

- `InteractiveTool` needs `tool_name`/`toolName` to be `AskUserQuestion`/`ask_user`/`ask_user_question` or
  `ExitPlanMode`/`exit_plan_mode` (Claude Code and the VS Code compatibility runner send this flat field;
  `ask_user_question` is Devin's name for the question tool).
- `PermissionTool` needs `tool_name` to be `request_scope` or `add_workspace_directory`: Devin tools that wait
  for the user to approve or refuse, so they are `allow_action`, not `need_user_action`.
- `PermissionPrompt` needs `notification_type`/`notificationType` = `permission_prompt` (Claude, Copilot)
  **or** `hook_event_name` = `PermissionRequest` **and** the session is Devin (`DEVIN_PROJECT_DIR` is set; VS Code Copilot Chat also sends that event for tools that need no decision).
- `ElicitationDialog` needs `notification_type`/`notificationType` = `elicitation_dialog`.
- `None` (the default, used by `UserPromptSubmit`, `PostToolUse` and `Stop`) accepts every payload.
- Copilot CLI's `preToolUse` payload has no `toolName`; it sends `toolCalls: [{name, args}]`. The filter
  therefore always ignores it there. That is intended: Copilot CLI reports `ask_user` through the
  `elicitation_dialog` notification instead.
- A payload that is missing or unparsable is ignored too (fail closed: no status change, exit 0).

`classify-stop` (the `Stop` hook) looks only at the **closing paragraph** of the last assistant message
(`Get-LastParagraph`), one sentence or list item at a time (`Get-MessageStatus`, English words). A sentence counts
only when it **asks** for something:

| Result | A question (ends with `?`) with | or a request such as |
| ------ | ------------------------------- | -------------------- |
| `allow_action` | "should I", "want me to", "proceed", "approve", "permission", "confirm", ... | "please confirm", "type yes to confirm", "I need your approval", "waiting for your go-ahead", "you need to approve" |
| `need_user_action` | "can you run / check / flash / ...", "turn on" | "please run", "need you to", "a manual step", "turn on the device" |

Otherwise it is `done`. A statement that only contains such a word ("there's nothing to approve"), a negated
request ("nothing you need to do"), and quoted text or `code` do not count. Before these rules a message that
described the classifier itself lit the red LED and sounded the buzzer. The trade-offs: a question with none of the
words ("Which one?") is read as `done`, and so is a question that is followed by a closing paragraph which asks
nothing. The cases are in `../unix-test/session-test.ps1`.

**`Stop` is not always the end of the task.** When tests or a build run in the background, the agent ends its
turn, waits, and is woken again when they finish. So a `done` result becomes `reasoning` while such work is still
running (`Get-AwaitedWork`; the log line ends with `awaiting=<count>`). A question to the user still wins. The
next `Stop`, with nothing left running, sends `done`.

- Claude Code lists the work in the `Stop` payload (`background_tasks`: shells, subagents, monitors, ...).
- Copilot does not, so the script reads it from the transcript (`transcript_path`, `events.jsonl`: shells
  started or "still running" and not yet completed). That format is not documented; if it changes, the light
  goes back to `Done` too early. Copilot background **subagents** are not covered.
- Commands that never end are not waited for (`Test-Awaited`: `esphome logs`/`dashboard`, `tail -f`,
  `npm run dev` and the like, `http.server`), unless wrapped in `timeout <n>`. Any other never-ending background
  command keeps the light on `Reasoning` until it is stopped; add it to that pattern.
- Scheduled wake-ups (`session_crons`) do not count: nothing is running between them.
- If you stop a background task yourself and the agent is not woken, the light stays on `Reasoning` until the
  next prompt.

An ignored hook writes one log line (`mode`, `filter`, `payloadLength`, `tool`, `notification`,
`result=ignored`) and leaves the webhook and the state file alone. `-DryRun` resolves the status and logs
`result=dry-run` without calling the device; use it, with `-PayloadJson` or a piped payload, to test a hook.

Rules for editing the hook commands in `~/.claude/settings.json`:

- **No double quotes inside `command`.** A PowerShell parent strips them when it starts the child
  `powershell.exe`, the script path breaks and the hook fails. Wrap the whole `-Command` in single quotes
  and use barewords inside.
- **The wrapper reads stdin and passes it as `-PayloadJson`.** Filters and stop classification depend on the
  payload. This is belt and braces: the script falls back to reading stdin itself when `-PayloadJson` is
  empty.
- **Keep the scripts compatible with Windows PowerShell 5.1 AND PowerShell 7.** The Claude and Codex commands call
  `pwsh.exe` where PowerShell 7 is installed and `powershell.exe` otherwise, and Copilot picks its own; do not use PowerShell 7-only parameters such as `ConvertFrom-Json -Depth` or `?:`/`??`. Do not use
  `%TEMP%`/`USERPROFILE` or `\` in paths unguarded: use the helpers (`Get-AiHelperTempDir`, `Get-AiHelperHome`) and nested `Join-Path`. On 5.1 that
  throws, the script's `catch` turns it into a null payload, and every payload-based decision silently
  breaks (every filter fails closed and `classify-stop` always says `done`). This script did exactly that
  until the `-Depth` was removed.
- **Never print to stdout from the status script.** `UserPromptSubmit` stdout is injected into Claude's
  context. It only logs to the file. The same goes for `ai-helper-usb.ps1`: its functions return values, they
  never write output.
- **Never drive DTR/RTS on the USB port.** The ESP32-C3's USB Serial/JTAG block resets the chip or enters the
  bootloader on certain DTR/RTS sequences. `ai-helper-usb.ps1` sets both off before opening; keep it that way
  (opening it 40 times in a row left the board running).
- **Use .NET registry calls, not `Get-ChildItem HKLM:`, to find the port.** The PowerShell registry provider costs
  about half a second to load and this runs on every hook; the .NET calls take about 40 ms.
- **Don't rely on `${CLAUDE_PROJECT_DIR}` or `args`.** Copilot doesn't define the variable, and the scripts no
  longer live in the project. The commands find them through `$env:USERPROFILE`, so they work from any
  working directory.
- **Keep `; exit 0`.** Copilot CLI turns a failing `PermissionRequest`/`PreToolUse` hook into a denial, so a
  status light must never be able to fail. The status script also wraps its body in try/catch and always exits 0.
- **Copilot: use `Notification` (`permission_prompt`, `elicitation_dialog`), not `PermissionRequest`.** Both
  agents send the notifications. Copilot's `permissionRequest` fires before every tool call, even auto-approved
  ones, so `copilot-hooks` does not use it. **Devin is the exception:** it has no documented `Notification`
  event, so `PermissionRequest` is its only permission-hook equivalent and `settings-hooks.json` includes it.
  Still to be validated in a real Devin session: if it fires for auto-approved tools too (constant false
  `allow_action`), remove the `PermissionRequest` group and keep only the `request_scope|add_workspace_directory`
  mapping; Devin then has no accurate hook for general permission prompts. Caveat: VS Code Copilot Chat with
  `chat.useClaudeHooks` reads `~/.claude/settings.json` and could fire this group on every tool call.
- **Only use events Copilot really has** (`sessionStart`, `userPromptSubmitted`, `preToolUse`,
  `permissionRequest`, `postToolUse`, `agentStop`, `notification`, ...). `AllowAction` and `Done` are not events.
- Copilot tool names are lower case (`ask_user`), Claude's are capitalised (`AskUserQuestion`), Devin's are
  `ask_user_question` / `exit_plan_mode`; matchers list all of them.
- **Do not identify the runner only from `CLAUDE_PROJECT_DIR` or `CLAUDECODE`.** VS Code's Claude-hook
  compatibility runner, Copilot in VS Code and Devin can set Claude-style environment variables. The installed Codex and
  Copilot copies are therefore named by their folder; for the others the `[devin]`/`[claude]`/`[other]`
  log tag is only a guess (`[devin]` when `DEVIN_PROJECT_DIR` is set, checked before the Claude variables). Filter on the hook payload
  instead. (`ai-helper-usage-sync.ps1` still decides this from the environment: it does nothing when
  `DEVIN_PROJECT_DIR` is set; see its header.)
- **Devin** (Desktop/CLI) reads `~/.claude/settings.json` too. Its payloads may have no `cwd`; the log then uses
  `DEVIN_PROJECT_DIR`. The hook process's `%TEMP%` differs from a terminal's: under Devin Desktop the log can be
  `%LOCALAPPDATA%\Temp\1\ai-helper-status-hooks\hook.log`. Restart the Devin session after changing
  `settings.json`; hook definitions are read at session start. Known limits: no `elicitation_dialog` equivalent
  (MCP/server-initiated elicitation is not covered), Stop payloads have no documented `background_tasks` (the
  light may go to `Done` while background work runs), and no usage gauge.
- The usage gauge is the **Claude** plan's. Don't make it run for Copilot or relabel it "GitHub Copilot";
  nothing sets Copilot's gauge automatically (it has no hook-accessible usage feed).

VS Code Copilot Chat (not the CLI agent) only loads Claude-style hook settings when the user setting
`chat.useClaudeHooks` is on.
