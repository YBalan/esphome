#!/usr/bin/env python3
"""AI Helper hook for macOS: sends the coding agent's status to the USB semaphore (ESP32-C3).

The macOS port of ../claude-hooks/ai-helper-status-sync.ps1 and ai-helper-usb.ps1 (Windows). The status rules
(modes, payload filters, classify-stop) must stay the same in both: change them together.

Standard library only, Python 3.8+ (the python3 of Apple's Command Line Tools is 3.9).

Run by the hooks (writes nothing to stdout and always exits 0; the hook's JSON payload comes on stdin):
  ai-helper-hook.py --mode MODE [--filter FILTER] [--agent NAME]
By hand:
  ai-helper-hook.py --set-idle     send Idle now and say whether it arrived
  ai-helper-hook.py --ping         check that the board answers

Settings are KEY=VALUE lines in ~/.ai-helper/config; an environment variable of the same name wins. (A file,
because apps started from the Dock do not see variables set in a shell profile.)
  AI_HELPER_TRANSPORT   auto (default: USB, the WiFi webhook only when USB fails) | usb | http | both
  AI_HELPER_HOST        address of the WiFi semaphore (default 172.16.1.15)
  AI_HELPER_USB_SERIAL  use the board with this USB serial number (its MAC), when several are plugged in
  AI_HELPER_USB_PORT    use this port instead of looking for the board, e.g. /dev/cu.usbmodem101
"""
import argparse
import json
import os
import plistlib
import re
import select
import shutil
import subprocess
import sys
import time
import urllib.request

# The USB Serial/JTAG block that every ESP32-C3/C6/H2/S3 has; macOS needs no driver for it.
USB_VENDOR = 0x303A
USB_PRODUCT = 0x1001
DEFAULT_HOST = "172.16.1.15"
STATUSES = ("reasoning", "need_user_action", "allow_action", "done", "idle")
MODES = STATUSES + ("classify-stop",)
FILTERS = ("None", "InteractiveTool", "PermissionPrompt", "ElicitationDialog")
USB_TIMEOUT = 1.0  # seconds: for the lock, the write and each reply


def home_dir():
    """Config, last status, lock and log live here, next to the installed script."""
    return os.environ.get("AI_HELPER_HOME") or os.path.join(os.path.expanduser("~"), ".ai-helper")


def setting(name, default=""):
    value = (os.environ.get(name) or "").strip()
    if value:
        return value
    try:
        with open(os.path.join(home_dir(), "config"), encoding="utf-8-sig") as config:
            for line in config:
                key, separator, text = line.partition("=")
                if separator and key.strip() == name:
                    value = text.strip()
    except OSError:
        pass
    return value or default


def transport():
    mode = setting("AI_HELPER_TRANSPORT").lower()
    return mode if mode in ("usb", "http", "both") else "auto"


def log(agent, message, cwd=""):
    try:
        os.makedirs(home_dir(), exist_ok=True)
        path = os.path.join(home_dir(), "hook.log")
        if os.path.exists(path) and os.path.getsize(path) > 100 * 1024:
            open(path, "w").close()
        where = " cwd=" + cwd if cwd else ""
        with open(path, "a", encoding="utf-8", errors="replace") as out:
            out.write("%s [%s] %s%s\n" % (time.strftime("%Y-%m-%dT%H:%M:%S"), agent, message, where))
    except OSError:
        pass  # logging is best effort


# ---- USB ---------------------------------------------------------------------------------------------------------

def ioreg_usb_devices():
    """The USB part of the I/O registry as parsed property lists (each device with its children)."""
    tool = "/usr/sbin/ioreg" if os.path.exists("/usr/sbin/ioreg") else shutil.which("ioreg")
    if not tool:
        return []
    output = subprocess.run([tool, "-a", "-r", "-l", "-c", "IOUSBHostDevice"],
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=3).stdout
    return plistlib.loads(output) if output.strip() else []


def walk(node):
    yield node
    for child in node.get("IORegistryEntryChildren", []):
        yield from walk(child)


def find_usb_port():
    """The plugged-in board's port (/dev/cu.usbmodem...), or None. Never picks a device that is not an ESP32."""
    forced = setting("AI_HELPER_USB_PORT")
    if forced:
        return forced if os.path.exists(forced) else None
    wanted = re.sub("[^0-9A-Fa-f]", "", setting("AI_HELPER_USB_SERIAL")).upper()
    try:
        for root in ioreg_usb_devices():
            for node in walk(root):
                if node.get("idVendor") != USB_VENDOR or node.get("idProduct") != USB_PRODUCT:
                    continue
                serial = str(node.get("USB Serial Number") or node.get("kUSBSerialNumberString") or "")
                if wanted and re.sub("[^0-9A-Fa-f]", "", serial).upper() != wanted:
                    continue
                for child in walk(node):
                    port = child.get("IOCalloutDevice")
                    if port and os.path.exists(port):
                        return port
    except Exception:
        pass  # discovery is best effort: no port means HTTP
    return None


