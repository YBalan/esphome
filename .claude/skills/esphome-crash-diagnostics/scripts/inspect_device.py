#!/usr/bin/env python3
"""Choose a device for diagnostics, and check that the diagnostics package really got in.

    python inspect_device.py                        list the device YAMLs under the current folder
    python inspect_device.py <device>.yaml          facts needed before applying
    python inspect_device.py <device>.yaml --verify after applying: every piece survived the merge

The last two run `esphome config` and keep its output in memory: it contains passwords, so this
script prints facts about it, never the text itself.
"""

import argparse
import pathlib
import re
import subprocess
import sys

SKIP_NAMES = re.compile(r"(secrets|-common|-defaults|-crashdiag|^diagnostics|^test_buttons|^_)")
SECRET_LINE = re.compile(r"(?i)^(\s*-?\s*[\w ]*(password|key|username|ssid|broker|token|secret)[\w ]*:\s*)\S.*$")


def top_level(text: str, key: str) -> bool:
    return re.search(rf"(?m)^{key}:", text) is not None


def list_devices(root: pathlib.Path) -> None:
    print(f"{'device YAML':<58} {'chip/board':<24} {'framework':<10} {'BLE':<4} diagnostics")
    for path in sorted(root.rglob("*.yaml")):
        if any(part.startswith(".") or part in ("ha", "assets") for part in path.relative_to(root).parts):
            continue
        if SKIP_NAMES.search(path.stem):
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        if not (top_level(text, "esphome") or top_level(text, "packages")):
            continue
        board = re.search(r"(?m)^\s+(?:variant|board):\s*([\w-]+)", text)
        framework = "esp-idf" if "type: esp-idf" in text else "arduino" if "type: arduino" in text else "(package)"
        ble = "yes" if re.search(r"(?m)^(esp32_ble|esp32_ble_tracker|ble_client):", text) else "-"
        has = "yes" if re.search(r"panic_capture|wdt_forensics|crashdiag|diagnostics(-basic)?\.yaml", text) else "-"
        chip = board.group(1) if board else "(package)"
        print(f"{path.relative_to(root).as_posix():<58} {chip:<24} {framework:<10} {ble:<4} {has}")


def resolved_config(device: pathlib.Path) -> str:
    result = subprocess.run(
        ["esphome", "config", device.name],
        cwd=device.parent,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )
    if result.returncode != 0:
        lines = [SECRET_LINE.sub(r"\1<hidden>", line) for line in (result.stdout + result.stderr).splitlines()]
        sys.exit("esphome config failed:\n" + "\n".join(lines[-40:]))
    return result.stdout


def block(config: str, key: str) -> str:
    """The lines under a top-level key of the resolved config ('' if absent)."""
    match = re.search(rf"(?m)^{key}:.*\n((?:[ \t-].*\n|\n)*)", config)
    return match.group(1) if match else ""


INCLUDE = re.compile(r"(?:!include\s*\{?\s*(?:file:\s*)?|^\s+file:\s*)([\w./-]+\.ya?ml)", re.M)


def device_files(entry: pathlib.Path) -> list[pathlib.Path]:
    """The entry YAML and everything it includes, so other devices' files are left alone."""
    found, todo = [], [entry]
    while todo:
        path = todo.pop(0)
        if path in found or not path.is_file() or path.stem.startswith(("secrets", "diagnostics", "test_buttons")):
            continue
        found.append(path)
        text = path.read_text(encoding="utf-8", errors="replace")
        todo += [(path.parent / name).resolve() for name in INCLUDE.findall(text)]
    return found


def source_forms(entry: pathlib.Path) -> list[str]:
    """Where on_boot / on_message are written, and whether as a list or as a single block."""
    found = []
    for path in device_files(entry):
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        for number, line in enumerate(lines):
            match = re.match(r"^\s+(on_boot|on_message):\s*(#.*)?$", line)
            if not match:
                continue
            body = next((x for x in lines[number + 1 :] if x.strip() and not x.strip().startswith("#")), "")
            form = "list" if body.strip().startswith("-") else "SINGLE BLOCK - convert to a list"
            found.append(f"{match.group(1)} in {path.name}:{number + 1}: {form}")
    return found


