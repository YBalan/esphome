---
name: esphome-crash-diagnostics
description: 'ON-DEMAND ONLY. Apply remote diagnostics to a chosen ESPHome ESP32 device: crash and watchdog forensics, real free-memory sensors and a "Diagnostics" switch in Home Assistant, for devices that reboot unexpectedly (exception/panic, task or interrupt watchdog, "Reboot request from <component>") or have no serial access; then interpret the evidence. Run when the user asks to add, apply, refresh or read diagnostics on a device, e.g. /esphome-crash-diagnostics grid-meter. Never apply it while scaffolding a new device, adding sensors, or building the common baseline.'
argument-hint: 'Device name or YAML path (empty = choose from a list), plus any reset reasons seen'
user-invocable: true
disable-model-invocation: true
---

# ESPHome diagnostics (on demand)

Gives one chosen device what `jkbms_v2` and `jbdbms_v2` have. It is opt-in and never goes into a
`<device-name>-common.yaml`: it costs RAM and flash that a healthy device does not need.

| The device gets | Switch off | Switch on |
|---|---|---|
| Reset Reason | yes | yes |
| Last Panic + backtrace, task-watchdog report and stacks (previous boot) | no | yes |
| Heap Usable Free / Min Free (memory `new` can really use), Loop Max Time, Loop Stack Free, Uptime | no | yes |
| Interrupt-watchdog recorder (last task and PC per CPU), stall sampler | stopped | running |
| The device's log mirror on MQTT, if it has one | no | yes |

The switch is **off by default** and remembered across reboots. Off means Reset Reason only: no
diagnostic timer or tick hook runs and nothing else is published, to spare CPU time and network
traffic (not memory). The previous boot's reports are still read at boot and published when the
switch is turned on. The user chose this split; keep it when adapting.

Everything it needs is in this folder (`assets/`, `scripts/`, `references/`). Production devices
have no serial port, so all evidence must reach Home Assistant history; do not ask for serial logs
unless the user says they have access.

## 1. Choose the device
If the argument names a device, find its entry YAML. Otherwise, from the repo root:

```
python .claude/skills/esphome-crash-diagnostics/scripts/inspect_device.py
```

It lists every device YAML with chip, framework, Bluetooth and whether it has diagnostics. Ask
which one (one at a time). Then run it on that file, from anywhere:

```
python .../scripts/inspect_device.py <folder>/<device>.yaml
```

It reports the package variant, what the device already has, and any `on_boot` / `on_message` that
must be rewritten. It runs `esphome config` without printing it, because that output holds
passwords; if you run `esphome config` yourself, redirect it to a scratchpad file.

## 2. Pick the variant
| Device | Package |
|---|---|
| ESP32 or ESP32-S3 with esp-idf | `assets/diagnostics.yaml` (full) |
| other ESP32 chips (C3, C6, S2), or Arduino | `assets/diagnostics-basic.yaml` (no watchdog parts) |
| ESP8266 | neither: offer the `debug` Reset Reason text sensor only |

Needs ESPHome 2026.3 or newer (its built-in crash handler stores the panic). Say what has been
compiled: the full package on the original ESP32, the basic one on the ESP32-C3; ESP32-S3 and
Arduino have not been built. The packages themselves have only been compiled, never flashed. The
two headers have run on original-ESP32 devices only.

## 3. Copy into the device folder
- the chosen package file
- `assets/panic_capture.h`, and `assets/wdt_forensics.h` for the full package
- `assets/elf_archive/` (esp-idf), and add `/elf-archive/` to the folder's `.gitignore`
- `assets/decode_panic.py` to `tools/`

If the folder already holds older copies of these, the skill's versions are newer: compare, keep any
change made for this device, and replace.

## 4. Adapt the device
**a. Include the package** (add to an existing `packages:` block if there is one):

```yaml
packages:
  diagnostics: !include
    file: diagnostics.yaml
    vars:
      diag_prefix: "Grid Meter"   # match the device's other entity names
```

**b. Put `on_boot` and `on_message` in list form.** This matters more than it looks: when the device
writes one of them as a single block and the package writes a list, ESPHome keeps the device's and
drops the package's, with no error. The list form means exactly the same for the device:

