# Semaphore for agents on another machine (AWS WorkSpace, remote box)

The USB semaphore works only when the coding agent runs on the PC the board is plugged into. If your agents run
somewhere else (for example an AWS WorkSpace, which cannot see USB devices), use this setup instead:

```
agents on the WorkSpace --publish--> MQTT broker (free, in the cloud) <--subscribe-- semaphore (on your desk, WiFi)
```

The board connects to your WiFi by itself; no PC has to be switched on next to it (a USB charger is enough). Nothing runs
in the background on the WorkSpace. If your agents run on the same PC as the board, you do not need this: use
`install-usb-only.bat`.

**You need:** the ESP32-C3 semaphore and a USB data cable, WiFi at the board's place (2.4 GHz, with a password), a PC
with **Python 3.12 or newer** for the one-time flashing (check: open PowerShell and run `python --version`; if it is missing or older run
`winget install Python.Python.3.13`, then open a new PowerShell window), and the `ai-helper` folder of this repository
(on GitHub: *Code > Download ZIP*, then extract it).

The agent machine (step 4) can also be a Mac or Linux box: use `./install-remote.sh` there instead of `install-remote.bat` (PowerShell 7 needed once: macOS `brew install powershell`).

Five steps, about 30 minutes the first time (most of it is the first firmware build).

---

## Step 1 - Create the free broker and two users

1. Go to <https://www.emqx.com/en/cloud>, press *Start Free* and create a **Serverless** deployment.
2. Open the deployment. Write down its **connection address**. It looks like `<id>.<region>.emqxsl.com`; the middle part differs between
   deployments, so **copy it exactly** from the EMQX page (do not retype it from an example).
   Check that it offers a TLS connection on port **8883**.
3. Open *Access Control > Authentication* and add two users (choose your own passwords, write them down):

   | User name | Used by |
   |---|---|
   | `semaphore` | the board (step 2) |
   | `hooks` | the agents on the WorkSpace (step 4) |

That is all for the broker. (Optional hardening is at the end of this page.)

## Step 2 - Flash the semaphore

1. Plug the semaphore into this PC with the USB cable.
2. Open the `ai-helper` folder in File Explorer and **double-click `flash-remote.bat`**.
3. Answer its three questions: the connection address from step 1, the user name `semaphore` and its password.
4. Wait. The first build downloads the tools and takes 10-20 minutes; the window says when it is done. It installs
   ESPHome by itself, you do not need to install anything else. If it says the port is busy, close programs that use the
   semaphore's COM port and run it again.
5. At the end the window shows **the topic base** (`ai-helper/...`, a random secret) and copies it to the clipboard.
   Keep it: step 4 asks for it. It is also in `secrets.yaml` next to the script.

> You do **not** need the "ESPHome Device Builder" app and the `esphome` command. Everything is done by
> `flash-remote.bat`.

## Step 3 - Connect the semaphore to your WiFi

The board needs WiFi with internet access to reach the broker. It does not know your WiFi yet, so tell it once (the
setting is stored in the board and survives later updates). Skip this step only if the board already joined your WiFi
before; then open `http://ai-semaphore-usb.local/` from a device on that WiFi, and if the page opens you are done.

1. Power the board (USB cable to the PC or to a charger). Wait about a minute: a board that knows no WiFi opens its own.
2. On your **phone** (or laptop) open the WiFi list and join the network **`AP-AI-Sem-USB`**, password **`password`**.
   Your phone may warn that this network has no internet: stay connected.
3. A sign-in page opens by itself. If it does not, open a browser and go to `http://192.168.4.1`.
4. Pick **your own WiFi** from the list (it must be 2.4 GHz; the board cannot use 5 GHz-only networks), type its
   password and press save/connect.
5. The board restarts and joins your WiFi; `AP-AI-Sem-USB` disappears from the list. Reconnect your phone to your normal
   WiFi. To check, open `http://ai-semaphore-usb.local/` from a device on the same WiFi: the semaphore's page opens.

Wrong WiFi password or you want another network later: press *WiFi Forget* on that page, or hold the board unplugged
for a moment and plug it in away from the old WiFi; after about a minute `AP-AI-Sem-USB` appears again.

## Step 4 - Install on the WorkSpace

1. On the PC from step 2, make the package. Open PowerShell **in the `ai-helper` folder** (File Explorer: right-click an
   empty spot in the folder > *Open in Terminal*) and run:

   ```powershell
   powershell -ExecutionPolicy Bypass -File tools\make-usb-installer-zip.ps1 -Remote
   ```

   It writes `dist\ai-helper-remote.zip`.
2. Copy that zip to the WorkSpace (any way you move files there) and extract it.
3. **Double-click `install-remote.bat`** on the WorkSpace and answer:
   - broker address: the same as in step 1
   - user name `hooks` and its password
   - topic base: from step 2 (paste it)
