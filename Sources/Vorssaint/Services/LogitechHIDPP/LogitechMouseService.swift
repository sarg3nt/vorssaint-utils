// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Foundation
import HIDEventSystem
import os

/// Drives Logitech HID++ mice so their extra controls (gesture button, wheel
/// mode button, MX Master 4 haptic panel) arrive as ordinary extra mouse
/// buttons, applies DPI and SmartShift preferences, and publishes battery
/// readings for the peripheral battery list.
///
/// It owns one IOHIDManager matching Logitech's HID++ collections, opens each
/// receiver or Bluetooth mouse without seizing it, and keeps one
/// `LogitechDeviceSession` per mouse. Diversions are temporary and re-armed
/// after the mouse sleeps or reconnects; turning the feature off, quitting or
/// switching to another login session hands every control back.
final class LogitechMouseService: ObservableObject {
    static let shared = LogitechMouseService()

    struct DeviceSummary: Identifiable, Equatable {
        let id: String
        let name: String
        let battery: HIDPPBattery?
        let state: LogitechSessionState
        let availableControls: [LogitechControl]
        let divertedControls: [LogitechControl]
        let dpi: Int?
        let dpiRange: HIDPPDPIRange?
        let hasSmartShift: Bool
        let tunableTorque: Bool
    }