def open_port(port):
    import termios  # not on Windows; only needed to talk to the board

    fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    try:
        attributes = termios.tcgetattr(fd)
        attributes[0] = 0  # iflag: no translation, no flow control
        attributes[1] = 0  # oflag
        # CLOCAL: do not wait for a carrier. HUPCL stays off, so closing does not move DTR/RTS: the C3's USB block
        # resets the chip on certain DTR/RTS transitions. For the same reason the lines are never set by hand.
        attributes[2] = termios.CS8 | termios.CREAD | termios.CLOCAL
        attributes[3] = 0  # lflag: raw
        attributes[4] = attributes[5] = termios.B115200
        attributes[6][termios.VMIN] = 0
        attributes[6][termios.VTIME] = 0
        termios.tcsetattr(fd, termios.TCSANOW, attributes)
    except Exception:
        os.close(fd)
        raise
    return fd


def exchange(fd, line):
    """Sends one command line and returns the board's reply (the line that starts with '@'), or None."""
    import termios

    termios.tcflush(fd, termios.TCIFLUSH)
    data = (line + "\n").encode("utf-8")
    deadline = time.monotonic() + USB_TIMEOUT
    while data:
        if not select.select([], [fd], [], max(0.0, deadline - time.monotonic()))[1]:
            return None
        data = data[os.write(fd, data):]

    # ESPHome log lines share the port; the firmware's replies are the lines starting with '@'.
    deadline = time.monotonic() + USB_TIMEOUT
    pending = b""
    while True:
        left = deadline - time.monotonic()
        if left <= 0 or not select.select([fd], [], [], left)[0]:
            return None
        chunk = os.read(fd, 1024)
        if not chunk:
            return None  # unplugged
        *lines, pending = (pending + chunk).split(b"\n")
        for received in lines:
            if received.startswith(b"@"):
                return received.decode("utf-8", "replace").strip()


def retry(action, seconds, errors):
    deadline = time.monotonic() + seconds
    while True:
        try:
            return action()
        except errors:
            if time.monotonic() > deadline:
                raise
            time.sleep(0.025)


def send_usb(lines, replies=None):
    """Returns (ok, port or reason). Hooks fire in parallel, so a lock file orders them."""
    port = find_usb_port()
    if not port:
        return False, "no usb device"
    try:
        import fcntl

        os.makedirs(home_dir(), exist_ok=True)
        with open(os.path.join(home_dir(), "usb.lock"), "a") as lock:
            try:
                retry(lambda: fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB), USB_TIMEOUT, BlockingIOError)
            except BlockingIOError:
                return False, "busy (another hook)"
            try:
                fd = retry(lambda: open_port(port), 0.5, OSError)
            except OSError as error:
                return False, "%s busy (%s)" % (port, error.strerror or error)
            try:
                for line in lines:
                    reply = exchange(fd, line)
                    if not reply:
                        return False, "%s no reply" % port
                    if not re.match(r"@(ok|pong|status)\b", reply):
                        return False, "%s said %s" % (port, reply)
                    if replies is not None:
                        replies.append(reply)
                return True, port
            finally:
                os.close(fd)
    except Exception as error:
        return False, "%s error: %s" % (port, error)


# ---- delivery ----------------------------------------------------------------------------------------------------

def send_http(status):
    url = "http://%s/button/webhook_%s/press" % (setting("AI_HELPER_HOST", DEFAULT_HOST), status)
    try:
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))  # the device is on the LAN
        opener.open(urllib.request.Request(url, data=b"", method="POST"), timeout=5).close()
        return True
    except Exception:
        return False


def delivered(via):
    """True when the last delivery already covers every device the current transport wants."""
    mode = transport()
    usb, http = "usb" in via, "http" in via
    if mode == "http":
        return http
    if mode == "usb":
        return usb
    if mode == "both":
        return http and (usb or not find_usb_port())
    return usb or (http and not find_usb_port())


def send_status(status, force=False):
    if status not in STATUSES:
        return "ignored"
    state_file = os.path.join(home_dir(), "status.txt")
    try:
        with open(state_file, encoding="utf-8") as state:
            previous = state.read().strip()
    except OSError:
        previous = ""
    last, _, last_via = previous.partition("|")
    if not force and last == status and delivered(last_via or "http"):
        return "unchanged"

    mode = transport()
    via, why = [], []
    if mode != "http":
        ok, detail = send_usb([status])
        if ok:
            via.append("usb")
        else:
            why.append("usb: " + detail)
    if mode in ("http", "both") or (mode == "auto" and not via):
        if send_http(status):
            via.append("http")
        else:
            why.append("http: unreachable")

    note = " (%s)" % "; ".join(why) if why else ""
    if not via:
        return "device unreachable" + note
    os.makedirs(home_dir(), exist_ok=True)
    temporary = "%s.%d" % (state_file, os.getpid())
    with open(temporary, "w", encoding="utf-8") as state:
        state.write("%s|%s" % (status, "+".join(via)))
    os.replace(temporary, state_file)
    return "sent via=%s%s" % ("+".join(via), note)


