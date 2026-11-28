// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

// The pure half of Logitech HID++: report framing, feature IDs, request
// payloads and reply parsers. Nothing here touches IOKit, so every layout is
// testable without a mouse.
//
// Layouts follow the public reverse-engineered descriptions in Solaar
// (GPL-2.0-or-later), logiops (GPL-3.0) and OpenLogi's `openlogi-hidpp` crate
// (0BSD). The feature table, control list, battery, DPI, SmartShift,
// thumbwheel and Bolt arrival replies were checked against an MX Master 4 on
// a Bolt receiver (issues #4451, #2510); the tests say which fixtures are
// captures and which follow the documented layout.

/// HID++ travels in two vendor report sizes. A Bluetooth LE mouse exposes only
/// the long one, so short requests are promoted there.
enum HIDPPReportID: UInt8 {
    case short = 0x10
    case long = 0x11

    var length: Int { self == .short ? 7 : 20 }
}

/// HID++ 2.0 features this app speaks. The device maps each to a per-firmware
/// index that has to be looked up at runtime through `root`.
enum HIDPPFeature: UInt16 {
    case root = 0x0000
    case deviceName = 0x0005
    case unifiedBattery = 0x1004
    case reprogControlsV4 = 0x1B04
    case wirelessStatus = 0x1D4B
    case smartShiftEnhanced = 0x2111
    case hiResWheel = 0x2121
    case thumbwheel = 0x2150
    case adjustableDPI = 0x2201
}

/// One HID++ message. `function` and `softwareID` share the fourth byte;
/// software ID 0 marks a notification the device sent on its own.
struct HIDPPFrame: Equatable {
    var deviceIndex: UInt8
    var featureIndex: UInt8
    var function: UInt8
    var softwareID: UInt8
    var parameters: [UInt8]

    init(deviceIndex: UInt8, featureIndex: UInt8, function: UInt8, softwareID: UInt8, parameters: [UInt8] = []) {
        self.deviceIndex = deviceIndex
        self.featureIndex = featureIndex
        self.function = function & 0x0F
        self.softwareID = softwareID & 0x0F
        self.parameters = parameters
    }

    init?(report: [UInt8]) {
        guard let id = report.first.flatMap(HIDPPReportID.init(rawValue:)),
              report.count >= id.length else { return nil }
        self.init(deviceIndex: report[1], featureIndex: report[2],
                  function: report[3] >> 4, softwareID: report[3] & 0x0F,
                  parameters: Array(report[4..<id.length]))
    }

    var isNotification: Bool { softwareID == 0 }

    /// The wire bytes, report ID first. Anything longer than a short report's
    /// three parameters, and everything on a long-only interface, goes long.
    func encoded(longOnly: Bool) -> [UInt8] {
        let id: HIDPPReportID = longOnly || parameters.count > 3 ? .long : .short
        var bytes: [UInt8] = [id.rawValue, deviceIndex, featureIndex, (function << 4) | softwareID]
        bytes += parameters.prefix(id.length - 4)
        bytes += Array(repeating: 0, count: id.length - bytes.count)
        return bytes
    }
}

/// An error reply naming the request it refuses.
struct HIDPPError: Equatable {
    let featureIndex: UInt8
    let function: UInt8
    let softwareID: UInt8
    let code: UInt8
    /// A HID++ 1.0 error (sub-ID `0x8F`). From a receiver it means the paired
    /// device did not answer; from a device addressed directly it means the
    /// device does not speak HID++ 2.0 at all.
    let isLegacy: Bool

    static func parse(_ frame: HIDPPFrame) -> HIDPPError? {
        guard frame.featureIndex == 0xFF || frame.featureIndex == 0x8F,
              frame.parameters.count >= 2 else { return nil }
        let echoed = frame.parameters[0]
        return HIDPPError(featureIndex: frame.function << 4 | frame.softwareID,
                          function: echoed >> 4, softwareID: echoed & 0x0F,
                          code: frame.parameters[1], isLegacy: frame.featureIndex == 0x8F)
    }
}

