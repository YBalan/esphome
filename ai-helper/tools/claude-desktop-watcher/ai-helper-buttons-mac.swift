// Button names of the Claude desktop window on macOS (Accessibility API), for ai-helper-desktop-watch.ps1: one line per
// poll, names separated by tabs, or "!noapp" / "!unreadable" / "!untrusted". Only button names are read.
// Compiled by install-desktop-watcher.ps1: swiftc -O -o ai-helper-buttons-mac ai-helper-buttons-mac.swift
import Cocoa
import ApplicationServices

let poll = Double(CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "700") ?? 700
let wanted = CommandLine.arguments.count > 2 ? CommandLine.arguments.dropFirst(2).map { $0.lowercased() } : ["claude"]

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func walk(_ element: AXUIElement, _ names: inout [String], _ depth: Int) {
    if depth > 80 || names.count > 2000 { return }
    if (attribute(element, kAXRoleAttribute) as? String) == (kAXButtonRole as String) {
        // Electron puts an aria-label into the description and visible text into the title
        var name = (attribute(element, kAXTitleAttribute) as? String) ?? ""
        if name.isEmpty { name = (attribute(element, kAXDescriptionAttribute) as? String) ?? "" }
        name = name.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        if !name.isEmpty { names.append(name) }
    }
    if let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] {
        for child in children { walk(child, &names, depth + 1) }
    }
}

func read() -> String {
    let apps = NSWorkspace.shared.runningApplications.filter {
        wanted.contains(($0.localizedName ?? "").lowercased())
            || (wanted.contains("claude") && $0.bundleIdentifier == "com.anthropic.claudefordesktop")
    }
    if apps.isEmpty { return "!noapp" }
    var names: [String] = []
    for app in apps {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        // Electron builds its accessibility tree only when asked to
        AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if let windows = attribute(element, kAXWindowsAttribute) as? [AXUIElement] {
            for window in windows { walk(window, &names, 0) }
        }
    }
    return names.isEmpty ? "!unreadable" : names.joined(separator: "\t")
}

// asks macOS to show the permission prompt once
_ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
signal(SIGPIPE, SIG_DFL)
while true {
    print(AXIsProcessTrusted() ? read() : "!untrusted")
    fflush(stdout)
    // the list of running applications is only refreshed while the run loop runs
    RunLoop.current.run(until: Date(timeIntervalSinceNow: poll / 1000))
}
