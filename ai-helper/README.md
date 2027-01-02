# AI Helper

ESP32 firmware that gives coding agents (Claude Code, GitHub Copilot, ...) a physical presence on the desk: an RGB **status semaphore** (LED + buzzer) that shows what the agent is currently doing, plus an optional **mouse mover** (servo + LCD) that keeps the workstation awake during long runs.

Both modules share one ESPHome codebase and can be flashed together on one board or as two independent devices.

## Local mode only (Claude and Devin)

> **The light follows Claude and Devin only when they run in local mode**, on a computer where you installed the hooks. Sessions that run in Anthropic's or Devin's cloud do not run those hooks, even when they can reach files on your computer.

| Where the agent runs | Does the light follow it? |
|---|---|
| Claude Code: terminal, VS Code, or the desktop app's **Code** tab with **Local** | Yes, through the hooks |
| Devin CLI / Desktop, local | Yes, through the same hooks ([Devin](#devin)) |
| Claude desktop app, Chat and Projects | No hooks. Optionally install the [desktop watcher](#optional-claude-desktop-watcher) |
| Claude on the web or a phone, Claude Code cloud sessions, Devin cloud sessions | No |

A remote machine that you set up yourself (a dev box, an AWS WorkSpace) counts as local to its agent: install the hooks there with [`install-mqtt`](#mqtt-semaphore-agents-on-another-machine).

### Optional: Claude desktop watcher

For Claude only. **No other installer installs it**; run `install-desktop-watcher` yourself if you want the light to follow Chat and Projects in the Claude desktop app, after installing the hooks. It reads the names of the buttons in the Claude window, not the conversation text. Tried on Windows; not run on a real Mac or with the Linux Claude app. How it works, its limits and how to remove it: [the watcher README](tools/claude-desktop-watcher/README.md).

Local Devin Desktop uses the hooks. There is also an experimental [Devin window watcher](tools/claude-desktop-watcher/README.md#devin-desktop-experimental) (`install-devin-watcher`), not yet run with Devin.

## Video

[![AI Helper demo video](https://img.youtube.com/vi/Ve-P4YmRdPM/0.jpg)](https://youtu.be/Ve-P4YmRdPM)

---

## Connect to WiFi

Every AI Helper device is connected the same way, once, from a phone or a laptop. **No WiFi name or password is written into the firmware** (there is nothing to put in `secrets.yaml`): you enter them in the device's own setup page, and the device keeps them in its flash, so they survive every later update.

1. **Flash the board once over USB** ([Build / Flash](#build--flash); the USB semaphore: [Flash and OTA](#usb-semaphore-esp32-c3)). A board with no saved network starts its own **setup network** as soon as it boots.
2. **Join the setup network** from the WiFi list of a phone or laptop. The name depends on the build, the password is `password` for all of them:

   | Build | Setup network |
   |---|---|
   | `ai-helper-device.yaml` (semaphore + mouse mover) | `AP-AI-Helper` |
   | `semaphore-webhook-device.yaml` (WiFi semaphore) | `AP-AI-Semaphore` |
   | `semaphore-usb-device.yaml`, `semaphore-mqtt-device.yaml` (ESP32-C3) | `AP-AI-Sem-USB` |
   | `mouse-mover-device.yaml` | `AP-Mouse-Mover` |

   A device with the LCD shows the name on its first line (`AP:AP-Mouse-Mover`) while it has no network.
3. **Enter your network.** The setup page (a "captive portal", the same as a hotel WiFi sign-in) opens by itself after joining; if it does not, open `http://192.168.4.1` in a browser. Pick your network from the list, enter its password and press **Save**.
4. The board restarts, joins your network and its setup network disappears. That is all; the status light works from here on.

**Good to know**

- **2.4 GHz only.** The ESP32 does not see a 5 GHz-only network (a router that offers one name for both bands is fine). Open and WPA2 / WPA3 *personal* networks work; networks that ask for a web login after joining, or WPA2-Enterprise, do not.
- **Wrong or changed network.** If the saved network cannot be reached (new router, changed password, the board moved to another place), the setup network comes back by itself after about a minute: repeat steps 2-4.
- **Switch the network while the old one still works.** Press **WiFi Forget** (the button `<device name> WiFi Forget`, on the device's web page or in Home Assistant). It deletes only the WiFi credentials (every other setting stays), reboots, and after about a minute the setup network is there again.
- **Find the board afterwards.** Its web page is at `http://<device name>.local/` (`ai-semaphore`, `ai-semaphore-usb`, `ai-helper`, `mouse-mover`), or look up that name in the router's client list; the **WiFi Name** entity shows which network it joined. The address is what [`install-webhook`](#webhook-setup-for-claude-code-and-copilot) asks for on a computer that talks to the WiFi semaphore.
- **The USB semaphore works without WiFi** (the hooks use the cable); WiFi adds Home Assistant, the web page and updates over the air. The MQTT build needs a network with internet access: [`mqtt/README.md`](mqtt/README.md).
- The setup network is only up while the board has no network, but its password is in this repository: to change it, set `ap_password` (8 characters or more) in the device's `substitutions` and flash again.

---

## Hardware

3D-printable enclosure parts are in [`stl/`](stl/):

- `MMBottom.stl` / `MMTop.stl` — mouse mover enclosure base and lid
- `MMHPart1.stl` .. `MMHPart4.stl`, `MMHPart2Long.stl` — mover arm/horn segments (use `MMHPart2Long.stl` instead of `MMHPart2.stl` for the extended-reach variant)
- `Semaphor - Holder.stl`, `Semaphor - Sem Bottom.stl`, `Semaphor - Sem Top.stl`, `Semaphor - Screw.stl` — semaphore enclosure parts
- `A1M AI-Helper.3mf` — combined 3MF project file for the semaphore parts
- Enclosures for the [USB semaphore](#usb-semaphore-esp32-c3) (ESP32-C3 SuperMini + 3-LED strip + Ø12 x 6.5 mm buzzer), two variants of the same design. Both have the same look and the same 15 x 15 mm holder pattern as the WiFi box, so `Semaphor - Holder.stl` and `Semaphor - Screw.stl` fit unchanged, and both are 74 mm long instead of 64 so the board has a zone of its own (nothing above it, 1 mm of play along it, guide ribs 0.1 mm wider than its 17.88 mm; the buzzer ring is 0.1 mm wider than the Ø12 buzzer on each side). Print the box open side up and the lid face down, no supports; the small hold-down post (below) stands on its flat end, pilot hole up.
  - `Semaphor C3 - Sem Bottom.stl` / `Semaphor C3 - Sem Top.stl` / `Semaphor C3 - Sem Clamp.stl` — USB-C on the **right** end when you look at the front (the three windows sit towards the left, like the WiFi lid), 22 mm deep like the WiFi box.
  - `Semaphor C3 Left Thin - Sem Bottom.stl` / `Semaphor C3 Left Thin - Sem Top.stl` / `Semaphor C3 Left Thin - Sem Clamp.stl` — the mirror image: USB-C on the **left** end, the windows towards the right, and only 14 mm deep (12 mm inside).
  - Assembly (both): the buzzer drops into the ring at the end opposite the board from the top, sound-face-down over the Ø3 sound hole in the floor (wires out through the slot in the ring); the board is lowered straight into the pocket at the USB-C end (nothing is above it) and pushed against the end wall so its USB-C sits in the end opening; the LED strip (cut to 3 LEDs, LEDs up) lies flat on the bar with its tip on the shelf and its last few millimetres hanging over the board; then the lid goes on with the printed face on the box and the visors pointing out, so the LEDs sit in the windows, and four screws (Ø2.1 pilot holes) close it. The lid is a plain three-window panel like the WiFi one, plus one more Ø2.8 hole over the board.
  - Board hold-down (`... - Sem Clamp.stl`, one per variant, its length differs): the SuperMini has no mounting holes, so it rattled in its pocket. The clamp is a Ø6 post (15.9 mm for the 22 mm box, 7.9 mm for the thin one) with a Ø2.1 pilot hole in its top. **Screw it to the lid first** with one of the corner screws, from the outside through the extra lid hole, with the lid's printed face towards you; then close the box as usual and the post's flat end stands on the board, which can no longer lift or rattle. It is 0.1 mm longer than the gap, so closing the lid presses it on lightly; it is placed on the chip at the middle of the board (an estimate: 7.0 x 6.4 x 1.0 mm, 2.5 mm towards the antenna end from the middle; `CHIP_DX`/`CHIP_H` in `tools/semaphor_c3_cad.py` if yours differs, then run the script again). Check on the real board that the post lands on the chip or on bare PCB, not on a tall part; if the post does not touch (the board is 1 mm lower under it) stick a 1 mm self-adhesive foam pad on its flat end.
- `Semaphor C3.FCStd`, `Semaphor C3 Left Thin.FCStd` — the FreeCAD projects of those two variants (the two print parts plus an assembly preview with the board, strip and buzzer). They are generated by [`tools/semaphor_c3_cad.py`](tools/semaphor_c3_cad.py): change the parameters or the `VARIANTS` list at the top and run `FreeCADCmd.exe tools\semaphor_c3_cad.py` to rebuild every project and STL.

Common electronics for both modules:

- ESP32 dev board (esp-idf framework)
- Semaphore: WS2812 4-LED strip (`GPIO26`), passive buzzer via LEDC PWM (`GPIO25`, channel 2)
- Mouse mover: SG90-class servo (`GPIO23`, LEDC channel 0), 16x2 LCD over I2C (`GPIO21`/`GPIO22`, PCF8574 backpack), 4 push buttons (OK/Up/Down/Right), built-in blue status LED (`GPIO2`)

---

## Project layout

| File | Purpose |
|---|---|
| [`ai-helper-device.yaml`](ai-helper-device.yaml) | Combined build — both modules on one ESP32 (`ai-helper` device) |
| [`semaphore-webhook-device.yaml`](semaphore-webhook-device.yaml) | Standalone semaphore-only build for the WiFi webhook transport, no USB (`ai-semaphore` device) |
| [`semaphore-usb-device.yaml`](semaphore-usb-device.yaml) | Semaphore on an **ESP32-C3 plugged into the PC by USB** (`ai-semaphore-usb` device): the hooks drive it over a COM port — see [USB semaphore](#usb-semaphore-esp32-c3) |
| [`ai-helper-usb-serial.yaml`](ai-helper-usb-serial.yaml) / [`.h`](ai-helper-usb-serial.h) | USB command channel package for the C3 build: line protocol over the USB Serial/JTAG port |
| [`semaphore-mqtt-device.yaml`](semaphore-mqtt-device.yaml) / [`ai-helper-mqtt.yaml`](ai-helper-mqtt.yaml) | The USB semaphore **plus an MQTT channel**: the board subscribes to a broker over WiFi, so agents on another machine (AWS WorkSpace, remote box) can drive it with no USB cable - see [Remote semaphore](#mqtt-semaphore-agents-on-another-machine) |
| [`tools/flash-mqtt.ps1`](tools/flash-mqtt.ps1) | Flasher for the MQTT semaphore (VS Code task **AI Helper: flash MQTT semaphore**): installs ESPHome if needed, asks for the broker, writes `secrets.yaml`, builds and flashes the board |
| [`tools/install-mqtt.ps1`](tools/install-mqtt.ps1) | Hook install for the machine WITHOUT the device: hooks + the `mqtt` transport + a test. Guide: [`mqtt/README.md`](mqtt/README.md) |
| [`secrets.example.yaml`](secrets.example.yaml) | Template of `secrets.yaml` (git-ignored) with the MQTT settings the remote build needs |
| [`mouse-mover-device.yaml`](mouse-mover-device.yaml) | Standalone mouse-mover-only build (`mouse-mover` device) |
| [`ai-helper-common.yaml`](ai-helper-common.yaml) | Shared package: logger, OTA, API, time, WiFi/AP, captive portal, web server, `http_request`, Restart / WiFi Forget buttons, Reset Reason and WiFi name/RSSI/channel sensors |
| [`ai-helper-crashdiag.yaml`](ai-helper-crashdiag.yaml) | Crash diagnostics for the combined build, with `panic_capture.h`, `wdt_forensics.h`, `elf_archive/` and `tools/decode_panic.py` — see [Crash diagnostics](#crash-diagnostics) |
| [`ai-helper-defaults.yaml`](ai-helper-defaults.yaml) | Shared substitutions: brightness/buzzer ranges, color and LED-assignment option lists |
| [`ai-helper-semaphore.yaml`](ai-helper-semaphore.yaml) / [`.h`](ai-helper-semaphore.h) | Semaphore module: status LED, buzzer, per-status color/brightness/buzzer config, webhook buttons |
| [`ai-helper-mouse-mover.yaml`](ai-helper-mouse-mover.yaml) / [`.h`](ai-helper-mouse-mover.h) | Mouse mover module: servo sweep, LCD menu, random.org-seeded randomization |
| [`ai-helper-mouse-mover-defaults.yaml`](ai-helper-mouse-mover-defaults.yaml) | Mouse mover substitutions: pins, angle/step/delay ranges, timing |
| [`tools/claude-hooks/`](tools/claude-hooks/) | Claude Code **user-level** hooks for the semaphore (status light + usage gauge): scripts (incl. `ai-helper-usb.ps1`, the USB transport shared with the Copilot hooks), `settings-hooks.json`, `install.ps1` — see [Claude Code](#claude-code) |
| [`tools/codex-hooks/`](tools/codex-hooks/) | OpenAI Codex **user-level** hooks for the semaphore (Codex desktop app and CLI; same status script): `hooks.template.json`, `install.ps1` — see [OpenAI Codex](#openai-codex) |
| [`tools/copilot-hooks/`](tools/copilot-hooks/) | GitHub Copilot **user-level** hooks for the semaphore (status light, reusing the same status script): `ai-helper.json`, `install.ps1` — see [GitHub Copilot](#github-copilot) |
| [`tools/install-usb.ps1`](tools/install-usb.ps1) | Hook install for a computer that only has the USB semaphore (Claude + Copilot hooks, `AI_HELPER_TRANSPORT=usb`, pings the board) — see [USB semaphore](#usb-semaphore-esp32-c3) |
| [`tools/install-webhook.ps1`](tools/install-webhook.ps1) | Hook install for a computer that talks to the WiFi semaphore over HTTP (asks for its address, checks that it answers, Claude + Copilot hooks, `AI_HELPER_TRANSPORT=http`, blinks the light) — see [Webhook setup](#webhook-setup-for-claude-code-and-copilot) |
| [`tools/uninstall.ps1`](tools/uninstall.ps1) | Takes the hooks out again (all agents or one), removing only the AI Helper's: hooks of other tools stay, also in the same files; `-Check` lists, nothing is changed without asking — see [Uninstall](#uninstall) |
| [`tools/diagnose-mqtt.ps1`](tools/diagnose-mqtt.ps1), [`tools/set-idle.ps1`](tools/set-idle.ps1), [`tools/check-hooks.ps1`](tools/check-hooks.ps1) | Where the MQTT chain breaks; back to Idle on demand; static check that the Claude/Copilot/Codex hook definitions agree |
| [`tools/make-installer-zips.ps1`](tools/make-installer-zips.ps1) | VS Code task **AI Helper: build install zips (win, mac, linux)**: writes `dist/ai-helper-win.zip`, `-mac.zip` and `-linux.zip`, the packages for another computer — see [Install on another computer](#install-on-another-computer-zips) |
| [`tools/make-qr-sheet.ps1`](tools/make-qr-sheet.ps1) / [`tools/qr-code.ps1`](tools/qr-code.ps1), [`qr/`](qr/) | VS Code task **AI Helper: regenerate QR codes**: the printable A4 sheet of four QR codes (README, Windows, macOS and Linux zip) in `qr/`, and the PowerShell QR encoder it uses — see [Printable QR codes](#printable-qr-codes) |
| [`tools/test-usb-semaphore.ps1`](tools/test-usb-semaphore.ps1) | VS Code task **AI Helper: test the USB semaphore**: tests an assembled ESP32-C3 semaphore plugged into this PC — Reasoning, User action, Allow permission, Done, then Idle after a minute — see [Test an assembled USB board](#test-an-assembled-usb-board) |
| [`tools/test-unix-hooks.ps1`](tools/test-unix-hooks.ps1), [`tools/unix-test/`](tools/unix-test/) | VS Code tasks **AI Helper: test Unix install + hooks in Docker**: the mac/linux zip installed and its hooks run in a Linux container, with a fake semaphore — see [Testing the macOS and Linux install without a Mac](#testing-the-macos-and-linux-install-without-a-mac) |
| [`tools/strip-photo-gps.ps1`](tools/strip-photo-gps.ps1) | VS Code tasks **AI Helper: strip GPS location from photos and videos** / **check photos … (no changes)**: phone photos carry the GPS position of where they were taken, and the repo is public — this removes it from every JPEG and MP4 in the repo without re-encoding the picture (originals go to the git-ignored `dist/photo-originals/`) — see [Photos](#photos) |
| [`tools/`](tools/) | Everything that is not device source: the scripts above, the hook folders, `decode_panic.py` (crash decoder, see [Crash diagnostics](#crash-diagnostics)) and `semaphor_c3_cad.py` (FreeCAD generator of the C3 enclosures in `stl/`) |
| `secrets.yaml` | MQTT broker settings and OTA password of the remote semaphore build only (not committed); WiFi is set on the device, see [Connect to WiFi](#connect-to-wifi) |

Every flashable ESPHome entry file is named `*-device.yaml`; the other `ai-helper-*.yaml` files are packages they include. **Scripts are PowerShell only** (`tools/*.ps1`): Windows PowerShell 5.1 is on every Windows, PowerShell 7 runs the same files on macOS and Linux, so there is one implementation of the hooks and the installers, not a `.bat`/`.sh`/Python copy per OS. The zips add a few generated lines of launcher (`.bat` on Windows, `.command` on macOS) so a double-click works.

Both device modules are compiled behind `platformio_options.build_flags` (`AI_HELPER_SEMAPHORE_BUILD_ENABLED`, `AI_HELPER_MOUSE_MOVER_BUILD_ENABLED`), so the combined `ai-helper-device.yaml` build includes both; the standalone YAMLs each enable only one.

---

## Semaphore module

Shows the AI agent's current phase via an RGB LED (one of 3 physical positions: Red/Yellow/Green segment) and an optional buzzer beep.

Status states: `Idle`, `Reasoning`, `Done`, `Need User Action`, `Allow Action`, `Custom1`, `Custom2`. Each status has independently configurable LED color, LED position, brightness, and buzzer (enable/frequency/duration).

Status can be changed:

- From Home Assistant, via the `AI Status` select entity
- Over the native API, via the `set_ai_status` action (also `claude_status_hook` / `copilot_status_hook`, kept as aliases)
- Over HTTP, by POSTing to the ESPHome web server's button-press REST endpoint (this is what the [Webhook setup](#webhook-setup-for-claude-code-and-copilot) below uses):

  ```
  POST http://<device-ip>/button/webhook_<status>/press
  ```

  where `<status>` is one of `idle`, `reasoning`, `done`, `need_user_action`, `allow_action`, `custom1`, `custom2`.

## USB semaphore (ESP32-C3)

The same semaphore on an **ESP32-C3** that stays plugged into the PC: [`semaphore-usb-device.yaml`](semaphore-usb-device.yaml). The agent hooks talk to it over the USB cable as a COM port instead of an HTTP webhook, so the light needs no WiFi, no IP address and no network round trip. WiFi stays on for Home Assistant, the web page and OTA updates.

**Board.** Any ESP32-C3 board whose USB-C connector goes straight to the chip (GPIO18/19: SuperMini, XIAO ESP32-C3, DevKitM-1). It shows up as a COM port with no driver (`VID_303A&PID_1001`); its USB serial number is the MAC. Boards with a CH340/CP210x bridge chip use UART0 instead and need a different config. Pins (substitutions in the device file): WS2812 strip `GPIO4`, passive buzzer `GPIO5`. Avoid `GPIO18/19` (USB) and `GPIO2/8/9` (strapping). The board's own blue LED (`usb_activity_led_pin`, `GPIO8` on the SuperMini, lit when the pin is LOW, so `usb_activity_led_inverted: "true"`) flashes for 150 ms on every status, `usage` or `source` command, so you can see the hooks reaching the device; if it is lit at rest and goes dark on a command, set `usb_activity_led_inverted` to `"false"`.

**LEDs, wiring and settings without Home Assistant.** The strip here is **3** WS2812 LEDs (the enclosure has three windows), not the WiFi semaphore's four: the device file overrides the shared `sem_led_*` substitutions (3 LEDs, index 0 is the one next to the board, where the data goes in). Red is on the LED farthest from the USB end (the top when the box stands on its USB end), yellow in the middle, green next to the board. Defaults on this device: *Reasoning* is the rainbow over all three LEDs (the WiFi device keeps yellow), *Done* (the agent stopped) is green with one beep, *Need User Action* is red with two beeps, and *Done* goes back to *Idle* by itself after 10 minutes (**Done Auto Idle**, minutes, `0` = stay on Done until the next status; the countdown restarts on every Done, and the WiFi semaphore ships with `0`); change any of them with the colour, LED and buzzer entities. If the box hangs the other way up, set **LED Order** to `Red next to USB`. Every setting (status, colours, brightness, buzzer, LED order) is a normal entity, so besides Home Assistant it is on the device's own web page, `http://ai-semaphore-usb.local/` or its IP address; nothing needs Home Assistant, and `web_server: local: true` keeps the page's scripts in the firmware so it also loads when the PC has no internet access. Settings are stored in flash. Wiring: the strip's 5 V and the buzzer come from the board's `5V` pin, which is the USB supply itself (one LED at a time at 20 % is about 15 mA; keep the brightness at 50 % or less), with a 330 Ω resistor in the data line to `GPIO4` and 100-470 µF across the strip's 5 V and GND. A buzzer that draws more than about 20 mA must be switched by a transistor, not driven from `GPIO5` directly.

**Protocol** ([`ai-helper-usb-serial.h`](ai-helper-usb-serial.h)): one text line per command, verbs are case-insensitive. The port also carries ESPHome's log lines, so every reply starts with `@`.

| Host sends | Device replies |
|---|---|
| `idle`, `reasoning`, `done`, `need_user_action`, `allow_action`, `custom1`, `custom2` | `@ok <verb>` |
| `usage <0-100>`, `source <text>` (usage gauge and its source label) | `@ok usage`, `@ok source`, or `@err usage 0-100` |
| `get` | `@status <Option>` |
| `ping` | `@pong <uptime seconds>` (a restart shows up as the uptime going down) |
| anything else | `@err unknown` |

Try it from any terminal on the port (DTR/RTS off), or from PowerShell: `. tools\claude-hooks\ai-helper-usb.ps1; Send-AiHelperUsb -Lines 'ping'`.

**Hooks.** `ai-helper-status-sync.ps1` and `ai-helper-usage-sync.ps1` send to USB first and call the HTTP webhook only when that fails, so with the C3 unplugged nothing changes. The shared code is [`tools/claude-hooks/ai-helper-usb.ps1`](tools/claude-hooks/ai-helper-usb.ps1) (installed with both hook sets). Environment variables, read by every hook run:

| Variable | Effect |
|---|---|
| `AI_HELPER_TRANSPORT` | `auto` (default): USB, HTTP only if USB failed, so **a WiFi semaphore next to a working USB one stays dark**. `usb`: USB only. `http`: HTTP only (the old behaviour). `both`: update both devices, e.g. the WiFi device and the USB one on the same desk. |
| `AI_HELPER_USB_SERIAL` | The board's USB serial number (its MAC, any separators, e.g. `34:CD:B0:D1:2E:5C`) to use one specific board when several ESP32 boards with native USB are plugged in. |
| `AI_HELPER_WEBHOOK_HOST` | Address of the WiFi semaphore for the HTTP webhook (`192.168.1.50`, `ai-semaphore.local`, `:port` if not 80); default `172.16.1.15`. `install-webhook` stores it in `~/.ai-helper/webhook` instead, see [Webhook setup](#webhook-setup-for-claude-code-and-copilot). |

Set one for every session with `setx AI_HELPER_TRANSPORT both`. The scripts read the process environment first and, when it has no value, the stored user value (`HKCU\Environment`), so agent sessions that were started before the `setx` pick it up on the next hook without a restart (an unset or unknown value means `auto`). A repeated status is skipped as `unchanged` only when the wanted transport(s) already got it: with `both` a status that reached only the USB board is still sent to the WiFi device (`hook.log`: `sent via=usb+http`, then `unchanged`). On a computer that only has the USB semaphore (no VS Code, no git needed) use the zip for its OS ([Install on another computer](#install-on-another-computer-zips)) and run `install-usb` (`install-usb.bat` on Windows; from a clone `tools/install-usb.ps1`). It installs the Claude Code and Copilot hooks, and the Codex hooks when the computer has Codex (`claude`, `copilot` or `codex` after it for a choice), sets `AI_HELPER_TRANSPORT=usb` so the hooks use the COM port only, and pings the board to show that it was found. `hook.log` shows what happened: `result=sent via=usb`, `sent via=http (usb: COM5 busy)`, `sent via=usb+http`.

**Back to Idle without Home Assistant or the web page.** Three ways, which stack: (1) *Done* returns to *Idle* by itself after **Done Auto Idle** minutes (10 on the C3, `0` = never; changed on the device's web page; the WiFi semaphore ships with `0`); (2) starting and closing a Claude Code or Copilot session sends `idle` (the `SessionStart` and `SessionEnd` hooks, to whichever semaphore `AI_HELPER_TRANSPORT` selects, so the WiFi device gets it too with `http` or `both`); (3) [`tools/set-idle.ps1`](tools/set-idle.ps1) (`set-idle.bat` / `.command` in the zip) sends it on demand and says whether it arrived, from any folder: copy it to the Desktop or pin it. Use it after interrupting Claude Code with Ctrl+C, which runs no hook and leaves the light on *Reasoning*. The hook entry has `timeout: 10`, which Claude Code honours when it exits: tested on 2.1.339, a one-line `claude -p` session logged `Stop` -> `done` and then `SessionEnd` -> `idle` (`sent via=http`) as it closed, with each run taking 1.5-2.5 s. Older Claude Code builds cut `SessionEnd` hooks off after about 1.5 s; if the light stays on after you close a session there, raise it with `setx CLAUDE_CODE_SESSIONEND_HOOKS_TIMEOUT_MS 10000`, or rely on the Done timer and `set-idle`.

**One program at a time.** Windows gives a COM port to a single process. The hooks serialise themselves with a named mutex (several can fire at once), but `esphome logs --device COMx`, a serial monitor or a flash holds the port: the hooks then fall back to HTTP (about half a second slower). Read the logs over WiFi instead: `esphome logs semaphore-usb-device.yaml --device ai-semaphore-usb.local`. Opening the port does not reset the board (the hooks keep DTR/RTS off; 40 consecutive opens were tested).

### Test an assembled USB board

Built several? The VS Code task **`AI Helper: test the USB semaphore (Reasoning, User action, Allow, Done, Idle after 1 min)`** (`tools/test-usb-semaphore.ps1`) runs one flashed ESP32-C3 through the statuses the agents use, so you see and hear what each does:

| Step | Command sent | Stays |
|---|---|---|
| Reasoning | `reasoning` | 5 s |
| User action | `need_user_action` | 5 s |
| Allow permission | `allow_action` | 5 s |
| Done | `done` | 60 s |
| Idle | `idle` | 45 s more, see below |

Plug in **one** board with a data cable, close the agents that use it and anything that holds its COM port (a serial monitor, `esphome logs --device COMx`), run the task and watch the light and listen to the buzzer (the board's own blue LED also blinks on every command). For each status the script sends the command, checks that the board acknowledges it and asks it what it now shows (`get`), then prints `PASS` or lists what failed: exit 0 = every check passed, 1 = the board answered but a check failed, 2 = no board found, port busy or no answer. What the script cannot see is the light and the buzzer; that is yours to judge (wrong colour or LED order: [the settings above](#usb-semaphore-esp32-c3)).

**Wait before unplugging.** The board keeps its status in flash (the AI Status is restored at boot) but writes changes only every 30 s (`flash_write_interval` in `ai-helper-common.yaml`), so a board unplugged right after the test could come back showing Done. Once Idle is acknowledged the script therefore waits **45 seconds** (`-FlashSeconds`, `0` skips it) with the board still powered, counts down, and says when it can be unplugged. The wait is skipped if Idle was not acknowledged. The script cannot read the flash: the wait is what makes it safe, so do not close the window or unplug before the message.

**It is isolated.** It talks to the board's serial port and to nothing else: it does not run the agent hooks, does not read or write their settings, state or log, does not use `AI_HELPER_TRANSPORT` or any other `AI_HELPER_*` variable, and sends nothing over WiFi or MQTT, so it also works on a PC that has no hooks installed. `AI_HELPER_USB_SERIAL` is ignored for the run (it would pin the test to one board): with several boards plugged in, the first one found is tested, or give the board's USB serial number (its MAC) with `-Serial 34:CD:B0:D1:2E:5C`. `-StepSeconds` (default 5), `-DoneSeconds` (default 60) and `-FlashSeconds` (default 45) change the waits. The board is **always put back on Idle** at the end, also after a failed step or Ctrl+C. One thing it does leave behind: the hooks remember the last status *they* sent, so if an agent was running meanwhile its next repeat of that status may be skipped as unchanged until the status changes, or [`set-idle`](#usb-semaphore-esp32-c3) puts both back in step.

[`tools/unix-test/usb-sequence-test.ps1`](tools/unix-test/usb-sequence-test.ps1) checks the script itself against a stand-in board (no hardware: a board that answers wrong, not at all, busy, or an error half-way, and that Idle is still sent), on Windows PowerShell 5.1 and PowerShell 7.

### macOS and Linux

The C3 works on a Mac with no driver: it appears as `/dev/cu.usbmodem*` (Linux: `/dev/ttyACM0`, your user needs the `dialout` group), and the firmware is the same. The hooks are the same PowerShell scripts as on Windows, run by **PowerShell 7** (`brew install --cask powershell`; Linux: [install guide](https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-linux)). Use the `ai-helper-mac.zip` / `ai-helper-linux.zip` ([below](#install-on-another-computer-zips)): double-click `install-usb.command` on a Mac, or `pwsh -NoProfile -File tools/install-usb.ps1` in a terminal (`claude`, `copilot` or `codex` after it for a choice; default Claude Code and Copilot, plus Codex when the computer has it). It merges the hooks into what is already there, selects the usb transport in `~/.ai-helper/transport` and pings the board; the Mac settings live in `~/.ai-helper/` (state and log in `~/.ai-helper/state/`). Not available there: the Claude usage gauge (on a Mac the token is in the Keychain). **Tested on Windows PowerShell 5.1 and PowerShell 7 on Windows. The install and the hooks also run in a Linux container (`tools/test-unix-hooks.ps1`, [below](#testing-the-macos-and-linux-install-without-a-mac): unzip as a normal user, the `pwsh` hook commands with their absolute path, the hooks under an empty environment like an agent started from Finder / the Dock, the USB transport against a fake board, the macOS `ioreg` discovery against a sample tree). Not run on a real Mac or Linux box yet: what a real `ioreg` prints, `/sys` discovery, and what opening the port does to a real ESP32-C3.** Details: [`tools/claude-hooks/README.md`](tools/claude-hooks/README.md#ai-helper-hooks) (Platforms).

**Flash and OTA.**

1. First flash over USB, once: `esphome run semaphore-usb-device.yaml --device COM5 --no-logs` (the C3's ROM bootloader is always reachable over USB, so a bad flash can be recovered the same way).
2. Join the setup AP `AP-AI-Sem-USB` (password `password`) and enter your network in the captive portal, as for every other AI Helper device. The credentials are kept in flash and survive updates.
3. Every later update over WiFi: `esphome run semaphore-usb-device.yaml --device ai-semaphore-usb.local --no-logs`. It leaves the COM port free for the hooks. ESPHome's safe mode keeps OTA reachable after a boot loop; note that a series of quick restarts (several resets within a minute while testing) counts towards it.

Build and flash from PowerShell or cmd, not Git Bash (ESPHome's ESP-IDF installer refuses to run there). The `api: reboot_timeout` is `0s` in this build: the hooks do not need Home Assistant, and the common 5 min value would reboot the device whenever Home Assistant is down.

## MQTT semaphore (agents on another machine)

The USB semaphore needs the agent and the board on one PC. For agents that run elsewhere (an AWS WorkSpace, whose client
cannot redirect a COM port; a remote dev box) there is a second setup, chosen per machine, that leaves the USB one as it is:

| Where the agents run | Setup |
|---|---|
| on the PC the board is plugged into | USB: `install-usb` (as before) |
| on another machine | MQTT: flash [`semaphore-mqtt-device.yaml`](semaphore-mqtt-device.yaml) once, run `install-mqtt` on that machine |

The board joins your WiFi and subscribes to an MQTT broker (TLS, user/password, certificate verified); the hooks publish
each status there (`AI_HELPER_TRANSPORT=mqtt`, a dependency-free MQTT client in [`ai-helper-usb.ps1`](tools/claude-hooks/ai-helper-usb.ps1),
over port 8883 or WebSocket on 8084/8884). Nothing runs in the background on the agent machine and nothing is opened inbound.
The device accepts only the fixed command set of the USB protocol. Step by step (broker, flashing, WiFi setup AP, the
install, troubleshooting): **[`mqtt/README.md`](mqtt/README.md)**. The machine that runs the agents needs one of the
[zips](#install-on-another-computer-zips): `install-mqtt.bat` on Windows, `install-mqtt.command` on a Mac, `pwsh -NoProfile -File tools/install-mqtt.ps1`
on Linux (or from a clone, `tools/install-mqtt.ps1`); `diagnose-mqtt` finds where the chain breaks.

### Install on another computer (zips)

The VS Code task **`AI Helper: build install zips (win, mac, linux)`** (`tools/make-installer-zips.ps1`) writes three packages to `ai-helper/dist/`.
Each has all three roles (`install-usb`: the board is plugged into that computer; `install-webhook`: the board is on the same network, WiFi; `install-mqtt`: the board is elsewhere), `diagnose-mqtt`, `set-idle`, `uninstall`, `install-desktop-watcher` (optional: the Claude desktop app's Chat and Projects, see [the watcher](tools/claude-desktop-watcher/README.md)), the Claude Code / Copilot / Codex hooks
and a `README.txt` for that OS. No git, VS Code or ESPHome is needed there.

| Zip | Needs | Start with |
|---|---|---|
| `ai-helper-win.zip` | Windows PowerShell 5.1 (every Windows 10/11) | double-click `install-usb.bat` / `install-webhook.bat` / `install-mqtt.bat` |
| `ai-helper-mac.zip` | PowerShell 7 (`brew install --cask powershell`) | double-click `install-usb.command` / `install-webhook.command` / `install-mqtt.command` (or `sh install-usb.command`; macOS may ask you to allow it) |
| `ai-helper-linux.zip` | PowerShell 7 | `pwsh -NoProfile -File tools/install-usb.ps1` (or `install-webhook.ps1`, `install-mqtt.ps1`) |

Which one: the board is plugged into **this** computer → `install-usb`; the board is on the **same network** (the WiFi semaphore, or the C3 reached through its WiFi) → `install-webhook`; the board is **elsewhere** (this computer is an AWS WorkSpace or a remote dev box) → `install-mqtt`.

The mac/linux zips carry Unix permissions (the scripts are executable and start with a `pwsh` shebang). Hooks you already have are kept; see [Claude Code](#claude-code).

**An old zip replaces newer hooks.** The install copies the zip's hook scripts over the installed ones, so installing from an old download or an old extracted folder puts older scripts back (on a real PC the installed hooks were newer than the folder next to them, and installing from it would have dropped the Devin handling). Use a fresh `ai-helper-<os>.zip` (the [QR sheet](#printable-qr-codes) links always give the newest one) and delete old extracted folders. To see what an install would change, run `claude-hooks\install.ps1 -Check` from the extracted folder first (`tools/claude-hooks/install.ps1 -Check` in the zip): it only lists `differs: update ...` lines and touches nothing.

**Download without building.** The GitHub workflow [`ai-helper-installers.yml`](../.github/workflows/ai-helper-installers.yml) runs after a merge to `master` that changes `ai-helper/tools/**` or `ai-helper/mqtt/README.md`: it checks the hook definitions, builds the three zips, installs the mac and linux zips in a Linux container, runs their hooks and the uninstall ([below](#testing-the-macos-and-linux-install-without-a-mac)), and only then publishes the zips and `SHA256SUMS.txt` as the assets of **one rolling release**, tag `ai-helper-latest`, which each build replaces in place. The newest zip of a platform is always at `https://github.com/YBalan/esphome/releases/download/ai-helper-latest/ai-helper-mac.zip` (`-win`, `-linux`): the link names the fixed tag, so it stays the same however many times the zips are replaced. *Actions > AI Helper installers > Run workflow* builds and checks a branch without publishing (publishing only happens from `master`); every run also keeps the zips as a workflow artifact for 30 days.

### Printable QR codes

[`qr/ai-helper-qr-sheet.pdf`](qr/ai-helper-qr-sheet.pdf) is one A4 page with four cards to print and cut out (or leave together): **Start here: README** (this guide, at the section above) and the **Windows**, **macOS** and **Linux** zip. Each card has the code, what the package needs, the file to run if your hardware is a USB device (`install-usb.bat` on Windows, `install-usb.command` on a Mac, `install-usb.ps1` on Linux) and the link in plain text, so a phone camera is enough to fetch an installer to a computer that has no clone of this repository. The same page as [`.html`](qr/ai-helper-qr-sheet.html) (print it from any browser, A4) and each code alone as an SVG (`qr/qr-readme.svg`, `qr-windows.svg`, `qr-macos.svg`, `qr-linux.svg`, for a label or a slide) are in the same folder.

The codes encode the links from [Download without building](#install-on-another-computer-zips): the fixed tag `ai-helper-latest` and the file name, not a build, so **a printed sheet keeps working after every merge** (each merge only replaces the zips under that tag). They change only if the repository, the release tag or the README section name changes.

Regenerate them then with the VS Code task **`AI Helper: regenerate QR codes (README + win/mac/linux zips)`** (`tools/make-qr-sheet.ps1`) and commit `qr/`. The owner/repository comes from the git remote `origin`, the tag from `RELEASE_TAG` in the workflow; `-Repo owner/name`, `-Tag` and `-Branch` override them. The encoder (`tools/qr-code.ps1`: byte mode, error correction M, the QR standard's mask choice) is part of the repository, so no module and no website is needed and the files are the same on Windows PowerShell 5.1 and PowerShell 7; files that did not change are not rewritten. The PDF is printed by a Chromium browser that is already installed (Edge, Chrome or Chromium, headless); without one the script says so and the `.html` is the sheet (`-NoPdf` skips the PDF on purpose, `-Pdf` forces it). The task **`AI Helper: check QR codes are up to date (no changes)`** (`make-qr-sheet.ps1 -Check`) lists the files that no longer match the settings and exits 1; it is not part of the workflow, so a fork with another `origin` is not failed by it.

### Uninstall

`uninstall` (`uninstall.bat` on Windows, `uninstall.command` on a Mac, `pwsh -NoProfile -File tools/uninstall.ps1` on Linux or from a clone; VS Code task **`AI Helper: uninstall hooks (asks first)`**) takes the hooks out of this computer again, and **removes only what the installers added**: a hook counts as ours when its command runs `ai-helper-status-sync.ps1` or `ai-helper-usage-sync.ps1`. Every other hook (on the same event, in the same group, in the same file), every other event and every other setting stays. It lists what it will do and asks `[y/N]` before it changes anything.

| Command | What it does |
|---|---|
| `uninstall` | every agent: Claude Code (Devin reads the same hooks), Copilot, Codex |
| `uninstall claude` | one agent (`claude`, `copilot`, `codex`, or a list such as `claude,copilot`) |
| `uninstall -Check` | only lists what would be removed and changes nothing; exit 3 = there is something, 0 = nothing of the AI Helper is installed (VS Code task **`AI Helper: uninstall hooks - list only (no changes)`**) |
| `uninstall -Yes` | does not ask (needed when there is no console to ask on) |
| `uninstall -KeepSettings` | removes the hooks but keeps the transport, the MQTT settings and the semaphore's address, e.g. to install again without retyping them |

Per agent it removes the copied scripts (`hooks/ai-helper/…`) and our hooks from `~/.claude/settings.json`, `~/.copilot/hooks/ai-helper.json` or `~/.codex/hooks.json`; a group, an event or a file that was emptied by this goes too (`settings.json` is deleted only when nothing else was in it; another `*.json` in `~/.copilot/hooks/`, the folder of a script of yours next to ours and Codex' `config.toml` are never touched). What it changes is first copied to `<agent folder>/backups/ai-helper-uninstall-<time>/`, so it can be put back by hand. Then the settings the agents share, **only when no other agent of ours is still installed** (uninstalling just `claude` while Copilot keeps its hooks leaves them, because those hooks use them):

- the transport setting, only when it is what the installers set (`usb` or `mqtt`; `http` or `both` when `install-webhook` wrote `~/.ai-helper/webhook`): the user variable `AI_HELPER_TRANSPORT` on Windows and `~/.ai-helper/transport`; a value you chose yourself (`http` or `both` without that file, `auto`) stays;
- `~/.ai-helper/webhook` (the WiFi semaphore's address, from `install-webhook`; with it, a transport `http` or `both` counts as set by the installers),
- `~/.ai-helper/mqtt.json` (broker address, user name and password; not backed up because of the password), the hook log and caches (`%TEMP%\ai-helper-status-hooks` on Windows, `~/.ai-helper/state` elsewhere), and `~/.ai-helper` itself when it is empty afterwards.

Never touched: `AI_HELPER_USB_SERIAL` / `AI_HELPER_MQTT_CONFIG` / `AI_HELPER_WEBHOOK_HOST` (yours), the unzipped package, the agents' own settings. If a settings file cannot be read (invalid JSON) it stops **before** changing anything (exit 1), and each file is written, read back and compared; on a difference the backup is put back. Safe to run again. Restart your agents afterwards: hooks are read when a session starts. (`install-mqtt uninstall` only switches the transport back and removes the MQTT settings; the hooks stay.)

Tested in sandbox home folders (nothing outside them is touched, and the test checks that your real files were not): VS Code task **`AI Helper: test uninstall in a sandbox (real files untouched)`** (`tools/unix-test/uninstall-test.ps1 -Tools <tools folder>`, on Windows PowerShell 5.1, PowerShell 7 and, as step 5 of the Docker test below, on Linux): foreign hooks in all three agents (also inside our group and our file) survive, `-Check` and a run without console change nothing, backups, a second run, one agent only, an unreadable `settings.json`, `-KeepSettings`.

### Testing the macOS and Linux install without a Mac

VS Code task **`AI Helper: test Unix install + hooks in Docker (macOS zip)`** (and `(Linux zip)`), or
`pwsh -NoProfile -File tools/test-unix-hooks.ps1 [-Platform mac|linux] [-Zip <file>] [-PwshImage <image>] [-Keep] [-StartDocker]`
(Windows: `powershell -NoProfile -ExecutionPolicy Bypass -File tools\test-unix-hooks.ps1`). It needs the `docker` command and a running
daemon in Linux-container mode: Docker Desktop, with the VS Code [Docker extension](https://marketplace.visualstudio.com/items?itemName=ms-azuretools.vscode-docker)
(recommended in `.vscode/extensions.json`) the image `ai-helper-unix-test` and the container appear in its panels; `-Keep` leaves the
container there for its log. It builds the zip, copies it into a PowerShell 7 / Ubuntu container (`docker cp`, nothing is bind-mounted, so a
Dev Container or a remote daemon works too) and runs eight steps, each with `ok` / `FAIL` lines; exit 0 = all passed, 1 = a check failed, 2 = Docker is not usable:

1. the install as a normal user: unzip keeps the permissions, `sh install-usb.command` (Linux: `pwsh -File tools/install-usb.ps1`) exits 0, `~/.ai-helper` is mode 700, every installed hook command starts `pwsh` by an absolute path, `install.ps1 -Check` finds the installed copies in sync, then **every installed hook command is run with an empty environment** (`env -i`, `PATH=/usr/bin:/bin`, the payload on stdin): exit 0, nothing on stdout, a line in `~/.ai-helper/state/.../hook.log`;
2. macOS port discovery: the real `ConvertFrom-AiHelperIoreg` against `ioreg` trees (other serial devices, two boards, a board picked by its serial number);
3. the hook command through `/bin/sh` with a `pwsh` path that has a space and an apostrophe: PowerShell gets `-NoProfile`, `-Command` and one argument;
4. the USB transport (`ai-helper-usb.ps1`) against a fake semaphore on a pseudo-terminal, with the macOS branch forced on: `ping`, the status lines, 40 sends in a row, `AI_HELPER_USB_SERIAL`, the board's replies and `get` coming back to the caller (what [the board test](#test-an-assembled-usb-board) reads), a vanished port;
5. the uninstall ([above](#uninstall)) in sandbox homes as that user: only our hooks go, hooks of other tools stay (also in the same files), and the files of the install in step 1 are not touched; step 1 also runs the package's own `uninstall` launcher with `-Check` (exit 3, nothing changed);
6. `install-webhook` ([above](#webhook-setup-for-claude-code-and-copilot)) against a **fake WiFi semaphore**, a small HTTP server on `127.0.0.1` that records what it is sent, in sandbox homes: it asks the semaphore first (`GET /button/webhook_idle`) and blinks it (Reasoning, Idle), writes `~/.ai-helper/webhook` and the transport, the installed status hook then POSTs to that address, the order in which the hooks find the address (default, file, environment, junk ignored), a wrong address / a web server that is not the semaphore / nothing there change nothing, no console and no `-Address` stops, and `uninstall` removes what it wrote. Also a VS Code task, **`AI Helper: test install-webhook in a sandbox (real files untouched)`**, on Windows PowerShell 5.1 and 7 too;
7. the Codex installer in a sandbox folder (`codex-test.ps1`): a second install moves no hook (others before, after or in the same group), a doubled hook of ours becomes one, `-Detect`, `-Check` and the `[codex]` log tag with a `CODEX_HOME` of another name. By hand on Windows: `ai-helper\tools\unix-test\codex-test.ps1 -Tools ai-helper\tools`;
8. [several conversations at once](#several-conversations-at-once) (`session-test.ps1`, by hand the same way): priorities, late and repeated events, hidden Codex threads, hooks running side by side, a device that is down, slow or silent.

The files are in [`tools/unix-test/`](tools/unix-test/) (`Dockerfile`, `run-all.ps1`, `as-user.ps1`, `ioreg-test.ps1`, `quoting-test.ps1`, `board-harness.ps1`, `fake-board.ps1`, `uninstall-test.ps1`, `webhook-test.ps1`, `codex-test.ps1`, `session-test.ps1`, `fixtures/ioreg-board.txt`); change the tests there and run the task again. (`usb-sequence-test.ps1` in the same folder is not part of it: it tests [the board test script](#test-an-assembled-usb-board) and is run by hand.)
It is not a replacement for a Mac: it cannot show how a real macOS lists the board or whether the real ESP32-C3 resets when the port is opened and closed (check it once, see [`tools/claude-hooks/README.md`](tools/claude-hooks/README.md#ai-helper-hooks)).

## Mouse mover module

Sweeps a servo horn back and forth on a timer to simulate mouse activity, with an LCD showing live state and physical buttons for setup.

- Configurable start/end/max angle, step size, step delay, and sweep period, each with min/max bounds enforced via the `number` entities
- `Use random.org` switch: when enabled, refreshed values (angle/step/delay/period) are pulled from random.org over HTTPS; falls back to local pseudo-random values on request failure or when offline
- LCD menu: short-press OK/Right for quick actions, long-press to toggle enable; Up/Down enter a bound-editing mode to set start/end angle live from the servo's current position
- Compile-time disable via `AI_HELPER_MOUSE_MOVER_BUILD_ENABLED=0` still allows the runtime switch to exist but forces it off

---

## Webhook setup for Claude Code and Copilot

The semaphore exposes one HTTP endpoint per status via ESPHome's built-in web server (`web_server: port: 80`, enabled in [`ai-helper-common.yaml`](ai-helper-common.yaml)). No Home Assistant is required.

```
POST http://<device-ip>/button/webhook_<status>/press
```

Replace `<device-ip>` with the semaphore's IP (find it in your router/DHCP leases, open `http://ai-semaphore.local/`, or use the ESPHome dashboard).

**Install it with `install-webhook`.** On the computer whose agents should drive the WiFi semaphore, run `install-webhook` from the [zip](#install-on-another-computer-zips) of its OS (`install-webhook.bat` on Windows, `install-webhook.command` on a Mac, `pwsh -NoProfile -File tools/install-webhook.ps1` on Linux or from a clone; VS Code task **`AI Helper: install WiFi webhook hooks (semaphore on the network)`**). It

1. asks for the semaphore's address (an IP, or a name such as `ai-semaphore.local`; `:port` if it is not 80; or `-Address 192.168.1.50` to skip the question) and **looks for the semaphore first** (`GET /button/webhook_idle` must answer): a wrong address, or a web server that is not the semaphore, stops it before anything is changed (`-NoTest` installs anyway);
2. installs the hooks of the chosen agents (by default Claude Code and Copilot, plus Codex when the computer has it; `claude`, `copilot` or `codex` after it for a choice; Devin reads the Claude hooks);
3. stores the address in `~/.ai-helper/webhook` (first line), which every hook run reads, so it also applies to agent sessions that are already open;
4. selects the `http` transport (`AI_HELPER_TRANSPORT=http` for your user on Windows, `~/.ai-helper/transport` elsewhere), or `both` with `-Transport both` when a USB semaphore sits on the same desk;
5. shows **Reasoning for 2 seconds, then Idle** on the semaphore, so you can see that the chain works.

`uninstall` removes the address and the transport setting it wrote (and only those: a transport you set yourself, without that address file, stays). **Where the hooks look for the address**, first match wins: the environment variable `AI_HELPER_WEBHOOK_HOST`, on Windows the stored user variable of the same name, the first line of `~/.ai-helper/webhook`, else `172.16.1.15` (what these scripts always used, so an existing setup keeps working). A value that is not a plain `host[:port]` (a path, `user@`, a query, a port above 65535) is ignored, because it ends up in a URL. The usage gauge ([below](#remaining-usage-gauge)) uses the same address; `ai-helper-usage-sync.ps1 -DeviceIp <address>` still overrides it.

**The same hooks serve the WiFi semaphore and the [USB one](#usb-semaphore-esp32-c3); `AI_HELPER_TRANSPORT` chooses the device on every hook run.** When it is unset (`auto`), a PC with no USB board sends everything to this webhook, while a working USB board takes the status instead; `http` means WiFi only and `both` updates both. Do not use `install-usb` ([`tools/install-usb.ps1`](tools/install-usb.ps1)) for a WiFi semaphore: it sets `usb`, so nothing is sent over HTTP; use `install-webhook`, or run `setx AI_HELPER_TRANSPORT http` (or `both`) and restart the agent sessions, and VS Code if you start them from it.

### Available webhook statuses

These endpoints exist regardless of which agent calls them:

| Endpoint | Resulting status | When to trigger it |
|---|---|---|
| `POST /button/webhook_idle/press` | `Idle` | Reset/clear, no active session |
| `POST /button/webhook_reasoning/press` | `Reasoning` | Agent starts active work: reading, planning, editing, compiling, testing, debugging |
| `POST /button/webhook_need_user_action/press` | `Need User Action` | Agent needs missing info, manual verification, flashing, physical checks, or secrets from the user |
| `POST /button/webhook_allow_action/press` | `Allow Action` | Agent needs approval for a risky/consequential action, or permission to read outside the workspace |
| `POST /button/webhook_done/press` | `Done` | Requested work is complete and the agent is about to send its final response |
| `POST /button/webhook_custom1/press` | `Custom1` | Free-form, project-defined use |
| `POST /button/webhook_custom2/press` | `Custom2` | Free-form, project-defined use |

Both agent integrations below just decide *when* to hit which of these endpoints.

### Several conversations at once

There is one light and there can be many conversations: Codex, Claude Code, Copilot and Devin, several of each. The status script ([`ai-helper-status-sync.ps1`](tools/claude-hooks/ai-helper-status-sync.ps1)) keeps one status **per conversation** (its session id, never the folder) and shows the most urgent one:

| Priority | The light shows | When |
|---|---|---|
| 1 | `Need User Action` | any conversation asks you a question |
| 2 | `Allow Action` | else, any conversation waits for an approval |
| 3 | `Reasoning` | else, any conversation is working |
| 4 | `Done` | else, any conversation has finished and you have not gone on with it |
| 5 | `Idle` | nothing of the above |

So when one of two tasks finishes, the light stays on Reasoning until the other one does; opening or closing an unrelated conversation changes nothing; and after you interrupt a turn the light shows whatever the others are doing. A late tool event of a turn that already ended (hooks run side by side) is ignored for 30 seconds. A new completion is sent again even if `Done` was the last thing the light was told, because the board's "Done Auto Idle" timer or its web page may have changed it since.

**Codex's hidden threads.** The Codex desktop app starts short conversations of its own after an answer. They get a prompt, are interrupted and never stop, which used to leave the light on Reasoning. They are not saved to disk, so their hooks carry no `transcript_path`; the script ignores every Codex event without one. That also covers `codex exec --ephemeral`: set the user variable `AI_HELPER_CODEX_EPHEMERAL=show` if you want such runs on the light.

**How long a status counts without news.** Nothing runs a hook when an agent is killed (or when Claude Code is stopped with Esc), so a working or waiting status is dropped after **60 minutes** of silence (`AI_HELPER_SESSION_MINUTES` changes that), `Done` after 4 hours. This is checked when the next hook runs; no timer of its own changes the light. Until then such a leftover hides the `Done` of other conversations: `set-idle` forgets every conversation at once.

**Light stuck on Reasoning?** Look at the end of the log (`%TEMP%\ai-helper-status-hooks\hook.log`, on macOS / Linux `~/.ai-helper/state/ai-helper-status-hooks/`; older lines are in `hook.log.1`):

```
2027-01-01T11:20:59.123 [codex] mode=classify-stop filter=None status=done result=sent via=http event=Stop session=a12bc3 turn=9f0e11 previous=reasoning device=reasoning sessions=2 ms=480 proc=1150 cwd=...
```

`status` is what this event reported, `device` what the light shows because of all conversations, `session` / `turn` the last 6 characters of the ids, `sessions` how many conversations are not idle, `ms` the time in the script and `proc` since its process started (what a hook timeout counts). The conversations themselves are in `ai-helper-sessions.txt` next to the log (one line each: agent and session, status, turn, last ended turn, two times, tab separated). No prompt or answer is written to either file.

Limits: Claude Code runs no hook on Esc, so that conversation counts as working (or as waiting for your approval) until its next prompt, its end or the 60 minutes; an agent that sends no session id (an older Copilot or Devin) shares one slot per agent, as before; each agent gets the new behaviour only once its installer has been run again.

### Remaining-usage gauge

Besides the status semaphore, the device exposes a **`Usage Remaining`** percentage (0-100 %) number entity. Agents push it over the same web-server REST API, addressing the entity by its URL-encoded name:

```
POST http://<device-ip>/number/AI%20Helper%20Usage%20Remaining/set?value=<0-100>
```

It's a `number` (not a `sensor`) because ESPHome's web server can only *set* controllable entities over HTTP — `sensor` entities are read-only — but it still displays as a percentage readout in the Home Assistant UI and on the device's own web page.

Alongside it, a **`Usage Source`** text entity records which tool is currently driving the gauge. Agents should update **both** `Usage Source` and `Usage Remaining` at the **start of reasoning** and again at **done**:

```
POST http://<device-ip>/text/AI%20Helper%20Usage%20Source/set?value=Claude%20Code
```

- **Claude Code** reports the real **plan usage** automatically via `ai-helper-usage-sync.ps1` (user level, `~/.claude/hooks/ai-helper/`, see [Claude Code](#claude-code)), updating **both** `Usage Remaining` and `Usage Source` at the **start of reasoning** (`UserPromptSubmit`) and again at **`Stop`**. The live "N% used, resets in ..." figure is not exposed to hooks, persisted to disk, or available via any CLI — it lives only in Anthropic's `anthropic-ratelimit-unified-*` response headers. So the hook reproduces what the Claude Code UI does: it makes one minimal authenticated request using the OAuth token in `~/.claude/.credentials.json`, reads `anthropic-ratelimit-unified-5h-utilization`, and posts `100 * (1 - utilization)` (plus the source tag). `-Window 5h` (default) mirrors the UI's "Current session" bar; `-Window 7d` is the weekly window. `-Mode source` is a lightweight variant that skips the API ping and only tags the source (not wired to any hook at the moment). Use `-Override <percent>` to post a fixed value instead. On any failure (offline, expired token) the gauge keeps its previous value rather than showing a wrong one.

  > Note: this uses your stored Claude credentials to make one tiny extra request per turn, and relies on undocumented rate-limit headers that Anthropic could change.

- **OpenAI Codex** reports what is left of its 5-hour window, tagged `Codex`, on `UserPromptSubmit` and `Stop`. It needs no request: Codex writes its limits into the conversation's transcript, which the status hook reads ([details](tools/codex-hooks/README.md#usage-gauge)). There is one gauge, so it shows whichever of Claude Code and Codex reported last.
- **GitHub Copilot** has its own separate quota (not Claude's) with no equivalent hook-accessible usage feed, so there is **no automatic gauge for it**. `.github/copilot-instructions.md` used to tell Copilot to post a best-effort estimate tagged `Usage Source = GitHub Copilot`; those instructions were removed (`c36fc19`), so today it can only be set by hand with the REST calls above (see [GitHub Copilot](#github-copilot)).

### Claude Code

Claude Code hooks are **user level** since 2026-11-16: they are defined in `~/.claude/settings.json` and the scripts live in `~/.claude/hooks/ai-helper/` (with their own README: event mapping, payload filters, rules for editing the commands). Every repo and the desktop app's Code tab use that one copy, so this repo no longer has a `.claude/settings.json` or `.github/hooks/` for them. Do not add them back: user and project hooks both run, so each event would fire twice. The scripts translate hook events into webhook calls.

**This repo is the source of truth: [`tools/claude-hooks/`](tools/claude-hooks/)** holds the scripts, the hook definition (`settings-hooks.json`) and an installer. After a Windows reinstall or on a new PC, clone the repo and run:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\tools\claude-hooks\install.ps1
```

In VS Code the same thing is a task: **Terminal → Run Task… → `AI Helper: install Claude hooks`** (and `AI Helper: check Claude hooks (no changes)` for the read-only check), defined in [`.vscode/tasks.json`](../.vscode/tasks.json). The installer copies the scripts to `~/.claude/hooks/ai-helper/` and **merges** the hooks into `~/.claude/settings.json`: your own hooks (also on the same events, with their matchers) and settings are kept and ours are added after them, and only hooks that run `ai-helper-status-sync.ps1` / `ai-helper-usage-sync.ps1` are replaced, whatever folder an older copy points to, so nothing is doubled; the Copilot installer writes its own `~/.copilot/hooks/ai-helper.json` and leaves your other hook files alone (previous files go to `~/.claude/backups/ai-helper-install-<time>/`). It is safe to run again; `install.ps1 -Check` only reports differences (exit code 1 = not in sync). To change a hook, edit the files in `tools/claude-hooks/`, run `install.ps1`, and restart the Claude session.

1. Confirm the semaphore IP in [`tools/claude-hooks/ai-helper-status-sync.ps1`](tools/claude-hooks/ai-helper-status-sync.ps1) (`$uri` line) and [`tools/claude-hooks/ai-helper-usage-sync.ps1`](tools/claude-hooks/ai-helper-usage-sync.ps1) (`$DeviceIp`) matches your device, then run `install.ps1`.
2. The user-level settings wire the events like this:

   | Claude Code hook | `-Mode` | Resulting status |
   |---|---|---|
   | `UserPromptSubmit`, `PostToolUse` | `reasoning` | `Reasoning` |
   | `PreToolUse` (matcher: `AskUserQuestion\|ExitPlanMode\|ask_user\|exit_plan_mode`) | `need_user_action` | `Need User Action` |
   | `Notification` (matcher: `permission_prompt`) | `allow_action` | `Allow Action` |
   | `Notification` (matcher: `elicitation_dialog`) | `need_user_action` | `Need User Action` |
   | `Stop` | `classify-stop` | inferred from the final assistant message (see below) |
   | `SessionStart` (matcher `startup\|resume\|clear`) | `idle` | this session is `Idle` (the light too, unless [another conversation](#several-conversations-at-once) is working, waiting or done) |
   | `SessionEnd` | `idle` | `Idle` (the session was closed or cleared) |

3. `classify-stop` mode reads the hook JSON payload from stdin, extracts the last assistant message, and looks at the sentences of its closing paragraph: a question or request for permission or a go-ahead → `Allow Action`, a request for a step the user has to do → `Need User Action`, otherwise → `Done`. A statement that only mentions those words does not count (details in [tools/claude-hooks/README.md](tools/claude-hooks/README.md)).
4. The script is defensive by design — any HTTP failure is swallowed and it always exits 0, so a semaphore outage never blocks an agent turn. Each run appends one line to `%TEMP%\ai-helper-status-hooks\hook.log`. The hook commands have a few hard rules (single-quoted `-Command`, no `PermissionRequest`, `; exit 0`); see [`tools/claude-hooks/README.md`](tools/claude-hooks/README.md) before editing them.

In addition to the status wiring above, the user-level settings also run `ai-helper-usage-sync.ps1` on two events (see [Remaining-usage gauge](#remaining-usage-gauge)):

| Claude Code hook | Args | Effect |
|---|---|---|
| `UserPromptSubmit` | *(default)* | Query rate-limit headers → post `Usage Remaining` % **and** tag `Usage Source = Claude Code` |
| `Stop` | *(default)* | Same full update again with the end-of-turn figure |

### GitHub Copilot

Copilot (CLI and the desktop app) gets the same status light through its own **user-level** hooks: Copilot loads every `*.json` from `~/.copilot/hooks/` (or `$COPILOT_HOME/hooks/`), so [`tools/copilot-hooks/ai-helper.json`](tools/copilot-hooks/ai-helper.json) is installed there and runs in every repo. It calls the **same** `ai-helper-status-sync.ps1` (the installer copies it from `tools/claude-hooks/` to `~/.copilot/hooks/ai-helper/`), so one script serves both agents. It is a separate pipeline from the Claude hooks — Copilot does not read `~/.claude/settings.json` and Claude does not read `~/.copilot/hooks/` — so nothing fires twice. Install it with:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\tools\copilot-hooks\install.ps1
```

or the VS Code task **`AI Helper: install Copilot hooks`** (plus `AI Helper: check Copilot hooks (no changes)` for the read-only check), then restart the Copilot session. Event mapping and the deliberate differences from the Claude wiring (no `PreToolUse` hook, `Stop` lands on `Done`, no usage sync) are documented in [`tools/copilot-hooks/README.md`](tools/copilot-hooks/README.md). After a Copilot session the shared `%TEMP%\ai-helper-status-hooks\hook.log` shows the runs as `[copilot]` lines.

There is no other Copilot integration: [`.github/copilot-instructions.md`](../.github/copilot-instructions.md) is empty (the manual `curl.exe` status/usage protocol was removed as outdated in `c36fc19`). The webhooks can still be pressed by hand:

```cmd
curl.exe -s -o NUL -X POST -d "" "http://172.16.1.15/button/webhook_reasoning/press"
curl.exe -s -o NUL -X POST -d "" "http://172.16.1.15/button/webhook_need_user_action/press"
curl.exe -s -o NUL -X POST -d "" "http://172.16.1.15/button/webhook_allow_action/press"
curl.exe -s -o NUL -X POST -d "" "http://172.16.1.15/button/webhook_done/press"
curl.exe -s -o NUL -X POST -d "" "http://172.16.1.15/button/webhook_idle/press"
```

The user-level `ai-helper-usage-sync.ps1` reports the **Claude** plan, so it deliberately does nothing in a Copilot session (it exits unless `CLAUDE_PROJECT_DIR`/`CLAUDECODE` is set, or `-Override` is given). Nothing sets the gauge for Copilot automatically.

To point the integration at your own device, run `install-webhook` ([above](#webhook-setup-for-claude-code-and-copilot)), or put the address in `~/.ai-helper/webhook` (or in `AI_HELPER_WEBHOOK_HOST`) by hand; the scripts no longer have an address of your device in them, so there is nothing to edit and re-install.

### OpenAI Codex

The Codex desktop app and the Codex CLI run lifecycle hooks from `~/.codex/hooks.json` (or `$CODEX_HOME`), in the same JSON shape as Claude's. [`tools/codex-hooks/`](tools/codex-hooks/) installs them **user-level**. **Installing does not need the Codex CLI.**

Quick start with the desktop app:

1. Run the installer for your semaphore (`install-usb`, `install-webhook` or `install-mqtt`, [zips](#install-on-another-computer-zips)). It includes Codex when this computer has it (`CODEX_HOME` set, `~/.codex`, `codex` on the PATH, or the Microsoft Store app).
2. Quit Codex completely and start it again.
3. Trust the AI Helper hooks: **Settings > Hooks** or **Review hooks** in the composer; in the CLI, `/hooks`. Codex skips hooks it has not been told to trust, and a changed hook must be trusted again.
4. Send a message: the light shows Reasoning, then Done.

Only the Codex hooks, from a clone:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ai-helper\tools\codex-hooks\install.ps1
```

or the VS Code tasks **`AI Helper: install Codex hooks`** / **`AI Helper: check Codex hooks (no changes)`**. The installer **merges** into an existing `hooks.json` (your own hooks stay; older copies of ours are replaced where they are, because Codex files its trust by position), copies the shared status script to `~/.codex/hooks/ai-helper/` and backs up what it changes. `install.ps1 -Check` also shows which hooks have a trust record and the last Codex run in the hook log.

The mapping is the Claude one, plus `Interrupt` -> `Idle`, which fixes the light left on *Reasoning* after you interrupt a turn: `SessionStart` -> idle, `UserPromptSubmit`/`PostToolUse` -> reasoning, `PermissionRequest` -> allow action, `Stop` -> classify (the payload has `last_assistant_message`), `SessionEnd` -> idle. **Tried on Windows with the Microsoft Store desktop app:** idle, reasoning and done reached the WiFi semaphore (hooks trusted with the CLI's `/hooks`); an approval, `Interrupt`, `SessionEnd`, review in the app's settings, macOS and Linux have not been seen yet. Details, diagnostics and troubleshooting: [`tools/codex-hooks/README.md`](tools/codex-hooks/README.md). Plain ChatGPT chat has no hook or status API, so it cannot drive the light.

### Devin

**Tested live on a real Windows PC with a USB semaphore** (Devin CLI / Desktop; every status went out `via=usb` in `hook.log`): `SessionStart` -> idle, `UserPromptSubmit` and `PostToolUse` -> reasoning, `PermissionRequest` -> allow_action, and a question (`ask_user_question`) -> need_user_action (the light was seen to change). A 49-case dry run of every mode, payload filter and `Stop` classifier branch (garbage input, `request_scope` / `add_workspace_directory` -> allow_action, a background task -> reasoning, an endless task -> done, a keyword in the middle of a paragraph) passed, each with nothing on stdout and exit 0. Not observed in that session: `Stop` -> done and `SessionEnd` -> idle (the session was still open); Codex was not installed there.

Devin's CLI and Desktop read `~/.claude/settings.json` by default (`read_config_from.claude`, per [Devin's docs](https://docs.devin.ai/cli/extensibility/hooks/lifecycle-hooks)), so after `tools\claude-hooks\install.ps1` (or `install-usb`) the [Claude Code hooks](#claude-code) fire in Devin sessions with the commands as installed: no `.devin` config, no extra trust step, and on purpose none of ours in `%APPDATA%\devin\config.json`, which would run every hook twice. `SessionStart`, `UserPromptSubmit`, `PostToolUse`, `Stop` and `SessionEnd` match one to one, a Devin question (`ask_user_question`) is treated like Claude's `AskUserQuestion`, `request_scope` / `add_workspace_directory` (tools that wait for an approval) give allow_action, and the log lines are tagged `[devin]` (Devin sets `DEVIN_PROJECT_DIR`). Devin has no `Notification` event; its own **`PermissionRequest`** event lights the approval prompts instead: the template puts that entry in `~/.claude/settings.json`, and the script acts on it only when `DEVIN_PROJECT_DIR` is set, so Claude Code and the others ignore it. The usage gauge is not touched under Devin (only a manual `-Override`, which stays until the next Claude Code prompt).

**What that entry costs Claude Code.** Claude Code starts the `PermissionRequest` entry as well (the script exits at once, `result=ignored` in `hook.log`). If Claude Code waits for it before it shows a permission dialog, the dialog is delayed by one hook run: measured on a slow PC, 0.9 s with PowerShell 7 and 3.4 s with Windows PowerShell 5.1 (of which bare PowerShell start is 0.5 s and 1.1 s). A computer whose `~/.claude/settings.json` was installed before the `PermissionRequest` entry was added does not have it: `tools\claude-hooks\install.ps1 -Check` shows `differs: update settings.json (hooks block)`, and running the install adds it.

**Devin cloud sessions** run on Devin's servers: hooks there cannot reach this PC's USB port or the LAN device, so they cannot drive the light.
---

## Build / Flash

```cmd
cd d:\esphome\ai-helper
esphome run ai-helper-device.yaml
```

Or flash a single module only:

```cmd
esphome run semaphore-webhook-device.yaml
esphome run mouse-mover-device.yaml
```

Config-only validation:

```cmd
esphome config ai-helper-device.yaml
```

## Required secrets

**WiFi needs none:** the network is entered on the device's own setup page, see [Connect to WiFi](#connect-to-wifi), and the USB-only, WiFi-webhook, combined and mouse-mover builds need no `secrets.yaml` at all.

Only the remote semaphore build (`semaphore-mqtt-device.yaml`) reads a `secrets.yaml` in this folder (not committed): the MQTT broker settings and an `ota_password`. See [`secrets.example.yaml`](secrets.example.yaml); `tools/flash-mqtt.ps1` writes them.

---

## Crash diagnostics

The combined `ai-helper-device.yaml` build reports why it reset through Home Assistant, so no serial cable is needed. The standalone builds do not include this.

- `Reset Reason`: why the last reset happened (`exception/panic`, `task watchdog`, ...).
- `Heap *`, `Loop Stack Free`, `Loop Max Time`, `Uptime`: put them in one history graph to tell leaks, stack overflow and loop stalls apart.
- `Last Watchdog`: the ESPHome component the main loop was in when the task watchdog fired. A `task watchdog` reset is not always a normal one: if the watchdog interrupt itself never ran, IDF's second stage resets the chip and nothing is written. The text then says which case it was:
  - `<component> (uptime Ns)`: the usual case, taken by the watchdog interrupt.
  - `<component> (stalled Ns at uptime Ms, no watchdog interrupt)`: the interrupt never ran, but a once-a-second sampler had seen the main loop silent for 10 s or more. The component and the two backtrace sensors come from the sampler.
  - `unknown (no record; loop ran until uptime Ns, system until uptime Ms)`: no stall was seen. About equal numbers mean everything stopped at once (power, flash or CPU), not a blocked loop. Look at the supply and the cable first.
  - `unknown (no record)`: the previous firmware had no sampler.
- `Last Watchdog Backtrace` / `Last Watchdog Net Tasks`: the saved call stack of `loopTask`, and of the lwIP (`tiT`), `wifi` and web server (`httpd`) tasks.
- `Last Panic` / `Last Panic Backtrace`: reason, crashed core, PC, fault address, the id of the running ELF and the call stack.

Every build copies its ELF to `elf-archive/` (git-ignored, newest 20 kept). To decode a crash, run this from the `ai-helper` folder with the text of the sensors; the matching ELF is picked by its `elf=` id:

```cmd
python tools\decode_panic.py "<Last Panic text> <Last Panic Backtrace text>"
```

To check the capture, press one of the `Test Panic` / `Test Watchdog` buttons (disabled by default in Home Assistant, but also reachable from the device's web page). The device crashes, reboots and fills in the matching sensors. `Test Watchdog (block loop)` goes through the watchdog interrupt; `Test Watchdog (sampler only)` blocks the loop for 15 s and restarts as a watchdog reset without the interrupt, so `Last Watchdog` must say `stalled 15s ... no watchdog interrupt` and the backtrace must show `delay` from that button.

If no Home Assistant (API client) connects for 5 minutes the device reboots. To run it without Home Assistant, set `api: reboot_timeout: 0s` in [`ai-helper-common.yaml`](ai-helper-common.yaml).

---

## Photos

> **Strip the GPS location before you commit a photo.** A phone photo carries the position where it was taken, and this repository is public. Run the VS Code task **AI Helper: strip GPS location from photos and videos** (or `tools/strip-photo-gps.ps1`), then `git add` the changed files; **AI Helper: check photos and videos for a GPS location** only lists what is still tagged. The picture is not re-encoded — pixels, size and orientation stay as they were. Removing it from a file does not remove it from older commits that already hold the tagged version.

**USB semaphore (ESP32-C3), December 2026**

![USB semaphore enclosures being assembled](photo/IMG_20261215_180011.jpg)

*Three USB semaphores being assembled: the ESP32-C3 boards and buzzers in the printed boxes (USB-C at either end, see [Hardware](#hardware)), the three-window lids next to them, the holders at the top and the calipers used to check the fits.*

![Close-up of two open USB semaphore boxes](photo/IMG_20261215_180020.jpg)

*Close-up of two boxes: an ESP32-C3 SuperMini (a black and a white board variant) at the USB-C end, the buzzer in its ring at the other end, and the bar the 3-LED strip lies on.*

![Two semaphores on top of a monitor](photo/IMG_20261212_111601.jpg)

*Two semaphores on top of the monitor, each lit in a different status colour while an agent works in VS Code.*

![The desk with the semaphores and the mouse mover](photo/laptop_screen_blurred.jpg)

*The whole desk: the semaphores above the monitor and the mouse mover on the desk below it. The laptop screen is blurred.*

**Assembled devices**

![Assembled device](photo/IMG_20260701_184322.jpg)

![Assembled device](photo/IMG_20260701_184308.jpg)

![Assembled device](photo/IMG_20260701_184259.jpg)

![Assembled device](photo/IMG_20260701_184258.jpg)

![Assembled device](photo/IMG_20260701_184256.jpg)

![Assembled device](photo/IMG_20260701_184252.jpg)

![Assembled device](photo/IMG_20240731_201313.jpg)

![Assembled device](photo/IMG_20240731_201309.jpg)

![Assembled device](photo/IMG_20240731_201218.jpg)

Mouse mover in action: [`VID_20240801_203023.mp4`](photo/VID_20240801_203023.mp4), [`VID_20240801_203426.mp4`](photo/VID_20240801_203426.mp4)
