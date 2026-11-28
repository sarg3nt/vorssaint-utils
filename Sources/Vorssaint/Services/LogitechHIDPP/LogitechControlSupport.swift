// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Logitech controls that never reach macOS as mouse buttons on their own.
/// Diverted over HID++, each one is re-emitted as a fixed extra button number,
/// so Mouse button shortcuts, Side buttons and the button-drag gestures treat
/// it like any other extra button (issue #4451).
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
    /// The gesture button keeps 5 because recent MX mice report it natively
    /// as that same button, so a mapping made either way stays valid.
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
    /// macOS refused the open. Not seen on a Bolt receiver or a Bluetooth
    /// MX Master 4; OpenLogi reports it where Input Monitoring is missing.
    case notPermitted
    /// Another process opened the device exclusively (for example a key
    /// remapper that seizes devices).
    case seizedByOtherApp
    case failed
}

/// What a Bolt receiver's connection notice asks of the slot it names.
enum LogitechReceiverAction: Equatable {
    case ignore
    /// A mouse not seen before: probe it.
    case create
    /// A known mouse came back: it forgot its diversions.
    case rearm
    /// A known mouse went away.
    case remove
}

enum LogitechControlSupport {
    /// The wanted controls this device actually offers and lets host software divert.
    static func controlsToDivert(available: [HIDPPControlInfo], enabled: Set<LogitechControl>) -> [LogitechControl] {
        let divertable = Set(available.filter(\.isDivertable).map(\.cid))
        return LogitechControl.allCases.filter { enabled.contains($0) && divertable.contains($0.rawValue) }
    }

    /// Controls a previous owner (Logi Options+, BetterMouse, a crashed run)
    /// may have left diverted and that this app should hand back if it does
    /// not want them. Left and right clicks are never divertable.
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

    /// Kinds a Bolt receiver reports for pointing devices: mouse, trackball,
    /// touchpad. Keyboards and presenters on the same receiver are left alone.
    static let pointingDeviceKinds: Set<UInt8> = [2, 8, 9]

    static func receiverAction(online: Bool, kind: UInt8, hasSession: Bool) -> LogitechReceiverAction {
        switch (online, hasSession) {
        case (false, true): return .remove
        case (false, false): return .ignore
        case (true, true): return .rearm
        case (true, false): return pointingDeviceKinds.contains(kind) ? .create : .ignore
        }
    }

    /// Backoff for re-probing a Bluetooth mouse that opened but does not
    /// answer yet: quick at first (a fresh pairing settles within seconds),
    /// then once every 30 seconds while the device stays attached.
    static func probeRetryDelay(attempt: Int) -> TimeInterval {
        let delays: [TimeInterval] = [1, 2, 5, 10]
        return delays.indices.contains(attempt) ? delays[attempt] : (attempt < 0 ? delays[0] : 30)
    }

    static func accessState(forOpenResult result: Int32) -> LogitechAccessState {
        switch UInt32(bitPattern: result) {
        case 0: return .ok
        case 0xE00002E2: return .notPermitted      // kIOReturnNotPermitted
        case 0xE00002C5: return .seizedByOtherApp  // kIOReturnExclusiveAccess
        default: return .failed
        }
    }

    /// What the settings card reports: fine while any device opened; otherwise
    /// the most actionable refusal among the devices that could not be opened.
    static func cardAccessState(openDevices: Int, failures: [LogitechAccessState]) -> LogitechAccessState {
        guard openDevices == 0 else { return .ok }
        for state in [LogitechAccessState.notPermitted, .seizedByOtherApp, .failed] where failures.contains(state) {
            return state
        }
        return .ok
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

    static let torqueRange: ClosedRange<Int> = 1...100
    /// The MX Master 4's sensor range, shown before a mouse reports its own.
    static let fallbackDPIRange: ClosedRange<Int> = 200...8_000
    static let dpiSliderStep = 50
    /// 1…50 matches Solaar's SmartShift range.
    static let autoDisengageRange: ClosedRange<Int> = 1...50

    /// Zero means "leave unchanged" on the wire, so every written value is
    /// clamped into its range.
    static func clamped(_ value: Int, to range: ClosedRange<Int>) -> UInt8 {
        UInt8(min(max(value, range.lowerBound), range.upperBound))
    }

    /// The session settings the stored preferences describe. Without
    /// Accessibility the re-posted buttons would go nowhere, so nothing is
    /// diverted and every control keeps its native behavior.
    static func settings(accessibilityTrusted: Bool,
                         stringsFor: (String) -> [String]?,
                         boolFor: (String) -> Bool,
                         intFor: (String) -> Int) -> LogitechSessionSettings {
        let controls = accessibilityTrusted
            ? LogitechControl.decode(stringsFor(DefaultsKey.logitechMouseControls) ?? [])
            : []
        let dpi = boolFor(DefaultsKey.logitechMouseDPIEnabled) ? intFor(DefaultsKey.logitechMouseDPI) : nil
        let smartShift = boolFor(DefaultsKey.logitechMouseWheelEnabled)
            ? LogitechSessionSettings.SmartShift(ratchet: boolFor(DefaultsKey.logitechMouseRatchet),
                                                 autoDisengage: intFor(DefaultsKey.logitechMouseFreeSpinThreshold),
                                                 torque: intFor(DefaultsKey.logitechMouseRatchetForce))
            : nil
        return LogitechSessionSettings(divertedControls: controls, dpi: dpi, smartShift: smartShift,
                                       reverseThumbwheel: boolFor(DefaultsKey.logitechMouseThumbwheelInverted))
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

/// Synthetic buttons currently down across every mouse, counted so two mice
/// holding the same button number release it only when both let go.
struct LogitechHeldButtons {
    private var counts: [Int64: Int] = [:]

    var isEmpty: Bool { counts.isEmpty }

    /// The button a pointer move belongs to while held: the lowest number, so
    /// the choice stays stable for a whole drag.
    var dragButton: Int64? { counts.keys.min() }

    mutating func apply(_ transition: LogitechButtonTransition) {
        if transition.isDown {
            counts[transition.button, default: 0] += 1
        } else if let count = counts[transition.button] {
            counts[transition.button] = count > 1 ? count - 1 : nil
        }
    }

    mutating func removeAll() { counts.removeAll() }
}
