# JK-BMS Gateway v2

ESPHome firmware for an ESP32-based JK-BMS BLE gateway with MQTT publishing, OLED display, and SoC-based relay automation.

## Features

- JK-BMS BLE integration (`JK02_32S`) via external component
- MQTT + Home Assistant API integration
- OLED dashboard (SSD1306 128x64), auto-off timer, BOOT-button wake
- Configurable relay thresholds in Ah using HA/MQTT number entities
- Threshold defaults calculated from real BMS total capacity on boot
- User threshold values persist across reboots and are not overwritten after manual edits
- Integer threshold behavior (`step: 1`) with rounded values
- Charging-time and power split helper logic in `jkbms_v2.h`
- Wi-Fi RSSI and BLE RSSI diagnostics

## Current SoC Threshold Logic

- Real capacity source: `total_battery_capacity_setting` sensor (`BMS Total Capacity`)
- Defaults from substitutions:
  - `soc_low_limit_percentage: 0.8`
  - `soc_high_limit_percentage: 0.99`
  - initial values `251` / `311` Ah
- Boot script waits for total capacity sensor and initializes only if values are still unchanged defaults
- If either limit was edited by user, both restored values are kept

## Runtime Config Entities

### Writable limits (applied immediately)

- `BMS SoC Low Limit (Ah)`
- `BMS SoC High Limit (Ah)`

### Persisted text config (stored, rebuild required to apply)

- `BMS MAC Address Config`
- `MQTT Broker Config`
- `MQTT Username Config`
- `MQTT Password Config`

Note: BLE MAC and MQTT connection parameters are compile-time in ESPHome. Changing text config entities stores values, but firmware must be rebuilt/reflashed to apply them.

## Crash Diagnostics (no serial access)

The unit has no COM access in production, so resets are diagnosed from Home Assistant.

### The `BMS Diagnostics` switch

Off by default, to spare CPU time and network traffic; it is remembered across reboots. Turn it on **before** the problem you want to catch. With it off, no diagnostic timer or tick hook runs and `BMS Reset Reason` is the only diagnostic published.

| | Off | On |
|---|---|---|
| `BMS Reset Reason` | yes | yes |
| `BMS Last Panic*` and `BMS Last Watchdog*` reports of the previous boot | no (`unknown`) | yes |
| `BMS Heap Usable Free` / `Min Free`, `BMS Loop Max Time`, `BMS Loop Stack Free`, `BMS Uptime` | no (`unknown`) | yes |
| Freeze recorder (interrupt watchdog) and stall sampler (task watchdog whose interrupt never ran) | stopped | running |
| Log mirror on MQTT `jkbms/debug` | no | yes |

After a crash with the switch off, turn it on to get the reports: they were read at boot and are published then. Do it **before the next restart**, which discards the watchdog report (the panic report survives until an API log viewer reads it). `Min Free` and `Loop Stack Free` are lows since boot, so they are complete however late you turn it on. The crash handler and the task-watchdog hook stay installed: they only run during a crash.

The switch stops work, not memory: the entities stay in RAM. For the same reason the test buttons are left out of normal builds: uncomment `packages:` at the top of the YAML and rebuild to get them.

- `BMS Reset Reason`: why the last reset happened (`exception/panic`, `task watchdog`, ...).
- `BMS Heap Usable Free` / `Min Free`, `BMS Loop Stack Free`, `BMS Loop Max Time`, `BMS Uptime`: put them in one history graph to tell leaks, stack overflow and loop stalls apart.
- The `Usable` sensors count only memory that `new`/`malloc` can use. The `debug` component's own heap sensors also count spare IRAM, so they are left out. To save heap: main loop task stack at the default 8192 B, WiFi buffers 4 static RX / 8 dynamic RX / 8 dynamic TX, API `max_connections: 3` and `max_send_queue: 4`, `esp32_ble: max_connections: 1`.
- `BMS Last Watchdog`: a one-line summary of the last watchdog reset (`n/a` after any other reset).
  - Task watchdog: `<component> (uptime Ns)`, the ESPHome component the main loop was in.
    `(stalled Ns ... no watchdog interrupt)` means the watchdog interrupt never ran and the once-a-second
    stall sampler caught it instead. `unknown (no record; loop ran until ..., system until ...)` means
    neither saw anything: about equal numbers = everything stopped at once (look at power first).
  - Interrupt watchdog: `CPU0 stopped 300ms before CPU1 (task X); loop in <component>, uptime Ns`, or
    `both CPUs stopped together (...)`. `flash busy` means a flash write was in progress. A restart the firmware asked for (OTA, restart button) can end as an RTC watchdog reset; it is not reported here, and `Reset Reason` still says `Reboot request from ...`.
- `BMS Last Watchdog CPU0` / `CPU1`: what each CPU ran at its last tick (1 ms) before any watchdog
  reset: `elf=<id> uptime 12.345s task <name>: 0x... 0x...`. This is the only evidence when an interrupt
  watchdog leaves `Last Panic` at `n/a`. It shows what led into the freeze, at most 1 ms before it, not
  necessarily the instruction that hung.
