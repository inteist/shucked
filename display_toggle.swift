#!/usr/bin/env swift
// display-toggle.swift
// Compile: swiftc display-toggle.swift -o display_toggle
// Usage:   ./display_toggle [toggle|on|off|status] [--display-id <id>]

import CoreGraphics
import Darwin   // dlopen / dlsym
import Foundation

private let toolName = "display_toggle"
private let toolVersion = "0.0.1"

// ── CLI ──────────────────────────────────────────────────────────────────────

private enum Command: String {
    case toggle
    case on
    case off
    case status
}

private enum CLIError: Error, CustomStringConvertible {
    case unknownOption(String)
    case missingValue(String)
    case invalidDisplayID(String)
    case duplicateDisplayID(existing: CGDirectDisplayID, new: CGDirectDisplayID)
    case unknownCommand(String)
    case tooManyArguments([String])

    var description: String {
        switch self {
        case .unknownOption(let option):
            return "unknown option '\(option)'"
        case .missingValue(let option):
            return "missing value for '\(option)'"
        case .invalidDisplayID(let value):
            return "invalid display ID '\(value)' (expected a positive integer)"
        case .duplicateDisplayID(let existing, let new):
            return "display ID specified more than once (\(existing) and \(new))"
        case .unknownCommand(let command):
            return "unknown command '\(command)'"
        case .tooManyArguments(let args):
            return "too many arguments: \(args.joined(separator: " "))"
        }
    }
}

private struct CLIOptions {
    var command: Command = .toggle
    var displayIDOverride: CGDirectDisplayID?
    var showHelp = false
    var showUsage = false
    var showVersion = false
}

private var executableName: String {
    let invoked = CommandLine.arguments.first ?? toolName
    let name = URL(fileURLWithPath: invoked).lastPathComponent
    return name.isEmpty ? toolName : name
}

private func parseDisplayID(_ value: String) throws -> CGDirectDisplayID {
    guard let id = UInt32(value), id > 0 else {
        throw CLIError.invalidDisplayID(value)
    }
    return id
}

private func setDisplayIDOverride(_ value: String, on options: inout CLIOptions) throws {
    let id = try parseDisplayID(value)
    if let existing = options.displayIDOverride, existing != id {
        throw CLIError.duplicateDisplayID(existing: existing, new: id)
    }
    options.displayIDOverride = id
}

private func parseArguments(_ arguments: [String]) throws -> CLIOptions {
    var options = CLIOptions()
    var positionals: [String] = []
    var index = 0

    while index < arguments.count {
        let argument = arguments[index]

        switch argument {
        case "--":
            if index + 1 < arguments.count {
                positionals.append(contentsOf: arguments[(index + 1)...])
            }
            index = arguments.count
            continue
        case "-h", "--help":
            options.showHelp = true
        case "--usage":
            options.showUsage = true
        case "-v", "--version":
            options.showVersion = true
        case "-d", "--display-id":
            index += 1
            guard index < arguments.count else { throw CLIError.missingValue(argument) }
            try setDisplayIDOverride(arguments[index], on: &options)
        default:
            if argument.hasPrefix("--display-id=") {
                let value = String(argument.dropFirst("--display-id=".count))
                guard !value.isEmpty else { throw CLIError.missingValue("--display-id") }
                try setDisplayIDOverride(value, on: &options)
            } else if argument.hasPrefix("-") {
                throw CLIError.unknownOption(argument)
            } else {
                positionals.append(argument)
            }
        }

        index += 1
    }

    // `--help`, `--usage`, and `--version` should be cheap and should not fail
    // because of an otherwise missing or experimental command topic.
    if options.showHelp || options.showUsage || options.showVersion {
        if let first = positionals.first,
           let command = Command(rawValue: first.lowercased()) {
            options.command = command
        }
        if positionals.first?.lowercased() == "help" {
            options.showHelp = true
        }
        return options
    }

    guard let first = positionals.first else {
        return options // Default command is `toggle`.
    }

    let normalized = first.lowercased()
    if normalized == "help" {
        options.showHelp = true
        return options
    }
    if normalized == "usage" {
        options.showUsage = true
        return options
    }
    if normalized == "version" {
        options.showVersion = true
        return options
    }

    guard let command = Command(rawValue: normalized) else {
        throw CLIError.unknownCommand(first)
    }
    options.command = command

    let remaining = Array(positionals.dropFirst())
    guard remaining.count <= 1 else {
        throw CLIError.tooManyArguments(remaining)
    }
    if let displayID = remaining.first {
        try setDisplayIDOverride(displayID, on: &options)
    }

    return options
}

private func shortUsage(_ executable: String) -> String {
    """
    Usage:
      \(executable) [toggle|on|off|status] [--display-id <id>]
      \(executable) <command> [display-id]
      \(executable) --help
      \(executable) --usage
      \(executable) --version
    """
}

