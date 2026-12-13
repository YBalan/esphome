# Reading the evidence

Contents: reset-reason strings · graph signatures · what `Last Watchdog` tells you · false alarms ·
known culprits · fixes · when the data is not enough.

## 1. Reset-reason strings (ESPHome `debug` text sensor)
The strings come from `RESET_REASONS[]` in `esphome/components/debug/debug_esp32.cpp`.

| string | meaning | where to look first |
|---|---|---|
| `exception/panic` | abort or CPU fault (null deref, stack overflow, failed allocation, assert) | graphs: memory, stack; then recent code changes |
| `task watchdog` | the main loop did not finish an iteration for the timeout (30 s here) | `Last Watchdog`, `Loop Max Time` |
| `interrupt watchdog` | interrupts were blocked for ~300 ms | flash writes, ISRs, critical sections (section 5) |
| `other watchdogs` | RTC or timer-group watchdog | rare; check for sleep/power code |
| `brownout` | supply dipped below the threshold | power supply, relays, antenna current peaks |
| `Reboot request from X` | ESPHome itself called reboot; X = the component running at that moment | the reboot logic of X (section 4) |
| `software via esp_restart` | restart without a recorded source | OTA, restart button, user action |
| `power-on event` / `external pin` | power cycled or reset pin pulled | not a firmware crash |

`Reboot request from X` is a *symptom* of ESPHome's own safety nets, not a cause. Ask what
made X give up (a stalled loop, lost connectivity) rather than fixing X.

## 2. Graph signatures (24 h history of the diagnostic sensors)
| what the graph shows | reading |
|---|---|
| `Heap Usable Free` and `Min Free` flat and well above 10 KB, stack flat | not memory exhaustion: suspect a stalled loop (watchdog) or hardware |
| `Heap Usable Min Free` under ~10 KB | little margin: any burst (API client connecting, Bluetooth traffic) can abort |
| `Heap Usable Free` falls step by step, uptime sawtooth | leak or growth; out-of-memory aborts show as `exception/panic` |
| `Loop Stack Free` under ~500 B | main-task stack overflow; look for big locals, deep lambdas, `std::string` in loops |
| `Loop Max Time` spikes over 10 s before a reset | a blocking call (network publish, DNS, flash write, BLE call) |
| uptime resets at irregular intervals | event-driven fault, not a fixed timer (a fixed period suggests a counter overflow or scheduled job) |
| resets cluster after a state change (relay, charging, WiFi drop) | correlate with that entity's history |

The `debug` component's own heap sensors (Free, Min Free, Largest Block) also count spare IRAM that
`new`/`malloc` cannot use, about 23 KB on an ESP32: a device showing 24 KB there can have 1 KB.
That is why the package does not add them.

With the `Diagnostics` switch off, `Reset Reason` is the only diagnostic published: the graph
sensors and reports read `unknown`. After a crash, have the user turn it on to publish the previous
boot's reports, before the next restart (which discards the watchdog report; the panic record lasts
until an API log viewer reads it). `Heap Usable Min Free` and `Loop Stack Free` are lows since boot,
so they are complete however late it is turned on. There is no history from the time it was off.

Read at least two or three resets before concluding; one is an anecdote.

## 3. What `Last Watchdog` tells you
It shows `<component> (uptime Ns)` after a *task* watchdog reset.
- The component is the one the loop **last started**. ESPHome never clears it, so a starved
  (not blocked) loop can show an innocent name. Check whether the named component can block
  at all (network publish, bus read, `delay`) before blaming it.
- `none` means the loop was not inside any component (startup or idle).
- `unknown (no record)` means the hook did not run: the watchdog was not the task watchdog
  after all, or RTC memory was lost (power cycle).
- `n/a` after any other reset reason; that is expected.
- After an **interrupt** (or RTC) watchdog the text comes from the freeze recorder:
  `CPU0 stopped 300ms before CPU1 (task X); loop in <component>, uptime Ns`, or
  `both CPUs stopped together (...)`. `Last Watchdog CPU0` / `CPU1` hold each CPU's last tick (1 ms)
  before the freeze: decode them. It shows what led into the freeze, not necessarily what hung.
  `flash busy` means a flash write was in progress.
