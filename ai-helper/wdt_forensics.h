#pragma once

#ifdef USE_ESP32
#include <esp_app_desc.h>
#include <esp_attr.h>
#include <esp_cpu_utils.h>
#include <esp_debug_helpers.h>
#include <esp_memory_utils.h>
#include <esp_system.h>
#include <esp_task_wdt.h>
#include <esp_timer.h>
#include <esp_private/system_internal.h>
#include <esp_private/freertos_debug.h>
#include <freertos/FreeRTOS.h>
#include <freertos/task.h>
#include <xtensa_context.h>

// Task-watchdog forensics. The production unit has no serial access, so the
// panic text printed when the 30 s task watchdog fires is lost. IDF calls
// esp_task_wdt_isr_user_handler() from the watchdog interrupt just before it
// panics. There we save into RTC no-init memory, which survives the reset:
//  - the ESPHome component the main loop was running (the one it is stuck in)
//    plus uptime, and
//  - the saved call stack of loopTask and of the network tasks (this device has
//    no Bluetooth). The panic backtrace ESPHome records belongs to whatever was
//    running on the crashed core (usually the idle task), not to the task that
//    stopped feeding the watchdog; this is the stack of the task that is
//    actually stuck, e.g. a socket call waiting on the lwIP task.
// On the next boot load_previous() reads the record and last_report(),
// loop_trace() and task_traces() turn it into text for the "Last Watchdog*"
// text sensors. Decode the addresses with decode_panic.py (loop_trace() starts with
// the elf= id so the right ELF is picked from elf-archive/).
//
// The interrupt is not a given: IDF's second watchdog stage resets the chip when the interrupt
// is not serviced, and that reset is reported as "task watchdog" too, with no record and
// no panic. So a second source does not depend on the interrupt: sampler_cb() runs every
// second in the esp_timer task and, once the main loop has not run for STALL_MS, keeps the
// same record (component, loopTask and network stacks) in a separate RTC slot. The loop
// clears that slot every time it runs (loop_beat()), so only a loop that never came back
// leaves one. When there is no record at all, the last time the loop and the esp_timer
// task ran is kept (Beat): about equal means the whole system stopped at once (power,
// flash, CPU), far apart means only the loop was stuck for less than STALL_MS.
//
// Limits: covers the *task* watchdog only (not the interrupt watchdog). ESPHome
// never clears its "current component", so if the loop was starved rather than
// blocked, the component shown is just the last one it started. The saved stack is
// where a task last gave up the CPU: exact for a task that is waiting (the top
// frames are then a kernel wait such as vTaskDelay / xQueueReceive),
// but only as old as the last context switch for a task that was running on the
// other core when the interrupt fired. (Checked on the device: a task blocked in
// vTaskDelay is saved as an interrupt-style frame, so the frame type says nothing
// about whether it was waiting; read the top frames.)
//
// Include this file once (esphome: includes:). It defines a global C symbol, so
// including it from a second translation unit would be a duplicate definition.
namespace wdt_forensics {

constexpr uint32_t RECORD_MAGIC = 0x57444734;  // "WDG4"
constexpr uint32_t BEAT_MAGIC = 0x42454154;    // "BEAT"
constexpr uint32_t STALL_MS = 10000;           // the sampler records a main loop that has been silent this long
constexpr size_t N_TASKS = 4;                  // loopTask + the network tasks
constexpr size_t LOOP_FRAMES = 16;             // loopTask: the stack that shows where it waits
constexpr size_t OTHER_FRAMES = 6;             // other tasks: wait primitive and who called it
constexpr size_t MAX_STATE_LEN = 250;          // Home Assistant drops states longer than 255
// Tasks to capture: loopTask first, then lwIP ("tiT"), WiFi and the web_server's HTTP server.
// Keep N_TASKS and the task_traces() call (ai-helper-crashdiag.yaml) in step.
constexpr const char *TASK_NAMES[N_TASKS] = {"loopTask", "tiT", "wifi", "httpd"};

// Outcome of capturing one task, kept so an empty trace explains itself.
enum : uint8_t {
  TRACE_NO_HANDLE = 0,    // the task was not found (does not exist yet)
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
  uint32_t sys_ms;   // last run of the esp_timer task: the system was alive
  uint32_t loop_ms;  // last run of the main loop
};

// Not initialised at boot: keeps its contents across software/watchdog resets.
static RTC_NOINIT_ATTR Record record;  // from the watchdog interrupt
static RTC_NOINIT_ATTR Record stall;   // from the sampler; a separate slot so the two never mix
static RTC_NOINIT_ATTR Beat beat;

// Task handles, looked up from task context: the watchdog interrupt must not search the
// task lists. nullptr while a task does not exist.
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
    capture_task(r.task[n], handles[n], n == 0 ? LOOP_FRAMES : OTHER_FRAMES);
  }
  r.magic = RECORD_MAGIC;
}

inline uint32_t now_ms() { return static_cast<uint32_t>(esp_timer_get_time() / 1000); }

