// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Logitech controls that never reach macOS as mouse buttons on their own.
/// Diverted over HID++, each one is re-emitted as a fixed extra button number,
/// so Mouse button shortcuts, Side buttons and the button-drag gestures treat
/// it like any other extra button.
enum LogitechControl: UInt16, CaseIterable, Identifiable {
    /// The thumb button under the thumb rest ("gesture button").
    case gesture = 0x00C3
    /// The button behind the wheel that toggles ratchet and free spin.
    case modeShift = 0x00C4
    /// The MX Master 4 Haptic Sense Panel ("Actions Ring" in Logi Options+).
    case hapticPanel = 0x01A0

    var id: UInt16 { rawValue }

    /// CoreGraphics numbering: 0–2 are left, right, middle and 3–4 are the
    /// native Back and Forward buttons, so the diverted controls start at 5.
    var buttonNumber: Int64 {
        switch self {
        case .gesture: return 5
        case .modeShift: return 6
        case .hapticPanel: return 7
        }
    }

    /// Only the haptic panel needs the driver by default. Its native output
    /// is a keyboard chord, while recent MX mice (3S, 4) already report the
    /// gesture button as a real Button 6, drags included, and diverting
    /// mode-shift stops the wheel from toggling ratchet by itself. Older mice
    /// whose gesture button sends a chord (MX Master 2S, issue #4451) can
    /// still turn it on.
    var defaultDiverted: Bool { self == .hapticPanel }

    var storageValue: String { String(format: "%04X", rawValue) }

    init?(storageValue: String) {
        guard let raw = UInt16(storageValue, radix: 16) else { return nil }
        self.init(rawValue: raw)
    }

    static var defaultStorage: [String] {
        allCases.filter(\.defaultDiverted).map(\.storageValue)
    }

    static func decode(_ storage: [String]) -> Set<LogitechControl> {
        Set(storage.compactMap(LogitechControl.init(storageValue:)))
    }
}

struct LogitechButtonTransition: Equatable {
    let button: Int64
    let isDown: Bool
}

/// Why the app cannot talk to a Logitech device it can see.
enum LogitechAccessState: Equatable {
    case ok
    /// macOS refused the open; on some transports that needs Input Monitoring.
    case notPermitted
    /// Another process opened the device exclusively (for example a key
    /// remapper that seizes devices).
    case seizedByOtherApp
    case failed
}

enum LogitechControlSupport {
    /// The wanted controls this device actually offers and lets host software divert.
    static func controlsToDivert(available: [HIDPPControlInfo], enabled: Set<LogitechControl>) -> [LogitechControl] {
        let divertable = Set(available.filter(\.isDivertable).map(\.cid))
        return LogitechControl.allCases.filter { enabled.contains($0) && divertable.contains($0.rawValue) }
    }

    /// Controls a previous owner (Logi Options+, BetterMouse, a crashed run)
    /// may have left diverted and that this app should hand back if it does
    /// not want them. Left/right clicks are never divertable.
    static let reclaimableControls: [UInt16] = [0x0052, 0x0053, 0x0056, 0x00C3, 0x00C4, 0x01A0]

    /// Button transitions between two reports of held controls. Releases come
    /// first so a press that moves from one control to another never shows two
    /// buttons down; within each group the order is stable. Controls this
    /// mapping does not know are ignored.
    static func transitions(from old: Set<UInt16>, to new: Set<UInt16>) -> [LogitechButtonTransition] {
        let ups = old.subtracting(new).compactMap(LogitechControl.init(rawValue:)).sorted { $0.rawValue < $1.rawValue }
        let downs = new.subtracting(old).compactMap(LogitechControl.init(rawValue:)).sorted { $0.rawValue < $1.rawValue }
        return ups.map { LogitechButtonTransition(button: $0.buttonNumber, isDown: false) }
            + downs.map { LogitechButtonTransition(button: $0.buttonNumber, isDown: true) }
    }

