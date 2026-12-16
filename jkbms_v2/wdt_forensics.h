#pragma once

#ifdef USE_ESP32
#include <esp_app_desc.h>
#include <esp_attr.h>
#include <esp_cpu.h>
#include <esp_cpu_utils.h>
#include <esp_debug_helpers.h>
#include <esp_freertos_hooks.h>
#include <esp_ipc.h>
#include <esp_memory_utils.h>
#include <esp_rom_sys.h>
#include <esp_system.h>
#include <esp_task_wdt.h>
#include <esp_timer.h>
#include <esp_private/cache_utils.h>
#include <esp_private/freertos_debug.h>
#include <esp_private/system_internal.h>
#include <freertos/FreeRTOS.h>
#include <freertos/task.h>
#include <xtensa/xtruntime.h>
#include <xtensa_context.h>

// Watchdog forensics. The production unit has no serial access, so whatever is printed when a
// watchdog fires is lost. Everything here is kept in RTC no-init memory, which survives the
// reset, and published by the "Last Watchdog*" text sensors on the next boot. Three sources:
//
// 1. Task watchdog interrupt. IDF calls esp_task_wdt_isr_user_handler() just before it panics.
//    Saved: the ESPHome component the main loop was running plus uptime, and the call stacks of
//    loopTask and of the Bluetooth tasks. The panic backtrace ESPHome records belongs to
//    whatever ran on the crashed core (usually the idle task); this is the stack of the task
//    that stopped feeding the watchdog.
// 2. Stall sampler. The task watchdog's second stage resets the chip when that interrupt is
//    never serviced: "task watchdog", no panic, no record. sampler_cb() runs every second in the
//    esp_timer task and, once the main loop has not run for STALL_MS, keeps the same record.
//    The loop clears it every time it runs (loop_beat()), so only a loop that never came back
//    leaves one.
// 3. Freeze recorder, for the interrupt watchdog. It fires after 300 ms without a tick on
//    either CPU, far too short for the sampler, and if its own interrupt cannot run either, it
//    resets the chip at 600 ms with an empty panic report. So tick_hook() notes on every tick
//    (1 ms), for each CPU, the time, the task that was running, where it was (PC and callers)
//    and the main loop's component. The CPU whose last tick is older is the one that stopped;
//    its sample is at most one tick older than the freeze. It shows what led into the freeze,
//    not necessarily the instruction that hung.
//
// 2 and 3 run all the time, so set_recording() starts and stops them (the "Diagnostics" switch
// in the YAML). 1 costs nothing until a watchdog fires and always records.
//
// Decode the addresses with decode_panic.py: the texts start with the elf= id, so the right
// ELF is picked from elf-archive/.
//
// Limits: ESPHome never clears its "current component", so if the loop was starved rather than
// blocked, the component shown is just the last one it started. A saved task stack (1, 2) is
// where the task last gave up the CPU: exact for a task that is waiting (the top frames are
// then a kernel wait such as vTaskDelay / xQueueReceive / osi_sem_take), but only as old as the
// last context switch for a task that was running on the other core. (Checked on the device: a
// task blocked in vTaskDelay is saved as an interrupt-style frame, so the frame type says
// nothing about whether it was waiting; read the top frames.)
//
// tick_hook() also runs while the flash cache is off (flash writes, OTA). Everything it calls
// or reads must be in IRAM, ROM or DRAM, except inside its cache_on branch. Calling a flash
// function there (most of FreeRTOS is in flash on this build) crashes the device on the next
// flash write.
//
// Include this file once (esphome: includes:). It defines a global C symbol, so
// including it from a second translation unit would be a duplicate definition.

// FreeRTOS's "running task of each CPU"; read directly because the accessor is in flash.
extern "C" void *volatile pxCurrentTCBs[];