// esp_timer task, once a second. Task context, so it keeps running when the watchdog
// interrupt does not, and may read the other tasks' control blocks.
inline void sampler_cb(void *) {
  const uint32_t now = now_ms();
  beat.sys_ms = now;
  const uint32_t stalled = now - beat.loop_ms;
  if (stalled >= STALL_MS) {
    fill(stall, SOURCE_SAMPLER, now / 1000, stalled);
  }
}

// Main loop, once a second (interval in ai-helper-crashdiag.yaml). If the loop is running, a
// stall the sampler saw has ended: it was not a crash, so its record goes.
inline void loop_beat() {
  beat.loop_ms = now_ms();
  stall.magic = 0;
}

// Call once from on_boot, after load_previous().
inline void start_sampler() {
  static esp_timer_handle_t timer = nullptr;
  if (timer != nullptr) {
    return;
  }
  beat.sys_ms = beat.loop_ms = now_ms();
  beat.magic = BEAT_MAGIC;
  esp_timer_create_args_t args = {};
  args.callback = sampler_cb;
  args.name = "wdt_sample";
  args.dispatch_method = ESP_TIMER_TASK;
  if (esp_timer_create(&args, &timer) == ESP_OK) {
    esp_timer_start_periodic(timer, 1000000);
  }
}

// Test helper (the "Test Watchdog (sampler only)" button): restarts so that the next boot
// reads it as a task-watchdog reset although the watchdog interrupt never ran, which is
// the case the sampler exists for and cannot be provoked on purpose.
inline void restart_as_watchdog() {
  esp_reset_reason_set_hint(ESP_RST_TASK_WDT);
  esp_restart();
}

// The previous boot's record, copied out so the RTC record can be consumed.
inline Record prev;
inline Beat prev_beat;
inline bool prev_was_wdt = false;

// Call once from on_boot: copies the record and consumes it so it is reported once. The
// interrupt's record wins: it is the one taken at the moment of the watchdog.
inline void load_previous() {
  prev = (record.magic == RECORD_MAGIC || stall.magic != RECORD_MAGIC) ? record : stall;
  prev_beat = beat;
  record.magic = 0;
  stall.magic = 0;
  beat.magic = 0;
  prev.component[sizeof(prev.component) - 1] = '\0';
  prev_was_wdt = esp_reset_reason() == ESP_RST_TASK_WDT;
}

inline const char *unavailable() {
  if (!prev_was_wdt) {
    return "n/a";
  }
  return prev.magic != RECORD_MAGIC ? "unknown (no record)" : nullptr;
}

inline void append_frames(std::string &s, const Trace &t, size_t limit) {
  char buf[16];
  for (size_t i = 0; i < t.depth && i < limit; i++) {
    snprintf(buf, sizeof(buf), " 0x%08X", (unsigned) t.pc[i]);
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

// After a task-watchdog reset, one of:
//   "<component> (uptime Ns)"                          the watchdog interrupt ran
//   "<component> (stalled Ns at uptime Ms, no watchdog interrupt)"
//                                                      only the sampler saw it: the interrupt never ran
//   "unknown (no record; loop ran until uptime Ns, system until uptime Ms)"
//                                                      neither: the loop was not stalled for STALL_MS
//                                                      before the system stopped (about equal = all at once)
inline std::string last_report() {
  if (!prev_was_wdt) {
    return "n/a";
  }
  char buf[128];
  if (prev.magic == RECORD_MAGIC) {
    if (prev.source == SOURCE_SAMPLER) {
      snprintf(buf, sizeof(buf), "%s (stalled %us at uptime %us, no watchdog interrupt)", prev.component,
               (unsigned) (prev.stalled_ms / 1000), (unsigned) prev.uptime_s);
    } else {
      snprintf(buf, sizeof(buf), "%s (uptime %us)", prev.component, (unsigned) prev.uptime_s);
    }
  } else if (prev_beat.magic == BEAT_MAGIC) {
    snprintf(buf, sizeof(buf), "unknown (no record; loop ran until uptime %us, system until uptime %us)",
             (unsigned) (prev_beat.loop_ms / 1000), (unsigned) (prev_beat.sys_ms / 1000));
  } else {
    return "unknown (no record)";
  }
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
  append_frames(s, t, LOOP_FRAMES);
  clamp(s);
  return s;
}

// "tiT: 0x... | wifi: 0x..." for tasks first..last (indices into TASK_NAMES): where those
// tasks were waiting. Six frames each for three tasks fits in a 255-character HA state.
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
      append_frames(s, t, OTHER_FRAMES);
    }
  }
  clamp(s);
  return s;
}

}  // namespace wdt_forensics

// Runs in interrupt context: no logging, heap allocation or locks here.
extern "C" void esp_task_wdt_isr_user_handler(void) {
  wdt_forensics::fill(wdt_forensics::record, wdt_forensics::SOURCE_ISR, esphome::millis() / 1000, 0);
}
#endif  // USE_ESP32