- `BMS Last Watchdog Backtrace` / `BMS Last Watchdog BT Host Tasks` / `BMS Last Watchdog BT HCI Tasks`: the saved call stack of `loopTask` (`elf=<id> stack: 0x...`) and of the Bluetooth tasks `BTC_TASK`, `BTU_TASK`, `hciT`, `btController` (`BTC_TASK: 0x... | BTU_TASK: 0x...`), recorded by the watchdog interrupt hook (or the stall sampler) in `wdt_forensics.h`. The panic backtrace of a task watchdog is the idle task's; these show where the stuck task waits (for example a Bluetooth API call that never returns). The stack is where the task last gave up the CPU: exact for a task that is waiting (its top frames are a kernel wait such as `vTaskDelay`, `xQueueReceive`, `osi_sem_take`), but only as old as the last context switch for a task that was running on the other core. Healthy Bluetooth tasks wait on their own queue; one waiting on something else is the one that stopped draining. A task with no stack says why (`BTC_TASK: none (task not found)` when it did not exist yet, e.g. a watchdog or test within the first seconds after boot before Bluetooth is up); the task handles are re-resolved every 10 s while diagnostics are on (otherwise at boot and 60 s later). Paste the texts into `tools\decode_panic.py` (labelled groups are decoded per task). The capture is checked on the device with `BMS Test Watchdog (block loop)` (enable it in Home Assistant and press it: the main loop is blocked for 40 s, relay and BMS polling stop, the watchdog resets the device, and `BMS Last Watchdog Backtrace` then decodes to `vTaskDelay` / `delay` and the call chain from the button down to `loop_task`).
- `BMS Last Panic` / `BMS Last Panic Backtrace`: reason (`Fault`, `Abort` for `abort()`/asserts/failed allocations, `Task wdt`, `Interrupt wdt`), crashed core, PC, fault address, the ELF id (`elf=<id>`), and the code addresses of the call stack (both cores). Since ESPHome 2026.3 the crash itself is stored by ESPHome's built-in crash handler; `panic_capture.h` only replays it at boot through the logger (`on_message` in the YAML) and publishes it on these sensors. It must not define `__wrap_esp_panic_handler` or add `--wrap=esp_panic_handler`: ESPHome already does, and the link fails. The task name and uptime of the old implementation are no longer recorded. A crash record that outlived an update shows `other-build` and `running now: <id>` instead of `elf=`, because it does not carry the id of the build that crashed: take `elf=` from its first report in Home Assistant history and pass that file to `decode_panic.py` with `--elf`.

A panic can only be decoded with the ELF of the exact build that was running, and every build overwrites `build/firmware.elf`. So each build archives its own ELF: the `elf_archive/` folder is a small local ESP-IDF component (`esp32: framework: components:` in the YAML) whose `project_include.cmake` adds a target that runs after the link and copies the ELF to **`elf-archive/`** in this folder (git-ignored, newest 20 kept) as `firmware-<date>_<time>-<id>.elf`. `<id>` is the first 8 hex digits of the ELF's SHA-256, the same value the device shows as `elf=` in `BMS Last Panic`. To decode a crash, paste the text of both panic sensors; the matching ELF is picked by that id and its hash is checked:

```cmd
python tools\decode_panic.py "<text of BMS Last Panic> <text of BMS Last Panic Backtrace>"
```

(`--elf <file>` overrides the choice.) A missing ELF or a failed copy only prints a warning during the build.

The test buttons are only in builds with `test_buttons.yaml` included (see above).

To check the capture works, turn `BMS Diagnostics` on, enable the disabled-by-default `BMS Test Panic (abort)` or `BMS Test Panic (fault)` entity in Home Assistant and press it. The device reboots and both panic sensors must fill in. Disable the entity again afterwards.

Two more tests, also disabled by default (turn `BMS Diagnostics` on first): `BMS Test Watchdog (sampler only)` (blocks the loop for 15 s;
`BMS Last Watchdog` must say `stalled 15s ... no watchdog interrupt`) and
`BMS Test Watchdog (freeze CPUs)` (both CPUs stop with all interrupts masked; reset reason
`interrupt watchdog`, `BMS Last Panic` stays `n/a`, `BMS Last Watchdog` says
`CPU0 stopped 100ms before CPU1 (task ipc0); ...`). Both reboot the device, so the relay drops out.

## Important Topics

- Prefix: `jkbms`
- Telemetry examples:
  - `jkbms/total_capacity`
  - `jkbms/voltage`
  - `jkbms/current`
  - `jkbms/soc`
  - `jkbms/power`
  - `jkbms/charging_time_hours`
  - `jkbms/charging_time_human`
- Relay:
  - `jkbms/relay/state`
  - `jkbms/relay/set`

## Installation Guide

### 1. Prerequisites

- Python 3.12.x (recommended)
- ESPHome installed locally
- ESP32 board with USB cable
- Local MQTT broker (for example Mosquitto)

### 2. Install ESPHome

```cmd
pip install esphome
```

### 3. Prepare Files

1. Open the project folder `d:\esphome\jkbms_v2`.
2. Create or update `secrets.yaml` (example below).
3. Verify `bms_mac_address` matches your JK-BMS BLE MAC.

### 4. First Flash (USB)

```cmd
cd d:\esphome\jkbms_v2
esphome run jkbms_v2.yaml
```

### 5. Next Updates (OTA)

After the first USB flash, run the same command. ESPHome will offer OTA update when the node is reachable on Wi-Fi.

### 6. Optional Checks

Validate config only:

```cmd
esphome config jkbms_v2.yaml
```

View logs:

```cmd
esphome logs jkbms_v2.yaml
```

## Build / Flash

```cmd
cd d:\esphome\jkbms_v2
esphome run jkbms_v2.yaml
```

For config-only validation:

```cmd
esphome config jkbms_v2.yaml
```

## Required Secrets

Example `secrets.yaml` keys:

```yaml
wifi_ssid: "Your_SSID"
wifi_password: "Your_WiFi_Password"
mqtt_broker: "192.168.1.50"
mqtt_username: "user"
mqtt_password: "password"
bms_mac_address: "C8:47:80:28:71:3E"
```

## MQTT Broker Quick Example (Mosquitto)

`mosquitto.conf` minimum config:

```text
listener 1883
allow_anonymous false
password_file C:/mosquitto/passwords.txt
```
