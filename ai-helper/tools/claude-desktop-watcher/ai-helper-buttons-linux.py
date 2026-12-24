#!/usr/bin/env python3
# Button names of the Claude desktop window on Linux (AT-SPI), for ai-helper-desktop-watch.ps1: one line per poll,
# names separated by tabs, or "!noapp" / "!unreadable". Only button names are read.
# Needs python3-gi and gir1.2-atspi-2.0, and Claude started with --force-renderer-accessibility.
import sys
import time

import gi

gi.require_version("Atspi", "2.0")
from gi.repository import Atspi  # noqa: E402

BUTTONS = {Atspi.Role.PUSH_BUTTON, Atspi.Role.TOGGLE_BUTTON}
poll = (int(sys.argv[1]) if len(sys.argv) > 1 else 700) / 1000.0
apps = tuple(a.lower() for a in sys.argv[2:]) or ("claude", "claude-desktop")


def walk(node, names, depth=0):
    if node is None or depth > 80 or len(names) > 2000:
        return
    try:
        if node.get_role() in BUTTONS:
            name = " ".join((node.get_name() or "").split())
            if name:
                names.append(name)
        for i in range(node.get_child_count()):
            walk(node.get_child_at_index(i), names, depth + 1)
    except Exception:  # the element went away while it was being read
        pass


def read():
    desktop = Atspi.get_desktop(0)
    found, names = False, []
    for i in range(desktop.get_child_count()):
        try:
            app = desktop.get_child_at_index(i)
            if app is None or (app.get_name() or "").lower() not in apps:
                continue
            found = True
            app.clear_cache()  # there is no event loop, so the cache would never be refreshed
            walk(app, names)
        except Exception:
            continue
    if not found:
        return "!noapp"
    return "\t".join(names) if names else "!unreadable"


while True:
    try:
        line = read()
    except Exception:
        line = "!unreadable"
    try:
        print(line, flush=True)
    except (BrokenPipeError, OSError):
        break
    time.sleep(poll)
