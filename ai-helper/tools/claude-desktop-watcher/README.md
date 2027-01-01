# Claude desktop window watcher (Windows, macOS, Linux)

The desktop app's Chat and Projects run no hooks, so the semaphore does not follow them. This background script reads
the button names in the Claude window (Windows UI Automation, not the conversation text) and sends the status through
the installed Claude hook script.

| Button in the window | Status |
|---|---|
| `Stop response` (chat) or `Stop` (project session) | reasoning |
| `Allow...` / `Deny` | allow_action |
| `Skip` appears while Claude is working | need_user_action |
| none of these any more | done |

Install the hooks first, then (the zips have `install-desktop-watcher.bat` / `.command` launchers):

```
powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\tools\install-desktop-watcher.ps1     # Windows
pwsh -NoProfile -File ai-helper/tools/install-desktop-watcher.ps1                                    # macOS, Linux
... uninstall-desktop-watcher.ps1 [-Check]                                                          # remove it (same folder)
```

| OS | Reads the buttons with | Needs | Tested |
|---|---|---|---|
| Windows | UI Automation | nothing | on a real Claude app |
| macOS | `ai-helper-buttons-mac.swift` (Accessibility API) | Xcode command line tools, Accessibility permission | **not run yet** |
| Linux (Claude beta: Ubuntu, Debian) | `ai-helper-buttons-linux.py` (AT-SPI) | `python3-gi gir1.2-atspi-2.0`, Claude started with `--force-renderer-accessibility` | **not run with the Claude app** |

`tools/uninstall.ps1` (all agents, or `claude`) removes the watcher too.

It sends through the same script as the hooks, so USB, WiFi and MQTT follow your transport setting.

## Devin Desktop (experimental)

Local Devin already drives the light through the Claude hooks, so try those first. The same watcher can follow the Devin
Desktop window: `install-devin-watcher` / `uninstall-devin-watcher` (same folder and launchers as the Claude ones; install
the hooks first). **It has not been run with Devin, and its button names are guesses.** Calibrate it:

1. Record, while Devin writes a long reply and then asks for an approval (4 minutes, sends nothing):
   - Windows: `powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.ai-helper\devin-watcher\ai-helper-desktop-watch.ps1" -App devin -Record`
   - macOS, Linux: `pwsh -NoProfile -File ~/.ai-helper/devin-watcher/ai-helper-desktop-watch.ps1 -App devin -Record`
2. Look in `record-devin.log` (next to the script) for the buttons present only while it writes or waits. It can hold
   chat titles, so read it before you share it.
3. Write them to `buttons-devin.json` in the same folder, e.g. `{"busy":"^Cancel$","allow":"^(Run|Reject)$","ask":"^Skip$"}`,
   and run `install-devin-watcher` again.

With the hooks and this watcher both active, both drive the light: the window counts as one more conversation, and the
light shows the most urgent one ([several conversations](../../README.md#several-conversations-at-once)).

Limits (both watchers):

- It sees the conversation on screen. Switching to another one during a reply reads as done.
- The button names are the English ones and an app update can rename them.
- `Stop response`, `Stop` and `Skip` were recorded from the app (version 19.56994.1). The `Allow` / `Deny` names are assumed
  and have not been seen on a real prompt.

Log: `%TEMP%\ai-helper-status-hooks\hook.log`, lines with `cwd=claude-desktop-window` (the Devin watcher:
`cwd=devin-desktop-window`).
