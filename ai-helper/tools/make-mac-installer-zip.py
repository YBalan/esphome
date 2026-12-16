#!/usr/bin/env python3
"""Builds the zip that installs the AI Helper hooks on a Mac that uses the USB semaphore (ESP32-C3):
ai-helper/dist/ai-helper-usb-mac.zip. VS Code task: "AI Helper: zip Mac USB installer".

  python ai-helper/tools/make-mac-installer-zip.py [out.zip]

The zip has one folder, ai-helper-usb-mac/, with install.command, install.py, ai-helper-hook.py (all from
../mac-hooks) and a README.txt. Python rather than PowerShell: the entries need Unix permissions (so that
install.command can be double-clicked) and LF line endings, whatever git checked out on this PC.
"""
import os
import sys
import time
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))  # .../ai-helper
TOP = "ai-helper-usb-mac/"
FILES = (("install.command", 0o755), ("install.py", 0o644), ("ai-helper-hook.py", 0o644))

README = """AI Helper - install on a Mac for the USB semaphore (ESP32-C3)
Built %(built)s

The light shows what your coding agent is doing: rainbow = working, green and one beep = finished,
red = it waits for you (a question or an approval).

INSTALL

1. Unzip (double-click the zip).
2. Plug the semaphore into a USB port with a data cable. No driver is needed. If macOS asks to allow the
   accessory to connect, click Allow.
3. Open Terminal, type  bash  and a space, drag install.command from the folder into the window, press Return.
   (Double-clicking install.command also works, but macOS may block a downloaded file; then allow it in
   System Settings > Privacy & Security.)
4. If it says Python 3 is needed, run  xcode-select --install  , wait for it to finish, then repeat step 3.
5. Restart Claude Code and Copilot.

It installs the Claude Code and GitHub Copilot hooks for your user. To choose, add names to the command
(claude, copilot, codex). All three:  bash install.command claude copilot codex
OpenAI Codex is not in the default; after installing it, run /hooks in Codex and trust the AI Helper hooks.
There are no separate folders per agent: install.py holds the hooks for all three. Hooks you already have are
kept; what the installer changes is first copied to ~/.ai-helper/backups. The unzipped folder can be deleted
afterwards.

SETTING THE LIGHT TO IDLE

- Finished (green) goes back to Idle by itself after 10 minutes (the "Done Auto Idle" setting on the device's
  web page, 0 = never).
- Starting and closing a Claude Code or Copilot session sets Idle.
- To set it right now (for example after you interrupted Claude Code with Ctrl+C, which leaves the light on
  "working"):  bash ~/.ai-helper/set-idle.command

IF THE LIGHT DOES NOT REACT

- Is the board there?     ls /dev/cu.usbmodem*
- Does it answer?         python3 ~/.ai-helper/ai-helper-hook.py --ping
  (run it twice: the "up ... s" number must grow; if it starts from zero each time, the board is being reset)
- What did the hooks do?  tail -20 ~/.ai-helper/hook.log
- A serial monitor or "esphome logs" reading the same port can swallow the board's answers: close it.

SETTINGS AND REMOVAL

~/.ai-helper/config holds AI_HELPER_TRANSPORT=usb. With a WiFi semaphore too, change it to  both  and add
AI_HELPER_HOST=<its IP address>.
To remove: delete ~/.copilot/hooks/ai-helper.json, delete the entries that mention ai-helper-hook.py from
~/.claude/settings.json (and ~/.codex/hooks.json), then delete the folder ~/.ai-helper.
"""


def add(archive, name, data, mode):
    info = zipfile.ZipInfo(TOP + name, time.localtime()[:6])
    info.create_system = 3  # Unix: without it macOS ignores the permissions
    info.external_attr = (0o100000 | mode) << 16
    info.compress_type = zipfile.ZIP_DEFLATED
    archive.writestr(info, data)


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "dist", "ai-helper-usb-mac.zip")
    contents = []
    for name, mode in FILES:
        with open(os.path.join(ROOT, "mac-hooks", name), "rb") as source:
            contents.append((name, source.read().replace(b"\r\n", b"\n"), mode))
    contents.append(("README.txt", (README % {"built": time.strftime("%Y-%m-%d %H:%M")}).encode("utf-8"), 0o644))

    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    with zipfile.ZipFile(out, "w") as archive:
        for name, data, mode in contents:
            add(archive, name, data, mode)

    with zipfile.ZipFile(out) as archive:  # read it back
        if archive.testzip() is not None or len(archive.namelist()) != len(contents):
            raise SystemExit("The zip did not read back correctly: " + out)
        for info in archive.infolist():
            print("  %s  %o" % (info.filename, info.external_attr >> 16 & 0o777))
    print("\nWrote %s (%.1f KB, %d files)" % (out, os.path.getsize(out) / 1024, len(contents)))
    print("Copy it to the Mac, unzip it, and in Terminal run:  bash install.command")


if __name__ == "__main__":
    main()