namespace wdt_forensics {

constexpr uint32_t RECORD_MAGIC = 0x57444734;  // "WDG4"
constexpr uint32_t BEAT_MAGIC = 0x42454154;    // "BEAT"
constexpr uint32_t CORE_MAGIC = 0x434F5245;    // "CORE"
constexpr uint32_t RESTART_MAGIC = 0x52535452; // "RSTR"
constexpr uint32_t RECORDING_MAGIC = 0x52454344;  // "RECD"
constexpr uint32_t STALL_MS = 10000;           // the sampler records a main loop that has been silent this long
constexpr int32_t STOPPED_FIRST_MS = 20;       // a CPU whose last tick is this much older than the other's stopped first
constexpr size_t N_TASKS = 5;                  // loopTask + the Bluetooth host/controller tasks
constexpr size_t LOOP_FRAMES = 16;             // loopTask: the stack that shows where it waits
constexpr size_t BT_FRAMES = 6;                // Bluetooth tasks: wait primitive and who called it
constexpr size_t N_CORES = 2;
constexpr size_t CORE_FRAMES = 8;              // freeze recorder: PC and callers on each CPU
constexpr int LOOP_CORE = 1;                   // ESPHome pins loopTask to CPU1
constexpr size_t MAX_STATE_LEN = 250;          // Home Assistant drops states longer than 255
// Tasks to capture: loopTask first, then the ones worth seeing for this device. These are the
// Bluetooth tasks of the Bluedroid stack; for other suspects use e.g. "tiT" (lwIP), "wifi",
// "esphome_mqtt". Keep N_TASKS and the task_traces() calls in step.
constexpr const char *TASK_NAMES[N_TASKS] = {"loopTask", "BTC_TASK", "BTU_TASK", "hciT", "btController"};

// Outcome of capturing one task, kept so an empty trace explains itself.
enum : uint8_t {
  TRACE_NO_HANDLE = 0,    // the task was not found (does not exist yet, or Bluetooth is off)
  TRACE_SOLICITED = 1,    // read from a solicited frame
  TRACE_INTERRUPT = 2,    // read from an interrupt frame (what a waiting task shows on this IDF)
  TRACE_NO_SNAPSHOT = 3,  // the task control block could not be read
  TRACE_BAD_STACK = 4,    // the saved stack pointer was not a sane stack address
};

struct Trace {
  uint8_t depth;  // addresses in pc[]
  uint8_t kind;   // TRACE_*
  uint32_t pc[LOOP_FRAMES];
};

enum : uint8_t {
  SOURCE_ISR = 0,      // written by the task watchdog interrupt, just before the panic
  SOURCE_SAMPLER = 1,  // written by sampler_cb() while the main loop was stalled
};

struct Record {
  uint32_t magic;
  uint32_t uptime_s;
  uint32_t stalled_ms;  // SOURCE_SAMPLER: how long the main loop had not run
  uint8_t source;       // SOURCE_*
  char component[32];
  Trace task[N_TASKS];
};

struct Beat {
  uint32_t magic;
  uint32_t loop_ms;  // last run of the main loop
};

// The last tick of one CPU.
struct CoreSample {
  uint32_t magic;
  uint32_t flash_busy;  // the flash cache was off: a flash write or erase was in progress
  int64_t tick_us;      // esp_timer time of the tick
  uint32_t depth;       // addresses in pc[]
  uint32_t pc[CORE_FRAMES];
  char task[configMAX_TASK_NAME_LEN];
};

// Not initialised at boot: keeps its contents across software/watchdog resets.
static RTC_NOINIT_ATTR Record record;  // from the watchdog interrupt
static RTC_NOINIT_ATTR Record stall;   // from the sampler; a separate slot so the two never mix
static RTC_NOINIT_ATTR Beat beat;
static RTC_NOINIT_ATTR CoreSample core_sample[N_CORES];  // from tick_hook()
static RTC_NOINIT_ATTR char loop_component[32];          // from tick_hook() on LOOP_CORE
static RTC_NOINIT_ATTR uint32_t restart_requested;       // from on_restart()
static RTC_NOINIT_ATTR uint32_t recording_flag;          // from set_recording()

// Task handles, looked up from task context: the watchdog interrupt must not search the
// task lists. nullptr while a task does not exist (Bluetooth off).
static TaskHandle_t handles[N_TASKS];

inline void refresh_tasks() {
  for (size_t i = 0; i < N_TASKS; i++) {
    handles[i] = xTaskGetHandle(TASK_NAMES[i]);
  }
}

// Interrupt context: no logging, heap allocation or locks. vTaskGetSnapshot() only reads
// the TCB, and the frame is walked the same way IDF's core dump and gdbstub do it.
inline void capture_task(Trace &t, TaskHandle_t handle, size_t max_frames) {
  t.depth = 0;
  t.kind = TRACE_NO_HANDLE;
  if (handle == nullptr) {
    return;
  }
  TaskSnapshot_t snap = {};
  if (vTaskGetSnapshot(handle, &snap) != pdTRUE || !esp_ptr_in_dram(snap.pxTopOfStack)) {
    t.kind = TRACE_NO_SNAPSHOT;
    return;
  }
  esp_backtrace_frame_t f = {};
  const XtSolFrame *sol = reinterpret_cast<const XtSolFrame *>(snap.pxTopOfStack);
  if (sol->exit == 0) {  // solicited frame: the task called into the kernel and is waiting
    t.kind = TRACE_SOLICITED;
    f.pc = sol->pc;
    f.sp = sol->a1;
    f.next_pc = sol->a0;
  } else {  // interrupt frame: the task was preempted
    const XtExcFrame *exc = reinterpret_cast<const XtExcFrame *>(snap.pxTopOfStack);
    t.kind = TRACE_INTERRUPT;
    f.pc = exc->pc;
    f.sp = exc->a1;
    f.next_pc = exc->a0;
    f.exc_frame = exc;
  }
  if (!esp_stack_ptr_is_sane(f.sp)) {
    t.kind = TRACE_BAD_STACK;
    return;
  }
  // A task that is waiting is saved inside the context-switch code: its first frame is a
  // ROM address, which says nothing. Drop leading ROM frames. The bound keeps a damaged
  // stack from looping.
  uint32_t pc = esp_cpu_process_stack_pc(f.pc);
  for (size_t step = 0; step < max_frames + 4; step++) {
    if (t.depth > 0 || !esp_ptr_in_rom(reinterpret_cast<const void *>(pc))) {
      t.pc[t.depth++] = pc;
    }
    if (t.depth >= max_frames || f.next_pc == 0 || !esp_backtrace_get_next_frame(&f)) {
      break;
    }
    pc = esp_cpu_process_stack_pc(f.pc);
  }
}

// Fills a record: the component the main loop is in and the saved stacks. Used from the
// watchdog interrupt and from the sampler, so it must stay free of logging, heap and locks.
inline void fill(Record &r, uint8_t source, uint32_t uptime_s, uint32_t stalled_ms) {
  r.magic = 0;  // invalid until fully written
  r.source = source;
  r.uptime_s = uptime_s;
  r.stalled_ms = stalled_ms;
  esphome::Component *component = esphome::App.get_current_component();
  const char *name = component != nullptr ? LOG_STR_ARG(component->get_component_log_str()) : "none";
  size_t i = 0;
  for (; i < sizeof(r.component) - 1 && name[i] != '\0'; i++) {
    r.component[i] = name[i];
  }
  r.component[i] = '\0';
  for (size_t n = 0; n < N_TASKS; n++) {
    capture_task(r.task[n], handles[n], n == 0 ? LOOP_FRAMES : BT_FRAMES);
  }
  r.magic = RECORD_MAGIC;
}

// ---------------------------------------------------------------------------------------------
// Freeze recorder
// ---------------------------------------------------------------------------------------------

static size_t task_name_offset;  // where the name sits inside a task control block
static const void *named_tcb[N_CORES];  // whose name core_sample[].task holds
static uintptr_t named_component = UINTPTR_MAX;  // whose name loop_component holds

// Tick interrupt of each CPU, 1000 times a second. See the IRAM rule at the top of the file.
static void IRAM_ATTR tick_hook() {
  const int core = esp_cpu_get_core_id();
  const char *tcb = static_cast<const char *>(pxCurrentTCBs[core]);
  if (tcb == nullptr) {
    return;
  }
  const bool cache_on = spi_flash_cache_enabled();
  CoreSample &s = core_sample[core];
  s.magic = 0;  // invalid until fully written
  __asm__ __volatile__("" ::: "memory");
  s.tick_us = esp_timer_get_time();
  s.flash_busy = cache_on ? 0 : 1;
  if (tcb != named_tcb[core]) {
    named_tcb[core] = tcb;
    for (size_t i = 0; i < sizeof(s.task); i++) {
      s.task[i] = tcb[task_name_offset + i];
    }
  }
  // On entry the interrupt saved the interrupted context on that task's stack and its address
  // in pxTopOfStack, the first member of the control block.
  const XtExcFrame *exc = *reinterpret_cast<const XtExcFrame *const *>(tcb);
  uint32_t depth = 0;
  if (esp_ptr_in_dram(exc)) {
    esp_backtrace_frame_t f = {};
    f.pc = exc->pc;
    f.sp = exc->a1;
    f.next_pc = exc->a0;
    f.exc_frame = exc;
    if (esp_stack_ptr_is_sane(f.sp)) {
      do {
        s.pc[depth++] = esp_cpu_process_stack_pc(f.pc);
      } while (depth < CORE_FRAMES && f.next_pc != 0 && esp_backtrace_get_next_frame(&f));
    }
  }
  s.depth = depth;
  // Component names are in flash, so only with the cache on.
  if (core == LOOP_CORE && cache_on) {
    esphome::Component *component = esphome::App.get_current_component();
    if (reinterpret_cast<uintptr_t>(component) != named_component) {
      named_component = reinterpret_cast<uintptr_t>(component);
      const char *name = component != nullptr ? LOG_STR_ARG(component->get_component_log_str()) : "none";
      size_t i = 0;
      for (; i < sizeof(loop_component) - 1 && name[i] != '\0'; i++) {
        loop_component[i] = name[i];
      }
      loop_component[i] = '\0';
    }
  }
  __asm__ __volatile__("" ::: "memory");
  s.magic = CORE_MAGIC;
}

static bool recorder_running = false;

inline void start_freeze_recorder() {
  if (recorder_running) {
    return;
  }
  const TaskHandle_t self = xTaskGetCurrentTaskHandle();
  task_name_offset = static_cast<size_t>(pcTaskGetName(self) - reinterpret_cast<const char *>(self));
  for (size_t core = 0; core < N_CORES; core++) {
    esp_register_freertos_tick_hook_for_cpu(tick_hook, core);
  }
  recorder_running = true;
}

// Called when an OTA update starts (ota: on_begin), so that a fault in the recorder could
// never block the update that fixes it.
inline void stop_freeze_recorder() {
  if (!recorder_running) {
    return;
  }
  for (size_t core = 0; core < N_CORES; core++) {
    esp_deregister_freertos_tick_hook_for_cpu(tick_hook, core);
  }
  recorder_running = false;
  // The last samples are from this moment, not from whatever resets the chip later (an OTA
  // takes many seconds). The delay lets a hook already running on the other CPU finish.
  vTaskDelay(pdMS_TO_TICKS(2));
  for (CoreSample &s : core_sample) {
    s.magic = 0;
  }
}

// ---------------------------------------------------------------------------------------------
// Stall sampler
// ---------------------------------------------------------------------------------------------

inline uint32_t now_ms() { return static_cast<uint32_t>(esp_timer_get_time() / 1000); }

// esp_timer task, once a second. Task context, so it keeps running when the watchdog
// interrupt does not, and may read the other tasks' control blocks.
inline void sampler_cb(void *) {
  const uint32_t now = now_ms();
  const uint32_t stalled = now - beat.loop_ms;
  if (stalled >= STALL_MS) {
    fill(stall, SOURCE_SAMPLER, now / 1000, stalled);
  }
}

// Main loop, once a second (interval: in the YAML). If the loop is running, a stall the
// sampler saw has ended: it was not a crash, so its record goes.
inline void loop_beat() {
  beat.loop_ms = now_ms();
  stall.magic = 0;
}

// esp_restart() runs this, so every restart the firmware asks for (OTA, restart button,
// reboot_timeout), but no panic or watchdog reset.
inline void on_restart() { restart_requested = RESTART_MAGIC; }

inline bool recorder_ready = false;  // set by init_recorder()
inline esp_timer_handle_t sampler_timer = nullptr;

// Starts or stops the stall sampler and the freeze recorder. Ignored before init_recorder(): the
// previous boot's records are not read yet, and recording would overwrite them.
inline void set_recording(bool on) {
  if (!recorder_ready) {
    return;
  }
  recording_flag = on ? RECORDING_MAGIC : 0;
  if (on) {
    if (sampler_timer != nullptr && !esp_timer_is_active(sampler_timer)) {
      beat.loop_ms = now_ms();
      esp_timer_start_periodic(sampler_timer, 1000000);
    }
    start_freeze_recorder();
  } else {
    if (sampler_timer != nullptr && esp_timer_is_active(sampler_timer)) {
      esp_timer_stop(sampler_timer);
    }
    stop_freeze_recorder();
    stall.magic = 0;
  }
}

// Call once from on_boot, after load_previous(). Records nothing until set_recording(true).
inline void init_recorder() {
  if (recorder_ready) {
    return;
  }
  recorder_ready = true;
  beat.loop_ms = now_ms();
  beat.magic = BEAT_MAGIC;
  if (esp_register_shutdown_handler(on_restart) != ESP_OK) {
    ESP_LOGW("wdt_forensics", "No free shutdown handler: a restart may be reported as a watchdog reset");
  }
  esp_timer_create_args_t args = {};
  args.callback = sampler_cb;
  args.name = "wdt_sample";
  args.dispatch_method = ESP_TIMER_TASK;
  if (esp_timer_create(&args, &sampler_timer) != ESP_OK) {
    sampler_timer = nullptr;
  }
}

// ---------------------------------------------------------------------------------------------
// Tests (buttons): the cases that cannot be provoked by blocking the loop
// ---------------------------------------------------------------------------------------------

// "Test Watchdog (sampler only)": restarts so that the next boot reads it as a task-watchdog
// reset although the watchdog interrupt never ran.
inline void restart_as_watchdog() {
  esp_reset_reason_set_hint(ESP_RST_TASK_WDT);
  esp_restart();
}

// Masks every interrupt level on the calling CPU, the interrupt watchdog's included.
static void IRAM_ATTR freeze_this_cpu(void *) {
  (void) XTOS_SET_INTLEVEL(15);
  for (;;) {
    __asm__ __volatile__("nop");
  }
}

// "Test Watchdog (freeze CPUs)": CPU0 stops first, CPU1 100 ms later. Neither can take the
// watchdog's interrupt, so the hardware resets the chip with an empty panic report.
inline void test_freeze_cpus() {
  esp_ipc_call(0, freeze_this_cpu, nullptr);
  esp_rom_delay_us(100000);
  freeze_this_cpu(nullptr);
}

// ---------------------------------------------------------------------------------------------
// Reports
// ---------------------------------------------------------------------------------------------

// The previous boot's records, copied out so the RTC ones can be consumed.
inline Record prev;
inline Beat prev_beat;
inline CoreSample prev_core[N_CORES];
inline char prev_loop_component[sizeof(loop_component)];
inline bool prev_was_task_wdt = false;
inline bool prev_was_watchdog = false;  // task, interrupt or RTC watchdog
inline bool prev_recording = false;     // the sampler and freeze recorder were on

// Call once from on_boot: copies the records and consumes them so they are reported once. The
// interrupt's record wins over the sampler's: it is the one taken at the moment of the watchdog.
inline void load_previous() {
  prev = (record.magic == RECORD_MAGIC || stall.magic != RECORD_MAGIC) ? record : stall;
  prev_beat = beat;
  record.magic = 0;
  stall.magic = 0;
  beat.magic = 0;
  prev.component[sizeof(prev.component) - 1] = '\0';
  for (size_t core = 0; core < N_CORES; core++) {
    prev_core[core] = core_sample[core];
    core_sample[core].magic = 0;
    prev_core[core].task[sizeof(prev_core[core].task) - 1] = '\0';
    if (prev_core[core].depth > CORE_FRAMES) {
      prev_core[core].depth = 0;
    }
  }
  for (size_t i = 0; i < sizeof(loop_component); i++) {
    prev_loop_component[i] = loop_component[i];
  }
  prev_loop_component[sizeof(prev_loop_component) - 1] = '\0';
  const esp_reset_reason_t reason = esp_reset_reason();
  prev_was_task_wdt = reason == ESP_RST_TASK_WDT;
  // A requested restart can end as an RTC watchdog reset instead of a software one (ESPHome's
  // debug component then still says "Reboot request from ..."). That is not a freeze.
  const bool requested = restart_requested == RESTART_MAGIC;
  restart_requested = 0;
  prev_recording = recording_flag == RECORDING_MAGIC;
  recording_flag = 0;
  prev_was_watchdog =
      prev_was_task_wdt || reason == ESP_RST_INT_WDT || (reason == ESP_RST_WDT && !requested);
}

// Why the task stacks of the last task-watchdog reset cannot be shown, or nullptr if they can.
inline const char *unavailable() {
  if (!prev_was_task_wdt) {
    return "n/a";
  }
  return prev.magic != RECORD_MAGIC ? "unknown (no record)" : nullptr;
}

inline void append_addresses(std::string &s, const uint32_t *pc, size_t count) {
  char buf[16];
  for (size_t i = 0; i < count; i++) {
    snprintf(buf, sizeof(buf), " 0x%08X", (unsigned) pc[i]);
    s += buf;
  }
}

// Why a trace is empty.
inline const char *trace_problem(uint8_t kind) {
  switch (kind) {
    case TRACE_NO_HANDLE:
      return "task not found";
    case TRACE_NO_SNAPSHOT:
      return "TCB unreadable";
    case TRACE_BAD_STACK:
      return "bad stack pointer";
    default:
      return "no frames";
  }
}

inline void clamp(std::string &s) {
  if (s.size() > MAX_STATE_LEN) {
    s.resize(MAX_STATE_LEN - 4);
    s += " ...";
  }
}

// For a report that has no data.
inline const char *no_record() {
  return prev_recording ? "unknown (no record)" : "not recorded (diagnostics were off)";
}

// Which CPU stopped first, from the two last ticks.
inline std::string freeze_summary() {
  const CoreSample &c0 = prev_core[0];
  const CoreSample &c1 = prev_core[1];
  if (c0.magic != CORE_MAGIC || c1.magic != CORE_MAGIC) {
    return no_record();
  }
  const int32_t lead_ms = static_cast<int32_t>((c1.tick_us - c0.tick_us) / 1000);  // > 0: CPU0 stopped first
  const uint32_t uptime_s = static_cast<uint32_t>((lead_ms > 0 ? c1.tick_us : c0.tick_us) / 1000000);
  char buf[200];
  if (lead_ms >= STOPPED_FIRST_MS || lead_ms <= -STOPPED_FIRST_MS) {
    const int first = lead_ms > 0 ? 0 : 1;
    snprintf(buf, sizeof(buf), "CPU%d stopped %dms before CPU%d (task %s%s); loop in %s, uptime %us", first,
             (int) (lead_ms > 0 ? lead_ms : -lead_ms), 1 - first, prev_core[first].task,
             prev_core[first].flash_busy ? ", flash busy" : "", prev_loop_component, (unsigned) uptime_s);
  } else {
    snprintf(buf, sizeof(buf), "both CPUs stopped together (CPU0 %s, CPU1 %s%s); loop in %s, uptime %us", c0.task,
             c1.task, (c0.flash_busy || c1.flash_busy) ? ", flash busy" : "", prev_loop_component,
             (unsigned) uptime_s);
  }
  std::string s(buf);
  clamp(s);
  return s;
}

// "n/a" unless the last reset was a watchdog. After a task watchdog, one of:
//   "<component> (uptime Ns)"                          the watchdog interrupt ran
//   "<component> (stalled Ns at uptime Ms, no watchdog interrupt)"
//                                                      only the sampler saw it
//   "unknown (no record; loop ran until uptime Ns, system until uptime Ms)"
//                                                      neither: the loop was not stalled for STALL_MS
//                                                      before the system stopped (about equal = all at once)
// After an interrupt (or RTC) watchdog, from the freeze recorder:
//   "CPU0 stopped 300ms before CPU1 (task X); loop in <component>, uptime Ns"
//   "both CPUs stopped together (CPU0 X, CPU1 Y); loop in <component>, uptime Ns"
inline std::string last_report() {
  if (!prev_was_watchdog) {
    return "n/a";
  }
  if (!prev_was_task_wdt) {
    return freeze_summary();
  }
  char buf[128];
  if (prev.magic == RECORD_MAGIC) {
    if (prev.source == SOURCE_SAMPLER) {
      snprintf(buf, sizeof(buf), "%s (stalled %us at uptime %us, no watchdog interrupt)", prev.component,
               (unsigned) (prev.stalled_ms / 1000), (unsigned) prev.uptime_s);
    } else {
      snprintf(buf, sizeof(buf), "%s (uptime %us)", prev.component, (unsigned) prev.uptime_s);
    }
    return std::string(buf);
  }
  if (!prev_recording || prev_beat.magic != BEAT_MAGIC) {
    return no_record();
  }
  uint32_t system_s = 0;
  for (const CoreSample &c : prev_core) {
    if (c.magic == CORE_MAGIC && c.tick_us / 1000000 > system_s) {
      system_s = static_cast<uint32_t>(c.tick_us / 1000000);
    }
  }
  snprintf(buf, sizeof(buf), "unknown (no record; loop ran until uptime %us, system until uptime %us)",
           (unsigned) (prev_beat.loop_ms / 1000), (unsigned) system_s);
  return std::string(buf);
}

// "elf=<id> stack: 0x... 0x..." : where loopTask was waiting, top frame first.
inline std::string loop_trace() {
  if (const char *none = unavailable()) {
    return none;
  }
  const Trace &t = prev.task[0];
  if (t.depth == 0) {
    return std::string("no loopTask stack (") + trace_problem(t.kind) + ")";
  }
  char elf[9] = "";
  esp_app_get_elf_sha256(elf, sizeof(elf));
  std::string s = std::string("elf=") + elf + " stack:";
  append_addresses(s, t.pc, t.depth);
  clamp(s);
  return s;
}

// "BTC_TASK: 0x... | BTU_TASK: 0x..." for tasks first..last (indices into TASK_NAMES): where
// those Bluetooth tasks were waiting. Two sensors are needed: six frames each for all four
// tasks would not fit in a 255-character Home Assistant state.
inline std::string task_traces(size_t first, size_t last) {
  if (const char *none = unavailable()) {
    return none;
  }
  std::string s;
  for (size_t i = first; i <= last && i < N_TASKS; i++) {
    const Trace &t = prev.task[i];
    if (!s.empty()) {
      s += " | ";
    }
    s += TASK_NAMES[i];
    s += ":";
    if (t.depth == 0) {
      s += " none (";  // say why, instead of leaving an empty sensor to guess from
      s += trace_problem(t.kind);
      s += ")";
    } else {
      append_addresses(s, t.pc, t.depth < BT_FRAMES ? t.depth : BT_FRAMES);
    }
  }
  clamp(s);
  return s;
}

// "elf=<id> uptime 12.345s task loopTask: 0x... 0x..." : what that CPU ran at its last tick
// before a watchdog reset, innermost frame first.
inline std::string core_trace(size_t core) {
  if (!prev_was_watchdog) {
    return "n/a";
  }
  const CoreSample &c = prev_core[core];
  if (c.magic != CORE_MAGIC) {
    return no_record();
  }
  char elf[9] = "";
  esp_app_get_elf_sha256(elf, sizeof(elf));
  const uint64_t ms = static_cast<uint64_t>(c.tick_us) / 1000;
  char buf[96];
  snprintf(buf, sizeof(buf), "elf=%s uptime %u.%03us%s task %s:", elf, (unsigned) (ms / 1000), (unsigned) (ms % 1000),
           c.flash_busy ? " flash busy" : "", c.task);
  std::string s(buf);
  if (c.depth == 0) {
    s += " no stack";
  }
  append_addresses(s, c.pc, c.depth);
  clamp(s);
  return s;
}

}  // namespace wdt_forensics

// Runs in interrupt context: no logging, heap allocation or locks here.
extern "C" void esp_task_wdt_isr_user_handler(void) {
  wdt_forensics::fill(wdt_forensics::record, wdt_forensics::SOURCE_ISR, esphome::millis() / 1000, 0);
}
#endif  // USE_ESP32