def mirrors_log_to_mqtt(config: str) -> bool:
    """ESPHome sends every log line to MQTT unless `log_topic:` is set to nothing."""
    log_topic = re.search(r"(?m)^  log_topic:[ \t]*(.*)$", block(config, "mqtt"))
    return bool(log_topic) and log_topic.group(1).strip() != "null"


def facts(device: pathlib.Path, config: str) -> None:
    esp32 = block(config, "esp32")
    if not esp32:
        print("platform: not ESP32. The packages do not support it: offer the debug component's Reset Reason only.")
        return
    variant = (re.search(r"(?m)^\s+variant:\s*(\S+)", esp32) or [None, "ESP32"])[1].upper()
    framework = (re.search(r"(?m)^\s+type:\s*(\S+)", block(config, "esp32")) or [None, "?"])[1]
    full = variant in ("ESP32", "ESP32S3") and framework == "esp-idf"
    ble = any(block(config, key) for key in ("esp32_ble", "esp32_ble_tracker", "ble_client"))
    debug_id = re.search(r"(?m)^  id:\s*(\S+)", block(config, "debug"))
    print(f"platform: {variant}, {framework}")
    print(f"package:  {'diagnostics.yaml (full)' if full else 'diagnostics-basic.yaml'}")
    if full:
        print(f"bluetooth: {'yes' if ble else 'no - delete what the package marks Bluetooth only'}")
    print(f"already has diagnostics: {'yes' if re.search('panic_capture|wdt_forensics', config) else 'no'}")
    # A hand-written debug id is kept; ESPHome's generated ones look like debug_debugcomponent_id.
    if debug_id and "debugcomponent" not in debug_id.group(1):
        print(f"debug component id: {debug_id.group(1)} - use it instead of diag_debug")
    if mirrors_log_to_mqtt(config):
        mqtt_id = re.search(r"(?m)^  id:\s*(\S+)", block(config, "mqtt"))
        hand_written = mqtt_id and "mqttclientcomponent" not in mqtt_id.group(1)
        which = f"use its id {mqtt_id.group(1)}" if hand_written else "give `mqtt:` the id diag_mqtt"
        print(f"mqtt log mirror: ON - {which} and uncomment the set_log_level line in diag_apply")
    for label, pattern in (
        ("reset_reason text sensor", r"reset_reason:"),
        ("uptime sensor (and every diag_uptime line in diag_apply)", r"platform: uptime"),
        ("debug loop_time sensor (and the diag_loop_time line in diag_apply)", r"loop_time:"),
    ):
        if re.search(pattern, config):
            print(f"exists already, delete from the package copy: {label}")
    for line in source_forms(device):
        print(line)


def verify(config: str) -> None:
    full = "wdt_forensics.h" in config
    wanted = {
        "on_boot: previous panic is read": "panic_capture::load_previous",
        "logger on_message: crash lines reach panic_capture": "panic_capture::on_log",
        "switch": "id: diag_enabled",
        "script": "id: diag_apply",
    }
    if full:
        wanted |= {
            "on_boot: watchdog records are read": "wdt_forensics::load_previous",
            "on_boot: recorder is initialised": "wdt_forensics::init_recorder",
            "ota on_begin: recorder stops": "wdt_forensics::stop_freeze_recorder",
        }
    missing = [label for label, marker in wanted.items() if marker not in config]
    if len(re.findall(r"(?m)^- platform: esphome", block(config, "ota"))) > 1:
        missing.append("ota: two esphome entries were not merged")
    if missing:
        sys.exit("MISSING after the merge (check the list form of on_boot / on_message):\n  " + "\n  ".join(missing))
    print(f"OK: all {len(wanted)} pieces of the {'full' if full else 'basic'} package are in the resolved config.")
    if mirrors_log_to_mqtt(config) and not re.search(r"(?m)^\s*id\(\w+\)\.set_log_level\(on", config):
        print("note: the MQTT log mirror stays on while diagnostics are off (see the line in diag_apply)")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("device", nargs="?", type=pathlib.Path)
    parser.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    if args.device is None:
        list_devices(pathlib.Path.cwd())
        return
    if not args.device.is_file():
        sys.exit(f"not found: {args.device}")
    config = resolved_config(args.device.resolve())
    if args.verify:
        verify(config)
    else:
        facts(args.device.resolve(), config)


if __name__ == "__main__":
    main()