/// What the device is asked, minus the device index and software ID that the
/// session stamps on every request.
struct HIDPPCall: Equatable {
    let featureIndex: UInt8
    let function: UInt8
    let parameters: [UInt8]
}

struct HIDPPBattery: Equatable {
    let percent: Int
    let charging: Bool
}

struct HIDPPControlInfo: Equatable {
    let cid: UInt16
    let flags: UInt8

    var isDivertable: Bool { flags & 0x20 != 0 }
}

struct HIDPPSmartShift: Equatable {
    var ratchet: Bool
    var autoDisengage: UInt8
    var torque: UInt8
}

/// Allowed sensor resolutions, expanded from the device's list (which may
/// encode a range as `low, 0xE000 | step, high`).
struct HIDPPDPIRange: Equatable {
    let values: [Int]

    var minimum: Int { values.first ?? 0 }
    var maximum: Int { values.last ?? 0 }

    /// The closest supported value; the lower one on a tie.
    func nearest(to dpi: Int) -> Int? {
        values.min { abs($0 - dpi) < abs($1 - dpi) }
    }
}

enum HIDPPParse {
    /// Root `getFeature`: index 0 means the device lacks the feature.
    static func rootFeatureIndex(_ frame: HIDPPFrame) -> UInt8? {
        guard let index = frame.parameters.first, index != 0 else { return nil }
        return index
    }

    /// Replies whose first byte is a count or a length (control count, name length).
    static func leadingCount(_ frame: HIDPPFrame) -> Int? {
        frame.parameters.first.map(Int.init)
    }

    /// Unified Battery `getStatus` reply and its unsolicited event share one
    /// layout: percent, level bitmask, charging status.
    static func unifiedBattery(_ frame: HIDPPFrame) -> HIDPPBattery? {
        guard frame.parameters.count >= 3, frame.parameters[0] <= 100 else { return nil }
        // 1 charging, 2 almost full, 4 slow charging; 3 is complete.
        return HIDPPBattery(percent: Int(frame.parameters[0]), charging: [1, 2, 4].contains(frame.parameters[2]))
    }

    static func controlInfo(_ frame: HIDPPFrame) -> HIDPPControlInfo? {
        let p = frame.parameters
        guard p.count >= 5 else { return nil }
        let cid = UInt16(p[0]) << 8 | UInt16(p[1])
        return cid == 0 ? nil : HIDPPControlInfo(cid: cid, flags: p[4])
    }

    /// `getCidReporting` reply: whether some host software diverted the control.
    static func controlIsDiverted(_ frame: HIDPPFrame) -> (cid: UInt16, diverted: Bool)? {
        let p = frame.parameters
        guard p.count >= 3 else { return nil }
        return (UInt16(p[0]) << 8 | UInt16(p[1]), p[2] & 0x01 != 0)
    }

    /// The diverted-buttons event lists up to four held controls; an empty
    /// list means every diverted control was released.
    static func divertedButtons(_ frame: HIDPPFrame) -> Set<UInt16> {
        var held = Set<UInt16>()
        let p = frame.parameters
        for offset in stride(from: 0, to: min(p.count, 8) - 1, by: 2) {
            let cid = UInt16(p[offset]) << 8 | UInt16(p[offset + 1])
            if cid != 0 { held.insert(cid) }
        }
        return held
    }

    /// The control a `setCidReporting` or `getCidReporting` reply is about,
    /// from this app or any other host software.
    static func reportingControl(_ frame: HIDPPFrame) -> UInt16? {
        guard frame.parameters.count >= 2 else { return nil }
        let cid = UInt16(frame.parameters[0]) << 8 | UInt16(frame.parameters[1])
        return cid == 0 ? nil : cid
    }

