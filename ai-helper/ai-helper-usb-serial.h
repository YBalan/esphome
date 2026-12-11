#pragma once

// Line protocol over the ESP32-C3 USB Serial/JTAG port (a COM port on the PC), used by the agent hooks
// instead of the WiFi webhook. See ai-helper-usb-serial.yaml for the command dispatch.
//
// RX: the logger (hardware_uart: USB_SERIAL_JTAG, the ESP32-C3 default) installs the usb_serial_jtag
//     driver with a 512-byte RX ring buffer; this header only reads from it, the same way ESPHome's
//     improv_serial component does. Do not enable improv_serial next to it: both would consume the bytes.
// TX: every reply starts with '@', so the host can tell replies from the ESPHome log lines that share the port.
//
// Host -> device, one command per line (CR, LF or CRLF), verbs are case-insensitive:
//   idle | reasoning | done | need_user_action | allow_action | custom1 | custom2
//   usage <0-100>        remaining plan usage, %
//   source <text>        which tool drives the gauge
//   get                  current status
//   ping                 liveness check
// Device -> host:
//   @ok <verb>   @err <reason>   @status <Option>   @pong <uptime seconds>

#include "esphome/core/defines.h"

#ifndef USE_LOGGER_UART_SELECTION_USB_SERIAL_JTAG
#error "ai-helper-usb-serial needs logger: hardware_uart: USB_SERIAL_JTAG (and a baud_rate above 0)"
#endif

#include <cctype>
#include <cstdint>
#include <string>

#include <driver/usb_serial_jtag.h>
#include "freertos/FreeRTOS.h"

#include "ai-helper-semaphore.h"

namespace ai_helper {
namespace usb_serial {

constexpr size_t MAX_LINE = 64;

struct Command {
  std::string verb;  // lower-case first word
  std::string arg;   // rest of the line, trimmed
};

// Collects bytes from the RX ring buffer without blocking. Returns true once per complete line.
// A line longer than MAX_LINE is discarded whole, never half-executed.
inline bool poll_line(std::string &line) {
  // read_bytes() dereferences the driver without a NULL check: it crashes if the logger did not install it
  // (logger baud_rate: 0 or another hardware_uart).
  if (!usb_serial_jtag_is_driver_installed()) {
    return false;
  }

  static std::string pending;
  static bool overflow = false;
  uint8_t byte;
  while (usb_serial_jtag_read_bytes(&byte, 1, 0) == 1) {
    if (byte == '\r' || byte == '\n') {
      const bool complete = !overflow && !pending.empty();
      if (complete) {
        line = pending;
      }
      pending.clear();
      overflow = false;
      if (complete) {
        return true;
      }
      continue;
    }
    if (overflow) {
      continue;
    }
    if (pending.size() >= MAX_LINE) {
      overflow = true;
      continue;
    }
    pending.push_back((char) byte);
  }
  return false;
}

inline Command parse(const std::string &line) {
  Command cmd;
  const size_t space = line.find(' ');
  cmd.verb = line.substr(0, space);
  for (auto &c : cmd.verb) {
    c = (char) std::tolower((unsigned char) c);
  }
  if (space != std::string::npos) {
    const size_t start = line.find_first_not_of(' ', space);
    cmd.arg = start == std::string::npos ? "" : line.substr(start);
  }
  return cmd;
}

// Short timeout: when no program has the COM port open the data is dropped instead of stalling the loop.
inline void reply(const std::string &text) {
  if (!usb_serial_jtag_is_driver_installed()) {
    return;
  }
  const std::string out = "@" + text + "\n";
  usb_serial_jtag_write_bytes(out.data(), out.size(), 20 / portTICK_PERIOD_MS);
}

// Verb -> option of the AI Status select, nullptr when the verb is not a status.
inline const char *status_option_for(const std::string &verb) {
  if (verb == "idle") return AI_SEM_STATUS_IDLE;
  if (verb == "reasoning") return AI_SEM_STATUS_REASONING;
  if (verb == "done") return AI_SEM_STATUS_DONE;
  if (verb == "need_user_action") return AI_SEM_STATUS_NEED_USER_ACTION;
  if (verb == "allow_action") return AI_SEM_STATUS_ALLOW_ACTION;
  if (verb == "custom1") return AI_SEM_STATUS_CUSTOM1;
  if (verb == "custom2") return AI_SEM_STATUS_CUSTOM2;
  return nullptr;
}

}  // namespace usb_serial
}  // namespace ai_helper
