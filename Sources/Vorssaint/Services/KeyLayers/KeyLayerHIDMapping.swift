// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Darwin
import Foundation

/// Writes, confirms and removes the layer keys in the keyboard mapping table.
/// Blocking: call it off the main thread, on one serial queue.
enum KeyLayerHIDMapping {
    enum Result: Equatable {
        case applied
        case noKeyboard
        /// Something else already maps these layer keys (usage values).
        case conflict(Set<UInt64>)
        /// Keyboards carry different mappings from elsewhere; copying one
        /// table onto the others would be wrong.
        case inconsistent
        case systemRefused
    }

    private static let hidutil = "/usr/bin/hidutil"
    private static let allKeyboards = "keyboard"
    /// The internal keyboard only. Spike S4 checks hidutil honours it.
    private static let builtInKeyboard = #"{"PrimaryUsagePage":1,"PrimaryUsage":6,"Built-In":true}"#
    private static let commandTimeout: TimeInterval = 5

    static func apply(_ entries: [KeyLayerHIDEntry]) -> Result {
        guard let report = get() else { return .systemRefused }
        let foreign: [SuperKeyMapping]
        switch KeyLayerHIDMappingSupport.foreignMappings(in: report) {
        case .noKeyboard: return .noKeyboard
        case .inconsistent: return .inconsistent
        case .unreadable: return .systemRefused
        case .consistent(let mappings): foreign = mappings
        }
        let conflicts = KeyLayerHIDMappingSupport.conflictingSources(entries, foreign: foreign)
        guard conflicts.isEmpty else { return .conflict(conflicts) }
        let tables = KeyLayerHIDMappingSupport.tables(foreign: foreign, entries: entries)
        if KeyLayerHIDMappingSupport.reportConfirms(report, tables: tables) { return .applied }
        guard set(tables.all, matching: allKeyboards) else { return .systemRefused }
        if !SuperKeySupport.mappingsMatch(tables.all, tables.builtIn) {
            guard set(tables.builtIn, matching: builtInKeyboard) else { return .systemRefused }
        }
        guard let readback = get() else { return .systemRefused }
        return KeyLayerHIDMappingSupport.reportConfirms(readback, tables: tables) ? .applied : .systemRefused
    }

    /// Takes out every entry pointing at a layer destination and nothing else.
    @discardableResult
    static func clear() -> Bool {
        guard let report = get() else { return false }
        switch KeyLayerHIDMappingSupport.foreignMappings(in: report) {
        case .noKeyboard:
            return true
        case .inconsistent, .unreadable:
            return false
        case .consistent(let foreign):
            let tables = (all: foreign, builtIn: foreign)
            if KeyLayerHIDMappingSupport.reportConfirms(report, tables: tables) { return true }
            guard set(foreign, matching: allKeyboards), let readback = get() else { return false }
            return KeyLayerHIDMappingSupport.reportConfirms(readback, tables: tables)
        }
    }

    private static func get() -> String? {
        let result = run(["property", "--matching", allKeyboards,
                          "--get", SuperKeySupport.userMappingProperty])
        return result.status == 0 ? result.output : nil
    }

    private static func set(_ mappings: [SuperKeyMapping], matching: String) -> Bool {
        run(["property", "--matching", matching,
             "--set", SuperKeySupport.mappingArgument(mappings)]).status == 0
    }

    private static func run(_ arguments: [String]) -> (status: Int32, output: String) {
        let result = BoundedProcessRunner.run(hidutil, arguments, timeout: commandTimeout,
                                              maxOutputBytes: 4 * 1024 * 1024)
        return (result.timedOut ? -1 : result.status, String(decoding: result.output, as: UTF8.self))
    }
}

/// Clears the layer keys if the app is killed before it can. Same design as
/// `SuperKeyMappingGuard`: a tiny shell waits on a pipe the app owns and runs
/// this executable's cleanup mode when the pipe closes, which the kernel does
/// on every exit, SIGKILL included.
enum KeyLayerMappingGuard {
    static let cleanupArgument = "--key-layers-mapping-cleanup"

    final class Handle {
        private let process: Process
        private let input: FileHandle
        private let finished = DispatchSemaphore(value: 0)

        fileprivate init?() {
            guard let executable = Bundle.main.executableURL?.path else { return nil }
            let process = Process()
            let inputPipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "IFS= read -r _; exec \"$1\" \"$2\"",
                                 "sh", executable, KeyLayerMappingGuard.cleanupArgument]
            process.standardInput = inputPipe
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let finished = self.finished
            process.terminationHandler = { _ in finished.signal() }
            do {
                try process.run()
            } catch {
                try? inputPipe.fileHandleForWriting.close()
                return nil
            }
            self.process = process
            self.input = inputPipe.fileHandleForWriting
        }

        /// Asks the guard to clear now and waits a bounded time for it.
        @discardableResult
        func stop() -> Bool {
            try? input.close()
            var done = finished.wait(timeout: .now() + 6) == .success
            if !done {
                process.terminate()
                done = finished.wait(timeout: .now() + 0.5) == .success
            }
            if !done {
                kill(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 0.5)
            }
            return done && process.terminationStatus == EXIT_SUCCESS
        }
    }

    static func start() -> Handle? { Handle() }

    /// Runs before NSApplication exists, when the guard sees its parent gone.
    static func runIfRequestedAndExit() {
        guard CommandLine.arguments.contains(cleanupArgument) else { return }
        exit(KeyLayerHIDMapping.clear() ? EXIT_SUCCESS : EXIT_FAILURE)
    }
}