4. It installs the hooks for Claude Code and GitHub Copilot, then makes a test: **the semaphore shows Reasoning for
   3 seconds, then Idle**. (`install-remote.bat claude` installs only Claude Code.)
5. Restart Claude Code (and Copilot) on the WorkSpace, they read hooks at start.

## Step 5 - Check

Give Claude Code on the WorkSpace any task. The light goes to Reasoning, and to Done when it stops.

---

## If something does not work

| What you see | What to do |
|---|---|
| `esphome` is not recognized | You do not need it: use `flash-remote.bat`. (The "ESPHome Device Builder" app does not add that command. To run ESPHome by hand: `python -m pip install esphome`, then `python -m esphome ...`.) |
| `flash-remote.bat`: "Python is not installed" or "Python 3.12 or newer is needed" | Run `winget install Python.Python.3.13` and open a new window. |
| `flash-remote.bat`: "No ESP32-C3 board found" | Plug the board in with a data cable (some cables only charge). |
| Step 4 test says `connect ... timed out` | The WorkSpace blocks the broker's port. The installer already tries the WebSocket ports 8084 (EMQX) and 8884 too. Check yourself: `Test-NetConnection <broker address> -Port 8883`. If both are blocked, ask your IT to allow the broker address. |
| `bad user name or password` / `not authorized` | Wrong `hooks` user or password in step 4. Run `install-remote.bat` again. |
| Step 4 prints `the semaphore is OFFLINE` or `could not confirm` | The board is not connected to the broker under this topic base: no WiFi (step 3), or `flash-remote.bat` got a wrong broker address (it now checks the login before flashing), or a different topic base. |
| Test says published but the light stays dark | The board: is it on WiFi (step 3; its page `http://ai-semaphore-usb.local/` opens)? Is the topic base exactly the one from step 2? Run `flash-remote.bat` again and keep the saved values. |
| Nothing happens in a Claude Code session | The session was open before the install: restart it. The log is `%TEMP%\ai-helper-status-hooks\hook.log` on the WorkSpace (`sent via=mqtt` is good). |

The installers check the login and whether the semaphore is online, and say so; "published" alone only means the broker accepted the message.

To go back to the default: `install-remote.bat uninstall` on the WorkSpace.

## How it behaves

- Each status change is one short message. A hook that cannot reach the broker gives up after about 4 seconds and never
  blocks the agent.
- The broker keeps the last state, so after a reboot or a WiFi drop the board shows it again. As with USB, an interrupted
  agent (Ctrl+C runs no hook) leaves the light on Reasoning: *Done* goes back to Idle by the board's timer, and
  `set-idle.bat` sets Idle at once.
- Several machines can publish to the same board; the light shows the latest status.
- The board still works over USB and on its web page, and keeps Home Assistant support.

## Security, short

- Connections use TLS and the broker needs a login; the topic base is a long random secret on top of that.
- The board subscribes to exactly three topics (`BASE/status`, `BASE/usage`, `BASE/source`) and accepts only the fixed
  commands (status words, `usage 0-100`, `source <text>`); anything else is dropped. It has no other command topics (no
  restart or settings topics: the MQTT topic prefix is empty on purpose), so a stolen password can at worst change the light.
- Firmware updates over WiFi need a password (`ota_password`, generated by `flash-remote.bat` into `secrets.yaml`), because the
  board keeps the broker password in flash. A board flashed before that setting existed takes it with its next USB flash.
- A status chosen on the board itself (its web page, Home Assistant, the USB port) is published back to `BASE/status`, so
  the retained value on the broker stays in step with the light.
- The `hooks` password is stored on the WorkSpace in `%USERPROFILE%\.ai-helper\mqtt.json`, encrypted for that Windows
  user. The `semaphore` password is in `secrets.yaml` on the PC you flashed from; that file is git-ignored, do not share it.
- Nothing is installed as a service and nothing listens on the WorkSpace.

## Optional: restrict each user to its own topics

After step 2 you know the topic base. In EMQX *Access Control > Authorization* add rules, with your base instead of `BASE`:
`semaphore` may **subscribe** to `BASE/#` and **publish** to `BASE/device/#` and `BASE/status` (the status chosen on the board itself); `hooks` may **publish** to `BASE/status`,
`BASE/usage` and `BASE/source`; everything else denied. Then a leaked `hooks` password cannot read anything.

## If the free tier ever disappears

Nothing here is tied to one vendor (HiveMQ Cloud Serverless is being withdrawn). Any MQTT broker with TLS on 8883 and
user name/password works: create the two users there and run `flash-remote.bat` and `install-remote.bat` again with the
new address. A small self-run Mosquitto is the fallback.