- `not recorded (diagnostics were off)`: the switch was off, so there is nothing to read. Turn it on
  and wait for the next one.

## 3a. False alarms
Check these before chasing a report.
- `Reset Reason` says `Reboot request from esphome.ota` (or a button) but `Last Watchdog` shows a
  freeze: a requested restart can end as an RTC watchdog reset. Current `wdt_forensics.h` marks
  requested restarts and ignores it; a build older than that reports one after an update. The sign is
  `loop in esphome.ota`, and addresses that decode to nonsense with the running build.
- A panic replayed after an update shows `other-build` and `running now: <id>`: an old crash, not a
  new one. Its ELF is the one named `elf=` when it was first reported (HA history). It stays until a
  power cycle or a client that subscribes to logs.

## 3b. Reading `Last Panic` and its backtrace
`Last Panic` is ESPHome's crash-handler output on one line, e.g.
`Reason: Abort | Crashed core: 1 | PC:  0x400D1234  (fault location) | elf=1a2b3c4d`
or `Reason: Fault - LoadProhibited (cause 28) | Crashed core: 0 | PC: ... | EXCVADDR: 0x00000004  (faulting address) | elf=...`
(shape taken from ESPHome's source, not yet from a captured panic).
- **Reason**: `Fault` = CPU exception (the name after it says which: `LoadProhibited` is a bad
  read, often a null/dangling pointer; `StoreProhibited` a bad write; `IllegalInstruction` or
  `InstrFetchProhibited` a corrupted jump or stack); `Abort` = `abort()`, a failed assert or a
  bad_alloc stub (ESPHome builds without exceptions, so `throw` becomes abort); `Interrupt wdt`
  = the interrupt watchdog, with the stack of whatever the CPU was doing at that moment;
  `Task wdt` = the task watchdog. The handler reclassifies `abort()` itself, so unlike the old
  custom wrapper an `abort()` is not reported as `IllegalInstruction`. The Reset Reason entity
  (`task watchdog`) still helps to cross-check.
- **`Task wdt` and the PC.** The recorded PC and backtrace belong to whatever was running on
  the crashed core when the watchdog fired, *not* to the task that stopped feeding it. ESPHome
  pins `loopTask` to core 1 and watches only that task (the idle tasks are not watched). If
  the PC decodes to `esp_cpu_wait_for_intr` (the idle task's wait-for-interrupt), core 1 was
  idle: `loopTask` was **blocked** (a lock, queue, semaphore or a call that waits for another
  task such as BLE/MQTT/flash), not busy, and the backtrace says nothing about where. Use
  `Last Watchdog` (the component the loop was in), `Last Watchdog Backtrace` (the saved stack
  of `loopTask` itself, see below), the `other core` backtrace if present, and `Loop Max Time` /
  heap graphs before the reset. If the PC is inside application or driver code instead, the
  loop was busy there (a long loop or a blocking read with interrupts off).
- **`Last Watchdog Backtrace` and the `BT Host Tasks` / `BT HCI Tasks` sensors** (hook in
  `wdt_forensics.h`). The first is `elf=<id> stack: 0x... 0x...`, up to 16 frames, top frame
  first: where `loopTask` last gave up the CPU. Decode it: the top frames are the kernel wait
  (`vTaskDelay`, `xQueueReceive`, `xQueueSemaphoreTake`, `osi_sem_take`), and the first
  application or driver frame below them is the call that never returned (e.g.
  `esp_ble_gap_start_scanning` -> `btc_transfer_context` -> `osi_thread_post`: waiting for the
  Bluetooth task). Verified on a device with the block-loop test button: the chain came back
  complete from `vTaskDelay` through the YAML lambda, `Button::press`,
  `APIConnection::on_button_command_request` and `Application::loop` to `loop_task`. The other
  two sensors hold the Bluetooth tasks (`BTC_TASK`, `BTU_TASK` | `hciT`, `btController`),
  6 frames each. A healthy Bluetooth task waits on its own queue or semaphore
  (`xQueueSemaphoreTake` <- `osi_sem_take`, `xQueueReceive` <- `queue_recv_hlevel_wrapper`);
  one waiting on a mutex, an HCI response or another task's queue is the one that stopped
  draining. Caveat: the stack is where the task last gave up the CPU. It is exact for a task
  that is waiting, but only as old as its last context switch if it was running on the other
  core when the interrupt fired; read the top frames. The frame type (solicited or interrupt)
  does not tell waiting from running: a task blocked in `vTaskDelay` is saved as an
  interrupt-style frame. `unknown (no record)` after a task watchdog means the RTC record
  did not survive. A task listed as `none (<reason>)` has no stack: `task not found` = it did
  not exist when the handles were last resolved (every 10 s; e.g. Bluetooth not up yet in the
  first seconds after boot), `TCB unreadable` / `bad stack pointer` = the capture failed.
  Do not read `task not found` as "Bluetooth was healthy".
- `other-build` in the text: see 3a.
- **`crash data present but not readable (n=N first=…)`** means the crash record exists
  (reset reason `exception/panic`) but the parser got nothing usable: `n=0` the logger hook
  never fired; `n>0` the lines arrived in a format `on_log()` does not know, and `first=`
  shows the first one (`~` replaces control characters). The data is not lost until an API
  client that subscribes to logs consumes it; the ELF of the crashed build is needed to decode.
- **A failed allocation** is an abort too: ESPHome has no exceptions, so `operator new`
  failing ends in `__wrap___cxa_allocate_exception` → `abort`. The frames below it name the
  code that wanted the memory; that is the *victim*, not necessarily the culprit. Compare
  `Heap Usable Free` and `Heap Usable Min Free` just before the reset.
- **EXCVADDR** (faults only): the address being accessed. Near 0 means null pointer; a
  stack-like address means an overflow.
- **core**: which CPU crashed. The task name is no longer recorded; infer it from the
  backtrace (`loopTask` frames are ESPHome's main loop; `tiT` lwIP, `wifi`, `btc`/`BTU`
  Bluetooth and `esphome_mqtt` are system tasks). The sensor backtrace lists the crashed
  core first and, after `| other core:`, the second core's stack.
- **backtrace**: decode the addresses on the PC (`decode_panic.py`, or
  `xtensa-esp32-elf-addr2line -pfiaC -e firmware.elf <addresses>`) with the ELF of the build
  that was running. The first few lines are the crash handler itself (`panic_abort`,
  `esp_system_abort`, `abort`); the first line after them is the real site. A trailing
  `<-CORRUPTED` means the stack was damaged, itself a clue for a stack overflow or memory
  overwrite.
- The `elf=` value is the ELF SHA-256 prefix ESP-IDF stores in the firmware image (the same
  value its own panic text prints). It should match the first 8 digits of
  `Get-FileHash <elf> -Algorithm SHA256`; if it does not, you are decoding with the wrong
  build and the names are not reliable. (The `elf=` value was confirmed on a real device with
  the old wrapper on ESPHome 2026.2.4; the new header makes the same call but has only been
  built, not yet tested with a real panic.)

## 4. Known culprits seen in this repo
- **Native API listing its entities** (`operator new` under `APIConnection::schedule_message_` /
  `DeferredBatch`): out of memory when Home Assistant connects (`jbdbms_v2`).
- **Bluetooth stack out of memory**: `Abort` with `__assert_func` <- `reassemble_and_dispatch`
  (`packet_fragmenter.c`) <- `hci_...`: `osi_calloc` returned NULL and Bluedroid asserts (`jkbms_v2`).
- **MQTT publishing on the main loop.** With `idf_send_async: false` (the ESP32 default)
  each publish runs in the loop and can block up to the 10 s network timeout, twice
  (one immediate retry). A dead or flapping broker produces `Last Watchdog = mqtt`.
  `log_topic` (on by default when `topic_prefix` is set) turns every log line into a publish.
- **MQTT discovery burst after a (re)connect.** On every connect `check_connected()` calls
  `schedule_resend_state()` on every MQTT component, and each one then builds its discovery
  JSON into a growing `std::string` (`MQTTComponent::process_resend` → `send_discovery_` →
  `publish_json`). A backtrace ending there with `operator new` on top is an out-of-memory
  abort during that burst. With `idf_send_async: true` the main loop can also run ahead of the
  sender and keep up to 30 copied payloads in heap at once. Entities that duplicate what the
  native API already provides (`discovery: false`) remove the burst entirely.
- **`esp32_ble_tracker` "Scan never terminated, rebooting".** Fires when a scan overruns
  `scan_duration * 2` s (default 10 s) after a loop stall, giving `Reboot request from
  esp32_ble_tracker`. It is the same stall as above, caught earlier than the 30 s watchdog.
  Also reboots after 255 failed scan restarts.
- **`reboot_timeout` on `api`, `wifi`, `mqtt`** (default 15 min each): reboots when HA, WiFi
  or the broker is unreachable that long. Shows as `Reboot request from api|wifi|mqtt`.
  Only the symptom of a connectivity problem; set it deliberately.
- **BLE client stacks** (`ble_client`, BMS drivers, `esp32_ble_tracker`): every Bluedroid API
  call from the main loop (`esp_ble_gap_*`, `esp_ble_gattc_*`) goes through
  `btc_transfer_context()` -> `btc_task_post(..., OSI_THREAD_MAX_TIMEOUT)`, an unbounded wait
  for room in the BTC task's queue (ESP-IDF 5.5.6 `btc_task.c`). If the Bluetooth host stops
  draining that queue the main loop blocks until the 30 s task watchdog resets the device:
  `task watchdog`, `Last Watchdog` = `ble_tracker` (or the BLE client), `Last Panic` PC in the
  idle loop. `Last Watchdog Backtrace` / `BT Host Tasks` / `BT HCI Tasks` show which call it is and what the
  Bluetooth tasks were waiting for. Not a fix, but a cause that no ESPHome option removes;
  reducing Bluetooth load (passive scan, longer intervals) lowers the odds. Pin external
  components to a commit so a rebuild does not change the driver silently.

## 5. Interrupt watchdog notes
Two cases. If the watchdog's own interrupt could run, `Last Panic` says `Interrupt wdt` and its
backtrace shows where the CPU was stuck. If it could not, the chip resets with `Last Panic` = `n/a`
and only the freeze recorder (switch on at the time, full package) has evidence: section 3. Typical causes: flash writes (NVS/`preferences`,
OTA) while a high-rate ISR or the radio needs flash-resident code; long critical sections;
a second core holding a spinlock. Mitigations: write preferences less often
(`flash_write_interval`), keep ISRs in IRAM and short, avoid `delay()` in interrupts.
If it recurs, the evidence is circumstantial: correlate with flash-write times and
charging/relay events.

## 6. Fix catalog (verify each key exists in the installed ESPHome first)
**Short of memory** (cheapest first; check the gain on `Heap Usable Min Free` after each):
- `esp32: framework: advanced: loop_task_stack_size:` back to the default 8192 if it was raised
  (`Loop Stack Free` shows how much is used).
- `esp32_ble: max_connections:` to the number of BLE devices.
- `api: max_connections: 3`, `max_send_queue: 4`.
- `esp32: framework: sdkconfig_options:` `CONFIG_ESP_WIFI_STATIC_RX_BUFFER_NUM` (default 10),
  `CONFIG_ESP_WIFI_DYNAMIC_RX_BUFFER_NUM` and `..._TX_BUFFER_NUM` (default 32): 6/16/16, then 4/8/8.
- Then only trade features (MQTT, display, active BLE scan): the user's choice.

**Other:**
Grep `site-packages/esphome/components/<component>/__init__.py` for the option name before
adding it; ESPHome versions differ.
- `mqtt: idf_send_async: true`, `mqtt: log_topic:` (empty) to disable log mirroring. A commented-out
  `#log_topic:` leaves mirroring on.
- Longer or explicit `reboot_timeout` on `api` / `wifi` / `mqtt`.
- `esp32_ble_tracker: scan_parameters:` passive scan, longer interval, if the tracker is
  not needed (see `esphome-patterned-sensors` for stability-first BLE defaults).
- Raising `CONFIG_ESP_TASK_WDT_TIMEOUT_S` hides a stall instead of removing it. Use it only
  as a stopgap and say so.
- Remove or disable a component the device does not actually use (for example an MQTT
  broker connection when only the native API is consumed).

## 7. When the data is not enough
State what is missing and offer the smallest next step: a longer history window, the
`Last Watchdog` value after the next reset, correlation with RSSI/relay/charging entities,
or a one-time serial capture if the user can ever reach the device. Do not name a root
cause the evidence does not support.
