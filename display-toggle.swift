#!/usr/bin/env swift
// display_toggle.swift
// Compile: swiftc display-toggle.swift -o display_toggle
// Usage:   ./display_toggle off | on [display-id] | status

import CoreGraphics
import Darwin   // dlopen / dlsym
import Foundation

// ── Load private display-enable API at runtime ───────────────────────────────
// CoreDisplay_Display_SetUserEnabled is no longer exported on current macOS.
// CGSConfigureDisplayEnabled is re-exported by CoreGraphics from SkyLight.

private typealias ConfigureDisplayEnabledFn = @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, UInt32) -> CGError

private func lastDLError() -> String {
    guard let err = dlerror() else { return "unknown dlerror" }
    return String(cString: err)
}

private func loadConfigureDisplayEnabled() -> ConfigureDisplayEnabledFn {
    let candidates = [
        ("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", "CGSConfigureDisplayEnabled"),
        ("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", "SLSConfigureDisplayEnabled"),
    ]

    for (path, symbol) in candidates {
        guard let handle = dlopen(path, RTLD_LAZY | RTLD_GLOBAL) else { continue }
        if let sym = dlsym(handle, symbol) {
            return unsafeBitCast(sym, to: ConfigureDisplayEnabledFn.self)
        }
    }

    fputs("❌  Symbol CGSConfigureDisplayEnabled/SLSConfigureDisplayEnabled not found: \(lastDLError())\n", stderr)
    exit(1)
}

private let ConfigureDisplayEnabled = loadConfigureDisplayEnabled()

private func setDisplayEnabled(_ display: CGDirectDisplayID, _ enabled: Bool) {
    var config: CGDisplayConfigRef?
    let beginErr = CGBeginDisplayConfiguration(&config)
    guard beginErr == .success else {
        fputs("❌  CGBeginDisplayConfiguration failed: CGError \(beginErr.rawValue)\n", stderr)
        exit(1)
    }

    let stageErr = ConfigureDisplayEnabled(config, display, enabled ? 1 : 0)
    guard stageErr == .success else {
        CGCancelDisplayConfiguration(config)
        fputs("❌  CGSConfigureDisplayEnabled failed: CGError \(stageErr.rawValue)\n", stderr)
        exit(1)
    }

    let completeErr = CGCompleteDisplayConfiguration(config, .forSession)
    guard completeErr == .success else {
        fputs("❌  CGCompleteDisplayConfiguration failed: CGError \(completeErr.rawValue)\n", stderr)
        exit(1)
    }
}

// ── Helpers ───────────────────────────────────────────────────────────────────

private let displayIDStoreURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".display_toggle_builtin_id")

/// The built-in display can disappear from both active and online lists after
/// CGSConfigureDisplayEnabled disables it, so persist its ID while it is visible.
func findBuiltInDisplay() -> CGDirectDisplayID? {
    var count: UInt32 = 0
    CGGetOnlineDisplayList(0, nil, &count)
    guard count > 0 else { return nil }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    CGGetOnlineDisplayList(count, &ids, &count)
    return ids.first { CGDisplayIsBuiltin($0) != 0 }
}

func saveBuiltInDisplayID(_ display: CGDirectDisplayID) {
    try? "\(display)\n".write(to: displayIDStoreURL, atomically: true, encoding: .utf8)
}

func loadSavedBuiltInDisplayID() -> CGDirectDisplayID? {
    guard let contents = try? String(contentsOf: displayIDStoreURL, encoding: .utf8) else {
        return nil
    }
    return UInt32(contents.trimmingCharacters(in: .whitespacesAndNewlines))
}

func commandLineDisplayOverride() -> CGDirectDisplayID? {
    guard CommandLine.arguments.count > 2 else { return nil }
    return UInt32(CommandLine.arguments[2])
}

func resolveBuiltInDisplay(allowDisconnectedFallback: Bool, allowDefaultFallback: Bool) -> (id: CGDirectDisplayID, usedFallback: Bool)? {
    if let override = commandLineDisplayOverride() {
        return (override, true)
    }

    if let online = findBuiltInDisplay() {
        saveBuiltInDisplayID(online)
        return (online, false)
    }

    guard allowDisconnectedFallback else { return nil }

    if let saved = loadSavedBuiltInDisplayID() {
        return (saved, true)
    }

    // Common built-in panel ID on MacBook Pro. This lets `on` recover even if
    // the first run of the fixed tool happens after the display was disabled.
    return allowDefaultFallback ? (1, true) : nil
}

func activeDisplays() -> [CGDirectDisplayID] {
    var count: UInt32 = 0
    CGGetActiveDisplayList(0, nil, &count)
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    CGGetActiveDisplayList(count, &ids, &count)
    return ids
}

func isActive(_ display: CGDirectDisplayID) -> Bool {
    activeDisplays().contains(display)
}

func hasActiveExternalDisplay(excluding display: CGDirectDisplayID) -> Bool {
    activeDisplays().contains { $0 != display && CGDisplayIsBuiltin($0) == 0 }
}

// ── Main ──────────────────────────────────────────────────────────────────────

let cmd = CommandLine.arguments.count > 1 ? CommandLine.arguments[1].lowercased() : "status"
let allowFallback = cmd == "on" || cmd == "status"
let resolvedDisplay = resolveBuiltInDisplay(
    allowDisconnectedFallback: allowFallback,
    allowDefaultFallback: allowFallback
)

guard let resolvedDisplay else {
    fputs("❌  No built-in display found. If it is currently off, try: display_toggle on 1\n", stderr)
    exit(1)
}

let display = resolvedDisplay.id

switch cmd {

case "off":
    guard isActive(display) else {
        print("ℹ️  Built-in display is already off (ID \(display)).")
        exit(0)
    }
    guard hasActiveExternalDisplay(excluding: display) else {
        fputs("⚠️  No active external display detected — refusing to disable built-in to avoid a blackout.\n", stderr)
        exit(1)
    }
    saveBuiltInDisplayID(display)
    print("🔌  Disconnecting built-in display (ID \(display))…")
    setDisplayEnabled(display, false)
    print("✅  Done. Windows should have moved to your external display.")

case "on":
    guard !isActive(display) else {
        print("ℹ️  Built-in display is already on (ID \(display)).")
        exit(0)
    }
    if resolvedDisplay.usedFallback {
        print("ℹ️  Built-in display is offline; trying display ID \(display).")
    }
    print("🔌  Reconnecting built-in display (ID \(display))…")
    setDisplayEnabled(display, true)
    print("✅  Done.")

case "status":
    let state = isActive(display) ? "ON  (active)" : "OFF (disconnected)"
    print("Built-in display  ID \(display): \(state)")

default:
    print("""
    Usage: display_toggle <command>

      off     — true disconnect (macOS moves windows to external display)
      on [id] — reconnect; uses saved display ID, then ID 1, if offline
      status  — show  waurrent state
    """)
    exit(1)
}
