// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation
import IOKit.hid
import os

/// One opened HID++ interface: a Bolt receiver's vendor collection, or the
/// vendor collection of a mouse connected directly over Bluetooth LE. The open
/// is shared, never seized, so the system and other host software keep
/// working with the device.
final class LogitechHIDTransport: HIDPPTransporting {
    let device: IOHIDDevice
    let registryID: UInt64
    let productID: Int
    let isReceiver: Bool
    let longOnly: Bool
    /// Every input report, report ID first. Runs on the main run loop.
    var onReport: (([UInt8]) -> Void)?

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "vorssaint", category: "logitech-hidpp")
    private static let bufferSize = 64
    private let buffer: UnsafeMutablePointer<UInt8>
    private var isOpen = false
    private var loggedSendFailure = false

    static let logitechVendorID = 0x046D
    static let boltReceiverProductID = 0xC548

    /// Matching dictionaries for the long HID++ collection on a receiver or a
    /// Bluetooth LE mouse. Matching by usage pair rather than primary usage
    /// matters over Bluetooth, where the mouse collection comes first.
    static var matching: [[String: Int]] {
        [
            [kIOHIDVendorIDKey: logitechVendorID, kIOHIDDeviceUsagePageKey: 0xFF00, kIOHIDDeviceUsageKey: 0x0002],
            [kIOHIDVendorIDKey: logitechVendorID, kIOHIDDeviceUsagePageKey: 0xFF43, kIOHIDDeviceUsageKey: 0x0202],
        ]
    }

    /// The stable identity of a device's IORegistry entry, or nil once the
    /// entry is gone.
    static func registryID(of device: IOHIDDevice) -> UInt64? {
        var entryID: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &entryID) == KERN_SUCCESS,
              entryID != 0 else { return nil }
        return entryID
    }

    init(device: IOHIDDevice, registryID: UInt64) {
        self.device = device
        self.registryID = registryID
        productID = (IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? Int) ?? 0
        isReceiver = productID == Self.boltReceiverProductID
        // A Bolt receiver takes short reports; a direct Bluetooth LE mouse
        // only has the long one.
        longOnly = !isReceiver
        buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.bufferSize)
        buffer.initialize(repeating: 0, count: Self.bufferSize)
    }

    deinit {
        close()
        buffer.deallocate()
    }

    /// Whether this device is something the service should drive: a Bolt
    /// receiver, or a direct device whose descriptor includes a mouse.
    /// Keyboards share the vendor collection and are left alone.
    var isPointingDeviceOrReceiver: Bool {
        if isReceiver { return true }
        let pairs = (IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Int]]) ?? []
        return pairs.contains {
            $0[kIOHIDDeviceUsagePageKey] == kHIDPage_GenericDesktop && $0[kIOHIDDeviceUsageKey] == kHIDUsage_GD_Mouse
        }
    }

    /// Opens without seizing and starts delivering input reports. Returns the
    /// raw IOKit result so the caller can explain a refusal.
    func open() -> IOReturn {
        guard !isOpen else { return kIOReturnSuccess }
        let result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else { return result }
        isOpen = true
        IOHIDDeviceRegisterInputReportCallback(device, buffer, Self.bufferSize, Self.inputReport,
                                               Unmanaged.passUnretained(self).toOpaque())
        return result
    }

    /// Unregisters the callback before closing, so no report can reach a
    /// transport that is about to go away.
    func close() {
        guard isOpen else { return }
        isOpen = false
        IOHIDDeviceRegisterInputReportCallback(device, buffer, Self.bufferSize, nil, nil)
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    func send(_ bytes: [UInt8]) -> Bool {
        guard isOpen, let reportID = bytes.first else { return false }
        let result = bytes.withUnsafeBufferPointer { pointer in
            IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(reportID), pointer.baseAddress!, pointer.count)
        }
        guard result == kIOReturnSuccess else {
            // Once per open: a device going away fails every write after it.
            if !loggedSendFailure {
                loggedSendFailure = true
                Self.log.error("HID++ write to \(self.productID, privacy: .public) failed: \(result, privacy: .public)")
            }
            return false
        }
        return true
    }

    private static let inputReport: IOHIDReportCallback = { context, _, _, _, _, report, length in
        guard let context, length > 0 else { return }
        let transport = Unmanaged<LogitechHIDTransport>.fromOpaque(context).takeUnretainedValue()
        transport.onReport?(Array(UnsafeBufferPointer(start: report, count: length)))
    }
}
