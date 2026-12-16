# AI Helper hooks

These hooks are **user level**: the definition lives in `~/.claude/settings.json` and the scripts in
`~/.claude/hooks/ai-helper/`, so every repo and the Claude desktop app's Code tab run the same copy. Do **not**
add the same events to a repo's `.claude/settings.json`: user and project hooks are both applied, so each hook
would run twice (and the usage sync would ping the API twice).

**Source of truth: the esphome repo, `ai-helper/claude-hooks/`.** `~/.claude/hooks/ai-helper/` is an installed
copy of it (edit the repo copy, not the installed one). After a Windows reinstall or on a new PC, clone the repo
and run

    powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\claude-hooks\install.ps1

It copies the scripts and this README to `~/.claude/hooks/ai-helper/` and merges `settings-hooks.json` into
`~/.claude/settings.json`. **Existing hooks are merged, not overwritten:** only hooks whose command runs
`ai-helper-status-sync.ps1` or `ai-helper-usage-sync.ps1` (from any folder, `/` or `\` in the path, so an older
hand-written copy is replaced instead of doubled) are replaced; every other hook (also one that shares a group with
ours, and your own `matcher`s), every other event and every other setting is kept. Ours are added after yours on the
same event, and Claude runs all hooks of an event, so both run. Whatever it changes is first copied to `~/.claude/backups/ai-helper-install-<time>/`. Safe to run again
(changes nothing when already in sync). To change a hook, edit the repo copy and run it again;
`install.ps1 -Check` lists differences without changing anything (exit code 1 = not in sync). Claude sessions
read hooks at start, so restart them afterwards.

GitHub Copilot (CLI and the desktop app) has its **own user-level hooks** in `~/.copilot/hooks/`, installed
from the esphome repo's `ai-helper/copilot-hooks/` — see its README for the mapping and installer. They reuse
`ai-helper-status-sync.ps1` from this folder (the Copilot installer copies it; there is no second
implementation), so every rule below about the script applies there too. Copilot does not read
`~/.claude/settings.json` and Claude does not read `~/.copilot/hooks/`, so the two pipelines never double-fire.

| Script | What it does |
|---|---|
| `ai-helper-status-sync.ps1 -Mode <status> [-Force]` | Sends the status to the USB semaphore and/or presses the status webhook on the WiFi device, per `AI_HELPER_TRANSPORT` (skips as `unchanged` only when the status equals the cached one **and** the wanted transport(s) already got it, so with `both` a USB-only delivery is still followed by the WiFi call; the last status and how it was delivered, `<status>\|<via>`, is cached in `%TEMP%\ai-helper-status-hooks\ai-helper-status.txt`, one file for every workspace). `-Force` sends even when the cache says it was delivered (`set-idle.bat` uses it). Always exits 0 and logs to `%TEMP%\ai-helper-status-hooks\hook.log` (mode, filter, status, result, `cwd` of the workspace; the `[claude]`/`[other]` tag is only a guess from environment variables, see below). |
| `ai-helper-usage-sync.ps1` | Pushes the Claude plan usage gauge. Does nothing unless run by Claude Code (`CLAUDE_PROJECT_DIR`/`CLAUDECODE` set), or with `-Override`. |
| `ai-helper-usb.ps1` | **Not a hook.** The USB transport both scripts dot-source: finds the ESP32-C3 semaphore's COM port (`VID_303A&PID_1001`), sends the command lines under a named mutex, checks the `@ok` replies, and calls the script's HTTP webhook when USB is missing or busy. Protocol, board and environment variables (`AI_HELPER_TRANSPORT`, `AI_HELPER_USB_SERIAL`): [`../README.md`](../README.md#usb-semaphore-esp32-c3). `AI_HELPER_TRANSPORT` is read from the process environment and, when empty there, from the stored user value, so a `setx` also works for sessions that are already running. The default `auto` skips the WiFi device while USB works; use `both` to drive both. Without this file next to them the scripts work as before, HTTP only. |

Other agents run these scripts too: [Copilot](../copilot-hooks/README.md) and [Codex](../codex-hooks/README.md) have
their own installers that copy them, and **Devin** (CLI/Desktop) reads `~/.claude/settings.json` by default, so these
hooks should also fire in Devin sessions (see [Devin](../README.md#devin); untested). The `[claude]`, `[codex]`,
`[devin]` or `[other]` tag in `hook.log` is a guess: the installed folder (`.codex`), `DEVIN_PROJECT_DIR`,
`CLAUDE_PROJECT_DIR`/`CLAUDECODE`.

Event mapping in `~/.claude/settings.json`:

| Event | `-Mode` / script |
|---|---|
| `UserPromptSubmit` | status `reasoning`, plus usage sync |
| `PreToolUse` (matcher `AskUserQuestion\|ExitPlanMode\|ask_user\|exit_plan_mode`) | status `need_user_action` |
| `PostToolUse` | status `reasoning` |
| `Notification` `permission_prompt` | status `allow_action` |
| `Notification` `elicitation_dialog` | status `need_user_action` |
| `Stop` | status `classify-stop`, plus usage sync |
| `SessionStart` (matcher `startup\|resume\|clear`, not `compact`: a compaction happens in the middle of work) | status `idle` (a new, resumed or cleared session starts from Idle, e.g. after the light was left on Done) |
| `SessionEnd` | status `idle` (the session was closed or cleared; goes to the USB and/or the WiFi semaphore like every other status, per `AI_HELPER_TRANSPORT`) |

`PreToolUse` and `Notification` commands also pass a `-PayloadFilter` to the status script. Copilot loads
Claude-style settings but ignores the `matcher` (observed: `preToolUse` fired for every tool call, so the
device flipped to `need_user_action` before each one). The script therefore re-checks the real payload and
exits without touching the device status when it does not match:

- `InteractiveTool` needs `tool_name`/`toolName` to be `AskUserQuestion`/`ask_user` or
  `ExitPlanMode`/`exit_plan_mode` (Claude Code and the VS Code compatibility runner send this flat field).
- `PermissionPrompt` / `ElicitationDialog` need `notification_type`/`notificationType` to be
  `permission_prompt` / `elicitation_dialog`.
- `None` (the default, used by `UserPromptSubmit`, `PostToolUse` and `Stop`) accepts every payload.
- Copilot CLI's `preToolUse` payload has no `toolName`; it sends `toolCalls: [{name, args}]`. The filter
  therefore always ignores it there. That is intended: Copilot CLI reports `ask_user` through the
  `elicitation_dialog` notification instead.
- A payload that is missing or unparsable is ignored too (fail closed: no status change, exit 0).

`classify-stop` (the `Stop` hook) looks only at the **closing paragraph** of the last assistant message
(`Get-LastParagraph`) for its keyword lists: `allow_action` for "should I", "permission", "confirm", ...,
`need_user_action` for "please run", "need you to", ..., otherwise `done`. A message that merely mentions those
words earlier on, or quotes them, is `done`. Before this rule a message that described the classifier itself
("Should I proceed?" in a test table, the word "permission") lit the red LED and sounded the buzzer.
The trade-off: a question that is followed by a closing paragraph without any keyword is read as `done`.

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
- **Keep the scripts compatible with Windows PowerShell 5.1.** The hook commands call
  `powershell.exe`; do not use PowerShell 7-only parameters such as `ConvertFrom-Json -Depth`. On 5.1 that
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
- **Use `Notification` (`permission_prompt`, `elicitation_dialog`), not `PermissionRequest`.** Both agents
  send these. `PermissionRequest` fires before every Copilot tool call, even auto-approved ones.
- **Only use events Copilot really has** (`sessionStart`, `userPromptSubmitted`, `preToolUse`,
  `permissionRequest`, `postToolUse`, `agentStop`, `notification`, ...). `AllowAction` and `Done` are not events.
- Copilot tool names are lower case (`ask_user`), Claude's are capitalised (`AskUserQuestion`); matchers list both.
- **Do not identify the runner only from `CLAUDE_PROJECT_DIR` or `CLAUDECODE`.** VS Code's Claude-hook
  compatibility runner can set Claude-style environment variables, so the `[claude]`/`[other]` log tag is
  only a guess. Filter on the hook payload instead. (`ai-helper-usage-sync.ps1` still decides this from the
  environment alone; see its header.)
- The usage gauge is the **Claude** plan's. Don't make it run for Copilot or relabel it "GitHub Copilot";
  nothing sets Copilot's gauge automatically (it has no hook-accessible usage feed).

VS Code Copilot Chat (not the CLI agent) only loads Claude-style hook settings when the user setting
`chat.useClaudeHooks` is on.
