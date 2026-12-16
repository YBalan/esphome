#!/usr/bin/env python3
"""Installs the AI Helper hooks on a Mac: Claude Code, GitHub Copilot and OpenAI Codex, for the USB semaphore.

  python3 install.py [claude] [copilot] [codex]    install / update (default: claude copilot)
  python3 install.py --check [...]                 report differences only (exit 1 = not in sync)
  --python PATH   interpreter the hooks run with (install.command passes a stable one)

What it does:
  1. copies ai-helper-hook.py to ~/.ai-helper/, writes ~/.ai-helper/set-idle.command and, on the first install,
     AI_HELPER_TRANSPORT=usb into ~/.ai-helper/config
  2. merges the hooks into ~/.claude/settings.json and ~/.codex/hooks.json ($CODEX_HOME): hooks that run an AI
     Helper script are replaced, every other hook and setting is kept. Copilot gets its own file,
     ~/.copilot/hooks/ai-helper.json ($COPILOT_HOME)
  3. whatever it changes is first copied to ~/.ai-helper/backups/<time>/
Running it again when nothing differs changes nothing. A settings file that is not valid JSON is never touched.
"""
import argparse
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import time

SCRIPT = "ai-helper-hook.py"
# A hook running one of our scripts is ours, wherever it lives (the .ps1 names: settings copied from a Windows PC).
OWNED = re.compile(r"ai-helper-hook\.py|ai-helper-(status|usage)-sync\.ps1")

# (event, matcher, mode, filter, timeout in seconds). The same events as the Windows definitions in
# ../claude-hooks/settings-hooks.json, ../copilot-hooks/ai-helper.json and ../codex-hooks/hooks.template.json
# (without the Claude usage gauge): change them together.
EVENTS = {
    "claude": [
        ("SessionStart", "startup|resume|clear", "idle", "None", 10),
        ("UserPromptSubmit", None, "reasoning", "None", 10),
        ("PreToolUse", "AskUserQuestion|ExitPlanMode|ask_user|exit_plan_mode", "need_user_action",
         "InteractiveTool", 10),
        ("PostToolUse", None, "reasoning", "None", 10),
        ("Notification", "permission_prompt", "allow_action", "PermissionPrompt", 10),
        ("Notification", "elicitation_dialog", "need_user_action", "ElicitationDialog", 10),
        ("Stop", None, "classify-stop", "None", 10),
        ("SessionEnd", None, "idle", "None", 10),
    ],
    "copilot": [
        ("SessionStart", None, "idle", "None", 10),
        ("UserPromptSubmit", None, "reasoning", "None", 10),
        ("PostToolUse", None, "reasoning", "None", 10),
        ("Notification", "permission_prompt", "allow_action", "PermissionPrompt", 10),
        ("Notification", "elicitation_dialog", "need_user_action", "ElicitationDialog", 10),
        ("Stop", None, "classify-stop", "None", 10),
        ("SessionEnd", None, "idle", "None", 10),
    ],
    "codex": [
        ("SessionStart", "startup|resume|clear|fork", "idle", "None", 10),
        ("UserPromptSubmit", None, "reasoning", "None", 10),
        ("PostToolUse", None, "reasoning", "None", 10),
        ("PermissionRequest", None, "allow_action", "None", 10),
        ("Stop", None, "classify-stop", "None", 10),
        ("Interrupt", None, "idle", "None", 3),
        ("SessionEnd", None, "idle", "None", 3),
    ],
}


def hook_command(python, script, agent, mode, filter_name):
    words = [python, script, "--agent", agent, "--mode", mode]
    if filter_name != "None":
        words += ["--filter", filter_name]
    # "; exit 0": a deleted script makes python exit 2, which would block the agent's action. The space before ";"
    # keeps the last argument intact should an agent split the line itself instead of using a shell.
    return " ".join(shlex.quote(word) for word in words) + " ; exit 0"


def definitions(agent, python, script):
    """{event: [group or hook, ...]} in the format of that agent's settings file."""
    result = {}
    for event, matcher, mode, filter_name, timeout in EVENTS[agent]:
        command = hook_command(python, script, agent, mode, filter_name)
        entry = {"matcher": matcher} if matcher else {}
        if agent == "copilot":
            entry = dict({"type": "command"}, **entry, bash=command, timeoutSec=timeout)
        else:
            entry["hooks"] = [{"type": "command", "command": command, "timeout": timeout}]
        result.setdefault(event, []).append(entry)
    return result


def is_ours(hook):
    return isinstance(hook, dict) and bool(OWNED.search(str(hook.get("command", ""))))


def merge(current, ours):
    """current settings with our hooks replaced; every hook that is not ours stays."""
    hooks = current.get("hooks") or {}
    if not isinstance(hooks, dict):
        raise ValueError('"hooks" is not an object')
    merged = {}
    for event, groups in hooks.items():
        if not isinstance(groups, list):
            raise ValueError('"hooks.%s" is not a list' % event)
        kept = []
        for group in groups:
            entries = group.get("hooks") if isinstance(group, dict) else None
            if not isinstance(entries, list):
                kept.append(group)
                continue
            rest = [hook for hook in entries if not is_ours(hook)]
            if len(rest) == len(entries):
                kept.append(group)
            elif rest:  # a group shared with someone else's hook: only ours is taken out
                kept.append(dict(group, hooks=rest))
        kept += ours.get(event, [])
        if kept:
            merged[event] = kept
    for event, groups in ours.items():
        if event not in merged:
            merged[event] = list(groups)
    return dict(current, hooks=merged)


