// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// The latest HID++ battery readings, written by the Logitech service on the
/// main thread and read by the peripheral battery sampler on its own queue.
/// A mouse behind a Bolt receiver is invisible to the system's own battery
/// readers (issue #2510), so this is the only place its level comes from.
enum LogitechBatterySnapshot {
    private static let lock = NSLock()
    private static var current: [PeripheralBatteryDevice] = []

    static func devices() -> [PeripheralBatteryDevice] {
        lock.withLock { current }
    }

    static func publish(_ devices: [PeripheralBatteryDevice]) {
        lock.withLock { current = devices }
    }

    /// One reading per connected mouse. The key names the interface and slot,
    /// so the same model on a receiver and over Bluetooth stays two entries.
    static func device(name: String, battery: HIDPPBattery?, key: String) -> PeripheralBatteryDevice? {
        guard let battery else { return nil }
        return PeripheralBatteryDevice(id: "logitech-hidpp:\(key)", name: name, percent: battery.percent, kind: .mouse)
    }
}