# ---- which status ------------------------------------------------------------------------------------------------

def payload_value(payload, *names):
    for name in names:
        value = payload.get(name)
        if value is not None and str(value).strip():
            return str(value)
    return ""


def passes_filter(payload, name):
    """Copilot ignores `matcher`, so each filtered hook re-checks the payload. No payload fails every filter."""
    if name == "None":
        return True
    if name == "InteractiveTool":
        return payload_value(payload, "tool_name", "toolName").lower() in (
            "askuserquestion", "ask_user", "ask_user_question", "exitplanmode", "exit_plan_mode")
    wanted = {"PermissionPrompt": "permission_prompt", "ElicitationDialog": "elicitation_dialog"}.get(name)
    return payload_value(payload, "notification_type", "notificationType").lower() == wanted


ALLOW = re.compile(r"\b(allow|approve|permission|confirm|should i|may i|can i proceed|do you want me to|"
                   r"want me to proceed)\b")
NEED_ACTION = re.compile(r"\b(need you to|you need to|please (run|check|flash|verify|provide|send|look|test|press|"
                         r"click|type|confirm)|manual step|required from you|waiting for you|enter |turn on|"
                         r"connect the device)\b")


def message_status(payload):
    """A message that really waits for the user ends with the question, so only the last paragraph counts."""
    keys = ("last_assistant_message", "lastAssistantMessage", "message", "delta", "prompt", "reason")
    text = "\n".join(value for value in (payload.get(key) for key in keys)
                     if isinstance(value, str) and value.strip())
    paragraphs = [p for p in re.split(r"\r?\n[ \t]*\r?\n", text.strip()) if p.strip()]
    last = paragraphs[-1].lower() if paragraphs else ""
    if ALLOW.search(last):
        return "allow_action"
    if NEED_ACTION.search(last):
        return "need_user_action"
    return "done"


ENDLESS = re.compile(r"\besphome\b.*\s(logs|dashboard)(\s|$)|\btail\s+(-\S+\s+)*-f\b|"
                     r"\b(npm|pnpm|yarn)\s+(run\s+)?(dev|start|serve|watch)\b|\bhttp\.server\b", re.IGNORECASE)
TIME_LIMITED = re.compile(r"\btimeout\s+\d", re.IGNORECASE)


def is_awaited(command):
    """A command that never ends by itself (a log tail, a server) is nothing the agent waits for."""
    return bool(TIME_LIMITED.search(command)) or not ENDLESS.search(command)


# Copilot's Stop payload does not list background work, but its transcript (events.jsonl) records it.
RELEVANT = re.compile(r'"toolName":\s*"(stop_)?(powershell|bash)"|started in background|is still running|'
                      r'with exit code|shell(_detached)?_completed|"type":\s*"session\.(start|resume|shutdown)"',
                      re.IGNORECASE)
STARTED = re.compile(r"^<command (started in background with shellId: (?P<a>[^>]+)>|"
                     r"with shellId: (?P<b>\S+) is still running)", re.IGNORECASE)
ENDED = re.compile(r"^<(shellId: (?P<a>.+?) completed|command with id: (?P<b>.+?) exited) with exit code",
                   re.IGNORECASE)


def copilot_running_shells(path):
    running = {}   # shellId -> command line
    commands = {}  # toolCallId -> command line of a shell call that is not detached
    with open(path, encoding="utf-8", errors="replace") as transcript:
        for line in transcript:
            if not RELEVANT.search(line):
                continue
            try:
                event = json.loads(line)
                data = event.get("data") or {}
                kind = str(event.get("type", "")).lower()
                if kind == "tool.execution_start":
                    tool = str(data.get("toolName", "")).lower()
                    arguments = data.get("arguments") or {}
                    if tool in ("powershell", "bash") and not arguments.get("detach"):
                        commands[str(data.get("toolCallId"))] = str(arguments.get("command") or "")
                    elif tool in ("stop_powershell", "stop_bash"):
                        running.pop(str(arguments.get("shellId")), None)
                elif kind == "tool.execution_complete":
                    content = str((data.get("result") or {}).get("content") or "")
                    last = content.rstrip().split("\n")[-1].strip()
                    started, ended = STARTED.match(last), ENDED.match(last)
                    if started:
                        call = str(data.get("toolCallId"))
                        if call in commands:
                            running[started.group("a") or started.group("b")] = commands[call]
                    elif ended:
                        running.pop(ended.group("a") or ended.group("b"), None)
                elif kind == "system.notification":
                    about = data.get("kind") or {}
                    if str(about.get("type", "")).lower() in ("shell_completed", "shell_detached_completed"):
                        running.pop(str(about.get("shellId")), None)
                elif kind in ("session.start", "session.resume", "session.shutdown"):
                    running.clear()  # shells do not survive the Copilot process
            except (ValueError, AttributeError):
                continue  # the format is not documented: what is not recognised counts as not running
    return list(running.values())