private func helpText(_ executable: String) -> String {
    """
    \(toolName) \(toolVersion)

    Toggle the Mac built-in display using macOS display-configuration APIs.

    USAGE:
      \(executable) [COMMAND] [OPTIONS]
      \(executable) <COMMAND> [DISPLAY_ID]

    COMMANDS:
      toggle    Toggle the built-in display. This is the default when no command is provided.
      on        Reconnect the built-in display.
      off       Disconnect the built-in display. Refuses to run unless an external display is active.
      status    Print the current built-in display state.
      help      Show this help text.
      usage     Show concise usage and exit.
      version   Show version information and exit.

    OPTIONS:
      -d, --display-id <id>    Override the built-in display ID.
      -h, --help               Show this help text and exit.
          --usage              Show concise usage and exit.
      -V, --version            Show version information and exit.

    EXAMPLES:
      \(executable)                 Toggle the built-in display.
      \(executable) status          Show whether the built-in display is active.
      \(executable) off             Disconnect the built-in display.
      \(executable) on              Reconnect the built-in display.
      \(executable) on 1            Reconnect using display ID 1.
      \(executable) -d 1 toggle     Toggle using display ID 1.

    EXIT STATUS:
      0  Success, help, usage, or version output.
      1  Display operation failed or was refused for safety.
      2  Invalid command-line usage.

    NOTES:
      The built-in display can disappear from macOS display lists while disabled.
      This tool saves the last visible built-in display ID in ~/.display_toggle_builtin_id
      and falls back to display ID 1 for recovery when no saved ID exists.
    """
}

private func printError(_ message: String) {
    fputs("\(message)\n", stderr)
}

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

    printError("❌  Symbol CGSConfigureDisplayEnabled/SLSConfigureDisplayEnabled not found: \(lastDLError())")
    exit(1)
}

private let configureDisplayEnabled: ConfigureDisplayEnabledFn = loadConfigureDisplayEnabled()

private func setDisplayEnabled(_ display: CGDirectDisplayID, _ enabled: Bool) {
    var config: CGDisplayConfigRef?
    let beginErr = CGBeginDisplayConfiguration(&config)
    guard beginErr == .success else {
        printError("❌  CGBeginDisplayConfiguration failed: CGError \(beginErr.rawValue)")
        exit(1)
    }

    let stageErr = configureDisplayEnabled(config, display, enabled ? 1 : 0)
    guard stageErr == .success else {
        CGCancelDisplayConfiguration(config)
        printError("❌  CGSConfigureDisplayEnabled failed: CGError \(stageErr.rawValue)")
        exit(1)
    }

    let completeErr = CGCompleteDisplayConfiguration(config, .forSession)
    guard completeErr == .success else {
        printError("❌  CGCompleteDisplayConfiguration failed: CGError \(completeErr.rawValue)")
        exit(1)
    }
}

// ── Display helpers ──────────────────────────────────────────────────────────

private let displayIDStoreURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".display_toggle_builtin_id")

private enum DisplayIDSource {
    case override
    case online
    case saved
    case defaultFallback
}

private struct ResolvedDisplay {
    let id: CGDirectDisplayID
    let source: DisplayIDSource

    var usedFallback: Bool {
        source != .online
    }
}

/// The built-in display can disappear from both active and online lists after
/// CGSConfigureDisplayEnabled disables it, so persist its ID while it is visible.
private func findBuiltInDisplay() -> CGDirectDisplayID? {
    var count: UInt32 = 0
    CGGetOnlineDisplayList(0, nil, &count)
    guard count > 0 else { return nil }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    CGGetOnlineDisplayList(count, &ids, &count)
    return ids.first { CGDisplayIsBuiltin($0) != 0 }
}

private func saveBuiltInDisplayID(_ display: CGDirectDisplayID) {
    try? "\(display)\n".write(to: displayIDStoreURL, atomically: true, encoding: .utf8)
}

private func loadSavedBuiltInDisplayID() -> CGDirectDisplayID? {
    guard let contents = try? String(contentsOf: displayIDStoreURL, encoding: .utf8) else {
        return nil
    }
    return UInt32(contents.trimmingCharacters(in: .whitespacesAndNewlines))
}

private func resolveBuiltInDisplay(
    displayOverride: CGDirectDisplayID?,
    allowDisconnectedFallback: Bool,
    allowDefaultFallback: Bool
) -> ResolvedDisplay? {
    if let override = displayOverride {
        return ResolvedDisplay(id: override, source: .override)
    }

    if let online = findBuiltInDisplay() {
        saveBuiltInDisplayID(online)
        return ResolvedDisplay(id: online, source: .online)
    }

    guard allowDisconnectedFallback else { return nil }

    if let saved = loadSavedBuiltInDisplayID() {
        return ResolvedDisplay(id: saved, source: .saved)
    }

    // Common built-in panel ID on MacBook Pro. This lets `on`/`toggle` recover
    // even if the first run of the fixed tool happens after the display was disabled.
    return allowDefaultFallback ? ResolvedDisplay(id: 1, source: .defaultFallback) : nil
}