    /// Ups for everything still held, so a disconnect or release never leaves
    /// a synthetic button stuck down in another feature's custody tracking.
    static func releaseAll(_ held: Set<UInt16>) -> [LogitechButtonTransition] {
        transitions(from: held, to: [])
    }

    /// Backoff for re-probing a direct mouse that stopped answering: quick
    /// at first (a fresh Bluetooth pairing settles within seconds), then
    /// once every 30 seconds while the device stays attached.
    static func probeRetryDelay(attempt: Int) -> TimeInterval {
        let delays: [TimeInterval] = [1, 2, 5, 10]
        return attempt < delays.count ? delays[max(attempt, 0)] : 30
    }

    static func accessState(forOpenResult result: Int32) -> LogitechAccessState {
        switch UInt32(bitPattern: result) {
        case 0: return .ok
        case 0xE00002E2: return .notPermitted      // kIOReturnNotPermitted
        case 0xE00002C5: return .seizedByOtherApp  // kIOReturnExclusiveAccess
        default: return .failed
        }
    }

    /// Bundle identifiers of apps that drive the same HID++ state. While one is
    /// running, two drivers would keep undoing each other's diversions.
    static let conflictingBundleIDs: [String: String] = [
        "com.logi.optionsplus": "Logi Options+",
        "com.logi.cp-dev-mgr": "Logi Options+",
        "com.logitech.manager.daemon": "Logitech Options",
        "com.naotanhaocan.BetterMouse": "BetterMouse",
    ]

    static func conflictingAppName(runningBundleIDs: [String]) -> String? {
        runningBundleIDs.lazy.compactMap { conflictingBundleIDs[$0] }.first
    }

    /// Bolt connection notifications carry the device kind in the low nibble
    /// of their second parameter: 2 mouse, 8 trackball, 9 touchpad. Keyboards
    /// and presenters on the same receiver are left alone.
    static func isPointingDevice(receiverReport report: [UInt8]) -> Bool {
        guard report.count >= 5 else { return false }
        return [2, 8, 9].contains(report[4] & 0x0F)
    }

    static func clampedTorque(_ value: Int) -> UInt8 { UInt8(min(max(value, 1), 100)) }

    /// 1…50 matches Solaar's SmartShift range; 0 would mean "unchanged" on the wire.
    static let autoDisengageRange: ClosedRange<Int> = 1...50

    static func clampedAutoDisengage(_ value: Int) -> UInt8 {
        UInt8(min(max(value, autoDisengageRange.lowerBound), autoDisengageRange.upperBound))
    }
}

/// Bounds how often the app takes a control back after other host software
/// changed it, so two drivers never fight in a tight loop.
struct RedivertLimiter {
    static let window: TimeInterval = 10
    static let limit = 3

    private var stamps: [TimeInterval] = []

    mutating func allow(at time: TimeInterval) -> Bool {
        stamps.removeAll { time - $0 >= Self.window }
        guard stamps.count < Self.limit else { return false }
        stamps.append(time)
        return true
    }
}

/// The latest HID++ battery readings, written by the Logitech service on the
/// main thread and read by the peripheral battery sampler on its own queue.
enum LogitechBatterySnapshot {
    private static let lock = NSLock()
    private static var current: [PeripheralBatteryDevice] = []

    static func devices() -> [PeripheralBatteryDevice] {
        lock.withLock { current }
    }

    static func publish(_ devices: [PeripheralBatteryDevice]) {
        lock.withLock { current = devices }
    }

    /// One reading per connected mouse, keyed so a receiver slot and a
    /// Bluetooth link of the same model stay distinct.
    static func device(name: String?, battery: HIDPPBattery?, key: String) -> PeripheralBatteryDevice? {
        guard let battery else { return nil }
        return PeripheralBatteryDevice(id: "logitech-hidpp:\(key)", name: name ?? "Logitech mouse",
                                       percent: battery.percent, kind: .mouse)
    }
}