def read_text(path):
    try:
        with open(path, encoding="utf-8-sig") as source:
            return source.read()
    except FileNotFoundError:
        return None


class Installer:
    def __init__(self, check):
        self.check = check
        self.todo = []
        self.base = os.path.join(os.path.expanduser("~"), ".ai-helper")
        self.backups = os.path.join(self.base, "backups", time.strftime("%Y%m%d-%H%M%S"))

    def write(self, path, text, label, mode=None):
        """Writes text to path when it differs (backup first). Writes in place: a symlinked file stays a symlink."""
        old = read_text(path)
        if old == text and (mode is None or os.stat(path).st_mode & 0o777 == mode):
            return
        self.todo.append("%-7s %s" % ("add" if old is None else "update", path))
        if self.check:
            return
        if old is not None:
            backup = os.path.join(self.backups, label)
            os.makedirs(os.path.dirname(backup), exist_ok=True)
            shutil.copyfile(path, backup)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="\n") as target:
            target.write(text)
        if mode is not None:
            os.chmod(path, mode)

    def files(self, python):
        source = os.path.join(os.path.dirname(os.path.abspath(__file__)), SCRIPT)
        text = read_text(source)
        if text is None:
            raise SystemExit("Missing next to install.py: " + SCRIPT)
        script = os.path.join(self.base, SCRIPT)
        self.write(script, text, SCRIPT, 0o755)
        self.write(os.path.join(self.base, "set-idle.command"),
                   "#!/bin/bash\n# Sets the AI Helper semaphore to Idle now. Written by install.py.\n"
                   "exec %s %s --set-idle\n" % (shlex.quote(python), shlex.quote(script)),
                   "set-idle.command", 0o755)
        config = os.path.join(self.base, "config")
        settings = read_text(config) or ""
        if not re.search(r"^\s*AI_HELPER_TRANSPORT\s*=", settings, re.MULTILINE):
            if settings and not settings.endswith("\n"):
                settings += "\n"
            self.write(config, settings + "AI_HELPER_TRANSPORT=usb\n", "config")
        return script

    def merged_settings(self, path, ours, label):
        old = read_text(path)
        try:
            current = json.loads(old) if old and old.strip() else {}
            if not isinstance(current, dict):
                raise ValueError("not a JSON object")
            merged = merge(current, ours)
        except ValueError as error:
            raise ValueError("%s: not touching it: %s" % (path, error))
        if merged == current:
            return
        text = json.dumps(merged, indent=2, ensure_ascii=False) + "\n"
        self.write(path, text, label)
        if not self.check and json.loads(read_text(path)) != merged:
            raise ValueError("%s did not read back correctly; the previous file is in %s" % (path, self.backups))

    def agent(self, name, python, script):
        home = os.path.expanduser("~")
        ours = definitions(name, python, script)
        if name == "claude":
            self.merged_settings(os.path.join(home, ".claude", "settings.json"), ours, "claude/settings.json")
        elif name == "codex":
            folder = os.environ.get("CODEX_HOME") or os.path.join(home, ".codex")
            self.merged_settings(os.path.join(folder, "hooks.json"), ours, "codex/hooks.json")
        else:  # Copilot loads every *.json in its hooks folder, so ours is a file of its own
            folder = os.environ.get("COPILOT_HOME") or os.path.join(home, ".copilot")
            path = os.path.join(folder, "hooks", "ai-helper.json")
            text = json.dumps({"version": 1, "hooks": ours}, indent=2) + "\n"
            self.write(path, text, "copilot/ai-helper.json")


def main(argv):
    parser = argparse.ArgumentParser(description="Install the AI Helper hooks on a Mac")
    parser.add_argument("agents", nargs="*", metavar="claude|copilot|codex")
    parser.add_argument("--check", action="store_true", help="report differences, change nothing")
    parser.add_argument("--python", default=sys.executable or "/usr/bin/python3")
    args = parser.parse_args(argv)
    unknown = [agent for agent in args.agents if agent not in EVENTS]
    if unknown:
        parser.error("unknown: %s (use claude, copilot, codex)" % " ".join(unknown))
    agents = args.agents or ["claude", "copilot"]

    installer = Installer(args.check)
    script = installer.files(args.python)
    failed = False
    for agent in agents:
        try:
            installer.agent(agent, args.python, script)
        except (OSError, ValueError) as error:
            print("FAILED for %s: %s" % (agent, error))
            failed = True

    if args.check:
        for line in installer.todo:
            print("differs: " + line)
        if not installer.todo and not failed:
            print("Already in sync.")
        return 1 if installer.todo or failed else 0

    for line in installer.todo:
        print("done: " + line)
    if not installer.todo and not failed:
        print("Already in sync.")
    if os.path.isdir(installer.backups):
        print("previous versions: " + installer.backups)
    if failed:
        return 1

    print("\n=== Looking for the USB semaphore")
    sys.stdout.flush()
    if subprocess.call([args.python, script, "--ping"]) != 0:
        print("Plug the ESP32-C3 in with a data cable (click Allow if macOS asks about the accessory), close any\n"
              "program that reads its port, then check again with:  bash install.command")
    names = {"claude": "Claude Code", "copilot": "GitHub Copilot", "codex": "Codex"}
    print("\nDone. Restart %s: hooks are read when a session starts." % ", ".join(names[a] for a in agents))
    if "codex" in agents:
        print("In Codex also run /hooks and trust the AI Helper hooks.")
    print("To set the light to Idle by hand:  bash ~/.ai-helper/set-idle.command")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