    static func smartShift(_ frame: HIDPPFrame) -> HIDPPSmartShift? {
        let p = frame.parameters
        // Mode byte: 1 free spin, 2 ratchet.
        guard p.count >= 3, p[0] == 1 || p[0] == 2 else { return nil }
        return HIDPPSmartShift(ratchet: p[0] == 2, autoDisengage: p[1], torque: p[2])
    }

    /// SmartShift capabilities: whether the ratchet force can be tuned.
    static func smartShiftTunableTorque(_ frame: HIDPPFrame) -> Bool? {
        frame.parameters.first.map { $0 & 0x01 != 0 }
    }

    static func dpiRange(_ frame: HIDPPFrame) -> HIDPPDPIRange? {
        let p = frame.parameters
        guard p.count >= 3 else { return nil }
        var raw: [Int] = []
        var offset = 1
        while offset + 1 < p.count {
            let value = Int(p[offset]) << 8 | Int(p[offset + 1])
            if value == 0 { break }
            raw.append(value)
            offset += 2
        }
        var values: [Int] = []
        var index = 0
        while index < raw.count {
            let value = raw[index]
            if value >= 0xE000 {
                let step = value & 0x1FFF
                guard step > 0, let low = values.last, index + 1 < raw.count else { return nil }
                let high = raw[index + 1]
                guard high > low else { return nil }
                values += Array(stride(from: low + step, through: high, by: step))
                if values.last != high { values.append(high) }
                index += 2
            } else {
                values.append(value)
                index += 1
            }
        }
        return values.isEmpty ? nil : HIDPPDPIRange(values: values)
    }

    static func currentDPI(_ frame: HIDPPFrame) -> Int? {
        let p = frame.parameters
        guard p.count >= 3 else { return nil }
        let dpi = Int(p[1]) << 8 | Int(p[2])
        return dpi == 0 ? nil : dpi
    }

    /// Thumbwheel `getStatus`: whether some host software left it diverted,
    /// and its current direction.
    static func thumbwheelStatus(_ frame: HIDPPFrame) -> (diverted: Bool, inverted: Bool)? {
        let p = frame.parameters
        guard p.count >= 2 else { return nil }
        return (p[0] & 0x01 != 0, p[1] & 0x01 != 0)
    }

    /// Bolt receiver device connection notification (sub-ID `0x41`):
    /// `10 slot 41 protocol info wpidLo wpidHi`. Offline when `info & 0x40`;
    /// the low nibble of `info` is the device kind (2 mouse, 8 trackball,
    /// 9 touchpad, 1 keyboard).
    static func receiverConnection(_ report: [UInt8]) -> (slot: UInt8, online: Bool, kind: UInt8)? {
        guard report.count >= 7, report[0] == HIDPPReportID.short.rawValue, report[2] == 0x41,
              (1...6).contains(report[1]) else { return nil }
        return (report[1], report[4] & 0x40 == 0, report[4] & 0x0F)
    }
}

/// Request payloads. Feature indices come from the device; these only build
/// the function number and parameter bytes.
enum HIDPPRequest {
    static func getFeature(_ feature: HIDPPFeature) -> HIDPPCall {
        HIDPPCall(featureIndex: 0, function: 0, parameters: [UInt8(feature.rawValue >> 8), UInt8(feature.rawValue & 0xFF)])
    }

    static func ping(data: UInt8) -> HIDPPCall {
        HIDPPCall(featureIndex: 0, function: 1, parameters: [0, 0, data])
    }

    static func nameLength(index: UInt8) -> HIDPPCall { HIDPPCall(featureIndex: index, function: 0, parameters: []) }

    static func nameChunk(index: UInt8, offset: UInt8) -> HIDPPCall {
        HIDPPCall(featureIndex: index, function: 1, parameters: [offset])
    }

    static func batteryStatus(index: UInt8) -> HIDPPCall { HIDPPCall(featureIndex: index, function: 1, parameters: []) }

    static func controlCount(index: UInt8) -> HIDPPCall { HIDPPCall(featureIndex: index, function: 0, parameters: []) }