private func activeDisplays() -> [CGDirectDisplayID] {
    var count: UInt32 = 0
    CGGetActiveDisplayList(0, nil, &count)
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    CGGetActiveDisplayList(count, &ids, &count)
    return ids
}

private func isActive(_ display: CGDirectDisplayID) -> Bool {
    activeDisplays().contains(display)
}

private func hasActiveExternalDisplay(excluding display: CGDirectDisplayID) -> Bool {
    activeDisplays().contains { $0 != display && CGDisplayIsBuiltin($0) == 0 }
}

private func sourceDescription(_ source: DisplayIDSource) -> String {
    switch source {
    case .override:
        return "specified display ID"
    case .online:
        return "detected built-in display"
    case .saved:
        return "saved display ID"
    case .defaultFallback:
        return "default fallback display ID"
    }
}

// ── Actions ──────────────────────────────────────────────────────────────────

private func turnOff(_ resolvedDisplay: ResolvedDisplay) {
    let display = resolvedDisplay.id

    guard isActive(display) else {
        print("ℹ️  Built-in display is already off (ID \(display)).")
        return
    }
    guard hasActiveExternalDisplay(excluding: display) else {
        printError("⚠️  No active external display detected — refusing to disable built-in to avoid a blackout.")
        exit(1)
    }

    saveBuiltInDisplayID(display)
    print("🔌  Disconnecting built-in display (ID \(display))…")
    setDisplayEnabled(display, false)
    print("✅  Done. Windows should have moved to your external display.")
}

private func turnOn(_ resolvedDisplay: ResolvedDisplay) {
    let display = resolvedDisplay.id

    guard !isActive(display) else {
        print("ℹ️  Built-in display is already on (ID \(display)).")
        return
    }

    if resolvedDisplay.usedFallback {
        print("ℹ️  Built-in display is offline; trying \(sourceDescription(resolvedDisplay.source)) \(display).")
    }
    print("🔌  Reconnecting built-in display (ID \(display))…")
    setDisplayEnabled(display, true)
    saveBuiltInDisplayID(display)
    print("✅  Done.")
}

private func toggle(_ resolvedDisplay: ResolvedDisplay) {
    // When the ID comes from a saved/default fallback, the built-in panel is not
    // visible in the online display list. Treat that as OFF and reconnect rather
    // than risking disabling an active external display with a colliding ID.
    switch resolvedDisplay.source {
    case .saved, .defaultFallback:
        turnOn(resolvedDisplay)
    case .online, .override:
        if isActive(resolvedDisplay.id) {
            turnOff(resolvedDisplay)
        } else {
            turnOn(resolvedDisplay)
        }
    }
}

private func printStatus(_ resolvedDisplay: ResolvedDisplay) {
    let active = isActive(resolvedDisplay.id)
    let state: String

    if resolvedDisplay.source == .online || resolvedDisplay.source == .override {
        state = active ? "ON  (active)" : "OFF (disconnected)"
    } else {
        state = active ? "ON  (active by ID; built-in not detected)" : "OFF (disconnected)"
    }

    print("Built-in display  ID \(resolvedDisplay.id): \(state) [\(sourceDescription(resolvedDisplay.source))]")
}

// ── Main ──────────────────────────────────────────────────────────────────────

private let options: CLIOptions

do {
    options = try parseArguments(Array(CommandLine.arguments.dropFirst()))
} catch let error as CLIError {
    printError("Error: \(error.description)\n")
    printError(shortUsage(executableName))
    exit(2)
} catch {
    printError("Error: \(error.localizedDescription)\n")
    printError(shortUsage(executableName))
    exit(2)
}

if options.showVersion {
    print("\(toolName) \(toolVersion)")
    exit(0)
}

if options.showHelp {
    print(helpText(executableName))
    exit(0)
}

if options.showUsage {
    print(shortUsage(executableName))
    exit(0)
}

private let allowFallback = options.command == .on || options.command == .status || options.command == .toggle
private let resolvedDisplay = resolveBuiltInDisplay(
    displayOverride: options.displayIDOverride,
    allowDisconnectedFallback: allowFallback,
    allowDefaultFallback: allowFallback
)

guard let resolvedDisplay else {
    printError("❌  No built-in display found. If it is currently off, try: \(executableName) on 1")
    exit(1)
}

switch options.command {
case .toggle:
    toggle(resolvedDisplay)
case .off:
    turnOff(resolvedDisplay)
case .on:
    turnOn(resolvedDisplay)
case .status:
    printStatus(resolvedDisplay)
}