def awaited_work(payload):
    """Background work that will wake the agent again: its turn has ended, the task has not."""
    if "background_tasks" in payload:  # Claude Code lists it; subagents have no command line and always count
        return [task for task in payload.get("background_tasks") or []
                if isinstance(task, dict)
                and str(task.get("status", "")).lower() not in ("completed", "failed", "killed")
                and is_awaited(str(task.get("command") or ""))]
    transcript = payload_value(payload, "transcript_path", "transcriptPath")
    if transcript and os.path.basename(transcript).lower() == "events.jsonl" and os.path.isfile(transcript):
        return [command for command in copilot_running_shells(transcript) if is_awaited(command)]
    return []


def resolve(mode, payload, agent):
    """Returns (status, number of background tasks still awaited)."""
    if mode != "classify-stop":
        return mode, 0
    status = message_status(payload)
    if status == "done":  # a question to the user wins over background work
        try:
            count = len(awaited_work(payload))
        except Exception as error:
            count = 0
            log(agent, "background check failed: %s" % error)
        if count:
            return "reasoning", count
    return status, 0


# ---- entry point -------------------------------------------------------------------------------------------------

def read_payload(text):
    if text is None:
        if sys.stdin is None or sys.stdin.isatty():
            return {}  # started by hand: nothing to read, do not wait for the keyboard
        text = sys.stdin.buffer.read().decode("utf-8-sig", "replace")
    try:
        data = json.loads(text)
    except ValueError:
        return {}
    return data if isinstance(data, dict) else {}


def main(argv):
    parser = argparse.ArgumentParser(description="AI Helper semaphore hook (macOS)")
    parser.add_argument("--mode", choices=MODES, default="reasoning")
    parser.add_argument("--filter", choices=FILTERS, default="None")
    parser.add_argument("--agent", default="other", help="tag in hook.log")
    parser.add_argument("--payload", help="hook payload as JSON instead of stdin")
    parser.add_argument("--dry-run", action="store_true", help="decide and log, send nothing")
    parser.add_argument("--force", action="store_true", help="send even when the status was already delivered")
    parser.add_argument("--set-idle", action="store_true", help="send Idle now and print the result")
    parser.add_argument("--ping", action="store_true", help="ask the board for an answer")
    args, _ = parser.parse_known_args(argv)

    if args.ping:
        replies = []
        ok, detail = send_usb(["ping"], replies)
        if ok:  # "@pong <seconds since the board started>"
            print("The USB semaphore answered on %s (up %s s)" % (detail, replies[0].split()[-1]))
            return 0
        print("No answer from the USB semaphore: %s" % detail)
        return 1

    if args.set_idle:
        result = send_status("idle", force=True)
        log("by-hand", "mode=idle status=idle result=" + result)
        if result.startswith("sent"):
            print("Idle sent (%s)." % result)
            return 0
        print("Idle did NOT arrive: %s" % result)
        return 1

    payload = read_payload(args.payload)
    cwd = payload_value(payload, "cwd")
    if not passes_filter(payload, args.filter):
        log(args.agent, "mode=%s filter=%s tool=%s notification=%s result=ignored" % (
            args.mode, args.filter, payload_value(payload, "tool_name", "toolName"),
            payload_value(payload, "notification_type", "notificationType")), cwd)
        return 0
    status, awaiting = resolve(args.mode, payload, args.agent)
    result = "dry-run" if args.dry_run else send_status(status, args.force)
    log(args.agent, "mode=%s filter=%s status=%s result=%s%s" % (
        args.mode, args.filter, status, result, " awaiting=%d" % awaiting if awaiting else ""), cwd)
    return 0


if __name__ == "__main__":
    by_hand = any(option in sys.argv[1:] for option in ("--ping", "--set-idle", "-h", "--help"))
    try:
        code = main(sys.argv[1:])
    except SystemExit as stop:  # argparse; exit code 2 from a hook would block the agent's action
        code = stop.code if by_hand else 0
    except BaseException as error:  # status sync must never fail the agent
        log("other", "error=%r" % error)
        if by_hand:
            print("Failed: %s" % error)
        code = 1 if by_hand else 0
    sys.exit(code)