```yaml
  on_boot:                      on_boot:
    priority: -10                 - priority: -10
    then:               ->          then:
      - script.execute: x             - script.execute: x
```

Fix it in every file `inspect_device.py` pointed at, which may include one that other devices share
(a list form changes nothing for them). If two of this device's files write `on_boot` as single
blocks, ESPHome currently joins them into one automation at the entry file's priority. As lists they
become two automations, so give them priorities that keep the same order.

**c. Trim the package copy** as the inspect output says (a sensor the device already has would be
defined twice, and only one of them would ever publish). `diag_apply` lists each sensor on a line of
its own, so trimming means deleting the sensor block and the lines that name its id. Without
Bluetooth, delete everything marked `Bluetooth only`: two text sensors, their two publish lines and
the 60 s second lookup at the end of `on_boot`. A device's own uptime or loop-time sensor keeps
running whatever the switch says.

**d. Already used:** if the device's `debug:` has its own `id`, use it in `diag_apply` instead of
`diag_debug`. Stopping it also stops any other debug sensors the device has; say so.

**e. MQTT log mirror:** ESPHome sends every log line to MQTT unless `log_topic:` is set to nothing
(a commented-out key leaves it on). When `inspect_device.py` reports the mirror, give `mqtt:` an id
and uncomment the `set_log_level` line in `diag_apply`, so it follows the switch. If the user never
reads that topic, suggest the empty `log_topic:` instead: a blocked publish of a log line has caused
a watchdog reset here.

The OTA hooks come with the package and merge into the device's `ota:` entry. Never add
`-Wl,--wrap=esp_panic_handler` or define `__wrap_esp_panic_handler`: ESPHome already does, and the
link fails.

**Test buttons** (`assets/test_buttons.yaml`) crash the device on purpose. Include them only if the
user wants to check the capture, and take them out afterwards: each one costs RAM.

## 5. Verify
```
python .../scripts/inspect_device.py <folder>/<device>.yaml --verify
```

It must print `OK`. A valid config is not enough, because the silent drop in 4b still validates.

Then compile. In the user's folder only if they asked and nothing else is building there (two builds
in one `.esphome/build/<name>` break each other). Otherwise compile a copy of the folder in the
scratchpad with a **dummy** `secrets.yaml` holding the same keys; never copy the real one. Do not
upload: flashing is the user's.

On a tight device, compare static RAM before and after. Measured on `garage/charger` (ESP32, no
Bluetooth) the full package added 2.5 KB of static RAM and 11 KB of flash; the published report
text can take up to 2 KB of heap more. Turning the switch off gives none of it back.

## 6. Hand over
Tell the user, in this order:
1. What was added and which device entities are new, and anything trimmed.
2. How to flash (they run it), and that the first build with `elf_archive/` is the first whose
   panics can be decoded.
3. The `Diagnostics` switch is off: turn it on **before** the problem they want to catch. After a
   crash with it off, turning it on still publishes the reports, if done before the next restart.
4. A `history-graph` card for Heap Usable Free, Heap Usable Min Free, Loop Stack Free and Uptime.
   Entity ids come from Home Assistant; let them pick, do not guess.
5. What was verified (config, compile) and what was not (a real crash on this device).

## 7. Read the evidence
After a reset, follow `references/reading-the-evidence.md`: it maps reset reason, graph shape,
`Last Panic` and `Last Watchdog` to causes and fixes. Decode addresses with
`python tools/decode_panic.py "<Last Panic text> <Backtrace text>"`; it picks the archived ELF by
the `elf=` id. One reset is a hint; two or three with the same signature are a pattern.

## Limits to state
- Only builds that contain the diagnostics, and whose ELF was kept, can be decoded.
- With the switch off there is no history, and an interrupt watchdog leaves no CPU samples.
- A backtrace says where, not why.
- `Last Watchdog` names the component the loop last started, which can be innocent if the loop was
  starved. Treat it as the prime suspect, not proof.
- History shows that and when, not why. Say so when the data is thin.