    @Published private(set) var isRunning = false
    @Published private(set) var devices: [DeviceSummary] = []
    @Published private(set) var accessState: LogitechAccessState = .ok
    /// The name of a running app that drives the same HID++ state.
    @Published private(set) var conflictingApp: String?

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "vorssaint", category: "logitech-hidpp")
    private static let batteryRefreshInterval: TimeInterval = 300
    private static let wakeSettleDelay: TimeInterval = 1

    private let defaults = UserDefaults.standard
    private var manager: IOHIDManager?
    private var transports: [UInt64: LogitechHIDTransport] = [:]
    private var sessions: [UInt64: [UInt8: LogitechDeviceSession]] = [:]
    private var observers: [NSObjectProtocol] = []
    private var runningAppsObservation: NSKeyValueObservation?
    private var batteryTimer: Timer?
    private var sessionIsActive = true
    private let eventSource = CGEventSource(stateID: .hidSystemState)

    private init() {}

    // MARK: Lifecycle

    private var featureWanted: Bool {
        AppFeature.logitechMouse.isAvailable && defaults.bool(forKey: DefaultsKey.logitechMouseEnabled)
    }

    func syncWithPreferences() {
        guard featureWanted else {
            stop()
            removeObservers()
            return
        }
        installObservers()
        conflictingApp = LogitechControlSupport.conflictingAppName(
            runningBundleIDs: NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        guard sessionIsActive, conflictingApp == nil else {
            stop()
            return
        }
        if manager == nil {
            start()
        } else {
            let settings = currentSettings()
            allSessions.forEach { $0.update(settings: settings) }
        }
    }

    /// Hands every control back before the app quits.
    func suspend() {
        stop()
        removeObservers()
    }

    private func start() {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatchingMultiple(manager, LogitechHIDTransport.matching as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, Self.deviceMatched, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, Self.deviceRemoved, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            accessState = LogitechControlSupport.accessState(forOpenResult: result)
            Self.log.error("IOHIDManagerOpen failed: \(result, privacy: .public)")
            return
        }
        self.manager = manager
        accessState = .ok
        isRunning = true
        batteryTimer = Timer.scheduledTimer(withTimeInterval: Self.batteryRefreshInterval, repeats: true) { [weak self] _ in
            self?.allSessions.forEach { $0.refreshBattery() }
        }
    }

    private func stop() {
        batteryTimer?.invalidate()
        batteryTimer = nil
        allSessions.forEach { $0.release() }
        sessions.removeAll()
        transports.values.forEach { $0.close() }
        transports.removeAll()
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        manager = nil
        isRunning = false
        publish()
    }

    private var allSessions: [LogitechDeviceSession] {
        sessions.values.flatMap(\.values)
    }

    // MARK: Devices

    private static let deviceMatched: IOHIDDeviceCallback = { context, _, _, device in
        guard let context else { return }
        Unmanaged<LogitechMouseService>.fromOpaque(context).takeUnretainedValue().attach(device)
    }

    private static let deviceRemoved: IOHIDDeviceCallback = { context, _, _, device in
        guard let context else { return }
        Unmanaged<LogitechMouseService>.fromOpaque(context).takeUnretainedValue().detach(device)
    }

    private func attach(_ device: IOHIDDevice) {
        let transport = LogitechHIDTransport(device: device)
        guard transports[transport.registryID] == nil, transport.isPointingDeviceOrReceiver else { return }
        let result = transport.open()
        guard result == kIOReturnSuccess else {
            accessState = LogitechControlSupport.accessState(forOpenResult: result)
            Self.log.error("IOHIDDeviceOpen \(transport.productID, privacy: .public) failed: \(result, privacy: .public)")
            return
        }
        accessState = .ok
        transports[transport.registryID] = transport
        sessions[transport.registryID] = [:]
        transport.onReport = { [weak self, weak transport] report in
            guard let self, let transport else { return }
            self.route(report, from: transport)
        }
        if transport.isReceiver {
            announceReceiverDevices(transport)
        } else {
            startSession(on: transport, deviceIndex: 0xFF)
        }
    }

    private func detach(_ device: IOHIDDevice) {
        let id = LogitechHIDTransport(device: device).registryID
        sessions[id]?.values.forEach { $0.deviceRemoved() }
        sessions[id] = nil
        transports[id]?.close()
        transports[id] = nil
        publish()
    }

    private func announceReceiverDevices(_ transport: LogitechHIDTransport) {
        _ = transport.send(HIDPPRequest.receiverEnableNotifications())
        _ = transport.send(HIDPPRequest.receiverAnnounceDevices())
    }

    private func route(_ report: [UInt8], from transport: LogitechHIDTransport) {
        if transport.isReceiver, let connection = HIDPPParse.receiverConnection(report) {
            let existing = sessions[transport.registryID]?[connection.slot]
            if !connection.online {
                existing?.deviceRemoved()
            } else if let existing {
                existing.start()
            } else if LogitechControlSupport.isPointingDevice(receiverReport: report) {
                startSession(on: transport, deviceIndex: connection.slot)
            }
            publish()
            return
        }
        sessions[transport.registryID]?.values.forEach { $0.handle(report: report) }
    }

    private func startSession(on transport: LogitechHIDTransport, deviceIndex: UInt8) {
        let session = LogitechDeviceSession(
            transport: transport, deviceIndex: deviceIndex, acceptsDirectAliases: !transport.isReceiver,
            settings: currentSettings(),
            now: { ProcessInfo.processInfo.systemUptime },
            schedule: { delay, block in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: block) })
        session.onTransitions = { [weak self] in self?.post($0) }
        session.onMotion = { [weak self] button, dx, dy in self?.postDrag(button: button, dx: dx, dy: dy) }
        session.onChange = { [weak self] in self?.publish() }
        sessions[transport.registryID, default: [:]][deviceIndex] = session
        session.start()
    }

    private func currentSettings() -> LogitechSessionSettings {
        // Without Accessibility the re-posted buttons would go nowhere, so
        // nothing is diverted and every control keeps its native behavior.
        let controls = AXIsProcessTrusted()
            ? LogitechControl.decode(defaults.stringArray(forKey: DefaultsKey.logitechMouseControls) ?? [])
            : []
        let dpi = defaults.bool(forKey: DefaultsKey.logitechMouseDPIEnabled)
            ? defaults.integer(forKey: DefaultsKey.logitechMouseDPI) : nil
        let smartShift = defaults.bool(forKey: DefaultsKey.logitechMouseWheelEnabled)
            ? LogitechSessionSettings.SmartShift(
                ratchet: defaults.bool(forKey: DefaultsKey.logitechMouseRatchet),
                autoDisengage: defaults.integer(forKey: DefaultsKey.logitechMouseFreeSpinThreshold),
                torque: defaults.integer(forKey: DefaultsKey.logitechMouseRatchetForce))
            : nil
        return LogitechSessionSettings(divertedControls: controls, dpi: dpi, smartShift: smartShift,
                                       thumbwheelInverted: defaults.bool(forKey: DefaultsKey.logitechMouseThumbwheelInverted))
    }

    // MARK: Output

    /// Re-emits diverted controls as extra mouse buttons at the HID level, so
    /// every tap (Side buttons, Mouse button shortcuts, drag gestures) sees
    /// them exactly like a mouse that reports those buttons itself.
    private func post(_ transitions: [LogitechButtonTransition]) {
        guard AXIsProcessTrusted() else { return }
        for transition in transitions {
            let location = CGEvent(source: nil)?.location ?? .zero
            guard let event = CGEvent(mouseEventSource: eventSource,
                                      mouseType: transition.isDown ? .otherMouseDown : .otherMouseUp,
                                      mouseCursorPosition: location, mouseButton: .center) else { continue }
            event.setIntegerValueField(.mouseEventButtonNumber, value: transition.button)
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.post(tap: .cghidEventTap)
        }
    }

    /// Moves the pointer by a held control's raw movement and reports it as a
    /// drag of that button, the way a real held button would arrive.
    private func postDrag(button: Int64, dx: Int, dy: Int) {
        guard AXIsProcessTrusted() else { return }
        let current = CGEvent(source: nil)?.location ?? .zero
        let target = Self.clampedToDisplays(CGPoint(x: current.x + CGFloat(dx), y: current.y + CGFloat(dy)))
        guard let event = CGEvent(mouseEventSource: eventSource, mouseType: .otherMouseDragged,
                                  mouseCursorPosition: target, mouseButton: .center) else { return }
        event.setIntegerValueField(.mouseEventButtonNumber, value: button)
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy))
        event.post(tap: .cghidEventTap)
    }

    private static func clampedToDisplays(_ point: CGPoint) -> CGPoint {
        var count: UInt32 = 0
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &displays, &count) == .success, count > 0 else { return point }
        let bounds = displays.prefix(Int(count)).map(CGDisplayBounds)
        if bounds.contains(where: { $0.contains(point) }) { return point }
        // Off every display: stop at the nearest edge of the closest one.
        let nearest = bounds.min { distance(point, $0) < distance(point, $1) }!
        return CGPoint(x: min(max(point.x, nearest.minX), nearest.maxX - 1),
                       y: min(max(point.y, nearest.minY), nearest.maxY - 1))
    }

    private static func distance(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }

    private func publish() {
        var summaries: [DeviceSummary] = []
        var batteries: [PeripheralBatteryDevice] = []
        for (registryID, slots) in sessions {
            for (slot, session) in slots.sorted(by: { $0.key < $1.key }) {
                let key = "\(String(registryID, radix: 16)):\(slot)"
                summaries.append(DeviceSummary(
                    id: key, name: session.name ?? "Logitech",
                    battery: session.state == .disconnected ? nil : session.battery,
                    state: session.state,
                    availableControls: LogitechControl.allCases.filter { control in
                        session.availableControls.contains { $0.cid == control.rawValue && $0.isDivertable }
                    },
                    divertedControls: session.divertedControls,
                    dpi: session.currentDPI, dpiRange: session.dpiRange,
                    hasSmartShift: session.featureIndices[.smartShiftEnhanced] != nil,
                    tunableTorque: session.smartShiftCapabilities?.tunableTorque ?? false))
                if session.state != .disconnected,
                   let battery = LogitechBatterySnapshot.device(name: session.name, battery: session.battery, key: key) {
                    batteries.append(battery)
                }
            }
        }
        summaries.sort { $0.id < $1.id }
        if summaries != devices { devices = summaries }
        LogitechBatterySnapshot.publish(batteries)
    }

    // MARK: Observers

    private func installObservers() {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        // Launch notifications skip menu bar apps such as BetterMouse, so the
        // running-application list itself is watched.
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { self?.syncWithPreferences() }
        }
        observers = [
            center.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.sessionIsActive = false
                self?.syncWithPreferences()
            },
            center.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.sessionIsActive = true
                self?.syncWithPreferences()
            },
            // The mouse normally announces its own wake, but a Mac that slept
            // through the mouse's reconnect never heard it.
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.wakeSettleDelay) { self?.rearmAll() }
            },
        ]
    }

    private func removeObservers() {
        let center = NSWorkspace.shared.notificationCenter
        observers.forEach(center.removeObserver)
        observers.removeAll()
        runningAppsObservation?.invalidate()
        runningAppsObservation = nil
    }

    private func rearmAll() {
        guard manager != nil else { return }
        for transport in transports.values {
            if transport.isReceiver {
                announceReceiverDevices(transport)
            } else {
                sessions[transport.registryID]?.values.forEach { $0.start() }
            }
        }
    }
}