    static func controlInfo(index: UInt8, slot: UInt8) -> HIDPPCall {
        HIDPPCall(featureIndex: index, function: 1, parameters: [slot])
    }

    static func controlReporting(index: UInt8, cid: UInt16) -> HIDPPCall {
        HIDPPCall(featureIndex: index, function: 2, parameters: [UInt8(cid >> 8), UInt8(cid & 0xFF)])
    }

    /// Temporary diversion only. Bit 2 (persistent divert) would survive in
    /// the mouse after the app is gone, so it is never set. Raw XY is always
    /// written off: with it on, the mouse stops moving the pointer while the
    /// control is held, and another driver may have left it on.
    static func setReporting(index: UInt8, cid: UInt16, divert: Bool) -> HIDPPCall {
        let flags: UInt8 = 0x20 | 0x02 | (divert ? 0x01 : 0)
        return HIDPPCall(featureIndex: index, function: 3,
                         parameters: [UInt8(cid >> 8), UInt8(cid & 0xFF), flags, 0, 0])
    }

    static func smartShiftCapabilities(index: UInt8) -> HIDPPCall { HIDPPCall(featureIndex: index, function: 0, parameters: []) }

    static func smartShiftStatus(index: UInt8) -> HIDPPCall { HIDPPCall(featureIndex: index, function: 1, parameters: []) }

    /// Zero in any field leaves that field unchanged on the mouse.
    static func setSmartShift(index: UInt8, _ value: HIDPPSmartShift) -> HIDPPCall {
        HIDPPCall(featureIndex: index, function: 2, parameters: [value.ratchet ? 2 : 1, value.autoDisengage, value.torque])
    }

    static func dpiList(index: UInt8) -> HIDPPCall { HIDPPCall(featureIndex: index, function: 1, parameters: [0]) }

    static func currentDPI(index: UInt8) -> HIDPPCall { HIDPPCall(featureIndex: index, function: 2, parameters: [0]) }

    static func setDPI(index: UInt8, dpi: Int) -> HIDPPCall {
        let value = UInt16(clamping: dpi)
        return HIDPPCall(featureIndex: index, function: 3, parameters: [0, UInt8(value >> 8), UInt8(value & 0xFF)])
    }

    static func thumbwheelStatus(index: UInt8) -> HIDPPCall { HIDPPCall(featureIndex: index, function: 1, parameters: []) }

    /// Native horizontal scrolling, optionally reversed by the mouse itself.
    static func thumbwheelNative(index: UInt8, inverted: Bool) -> HIDPPCall {
        HIDPPCall(featureIndex: index, function: 2, parameters: [0, inverted ? 1 : 0, 0])
    }

    static func hiResWheelMode(index: UInt8) -> HIDPPCall { HIDPPCall(featureIndex: index, function: 1, parameters: []) }

    static func setHiResWheelMode(index: UInt8, mode: UInt8) -> HIDPPCall {
        HIDPPCall(featureIndex: index, function: 2, parameters: [mode])
    }

    /// HID++ 1.0 short register write to a Bolt receiver itself (index 0xFF).
    static func receiverRegisterWrite(register: UInt8, value: [UInt8]) -> [UInt8] {
        var bytes: [UInt8] = [HIDPPReportID.short.rawValue, 0xFF, 0x80, register] + value.prefix(3)
        bytes += Array(repeating: 0, count: HIDPPReportID.short.length - bytes.count)
        return bytes
    }

    /// Wireless and software-present notifications, so the receiver reports
    /// paired devices coming and going.
    static func receiverEnableNotifications() -> [UInt8] {
        receiverRegisterWrite(register: 0x00, value: [0x00, 0x09, 0x00])
    }

    /// Asks the receiver to announce every paired device with a `0x41`.
    static func receiverAnnounceDevices() -> [UInt8] {
        receiverRegisterWrite(register: 0x02, value: [0x02, 0x00, 0x00])
    }
}
