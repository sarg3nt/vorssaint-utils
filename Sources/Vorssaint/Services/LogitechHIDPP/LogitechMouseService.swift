// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Foundation
import IOKit.hid
import os

/// Drives Logitech HID++ mice so their hidden controls (the MX Master 4 haptic
/// panel, and on request the gesture and wheel mode buttons) arrive as
/// ordinary extra mouse buttons, applies DPI, SmartShift and thumb wheel
/// preferences, and publishes battery readings for the peripheral battery
/// list (issues #4451, #2510).
///
/// One IOHIDManager matches Logitech's HID++ collections; each Bolt receiver
/// or Bluetooth mouse is opened without seizing it, and every mouse gets a
/// `LogitechDeviceSession`. Nothing runs while the feature is off, while this
/// login session is switched away, or while another driver (Logi Options+,
/// BetterMouse) is running; in each of those cases every control is handed
/// back and every value this app wrote is restored.
///
/// Re-posted buttons carry no source marker on purpose: Side buttons, Mouse
/// button shortcuts and the drag gestures must treat them exactly like a mouse
/// that reports those buttons itself.
final class LogitechMouseService: ObservableObject {
    static let shared = LogitechMouseService()

    struct DeviceSummary: Identifiable, Equatable {
        let id: String
        let name: String
        let battery: HIDPPBattery?
        let state: LogitechSessionState
        let availableControls: [LogitechControl]
        let dpiRange: HIDPPDPIRange?
        let tunableTorque: Bool
    }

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
    private var openFailures: [UInt64: LogitechAccessState] = [:]
    /// Probe retries per Bluetooth mouse that opened but does not answer yet.
    private var retryAttempts: [UInt64: Int] = [:]
    private var lastLoggedStates: [String: LogitechSessionState] = [:]
    private var observers: [NSObjectProtocol] = []
    private var runningAppsObservation: NSKeyValueObservation?
    private var batteryTimer: Timer?
    private var loggedDroppedPost = false
    private let eventSource = CGEventSource(stateID: .hidSystemState)

    /// Read by the drag tap on the pointer thread, so guarded by `tapLock`.
    private let tapLock = NSLock()
    private var heldButtons = LogitechHeldButtons()
    private var dragTap: CFMachPort?
    private var dragTapSource: CFRunLoopSource?

    private init() {
        SessionActivity.shared.onChange { [weak self] _ in
            self?.syncWithPreferences()
        }
    }

    // MARK: - Lifecycle

    /// Read from the drag tap's thread as well; both reads are thread-safe.
    private var featureWanted: Bool {
        AppFeature.logitechMouse.isAvailable && UserDefaults.standard.bool(forKey: DefaultsKey.logitechMouseEnabled)
    }

    func syncWithPreferences() {
        guard featureWanted else {
            stop()
            removeObservers()
            return
        }
        installObservers()
        let conflict = LogitechControlSupport.conflictingAppName(
            runningBundleIDs: NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        if conflictingApp != conflict { conflictingApp = conflict }
        guard SessionActivity.shared.isActive, conflict == nil else {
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

    /// Hands every control back and restores the mouse before the app quits,
    /// Cleaning Mode starts or the app uninstalls itself.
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
        batteryTimer = Timer.scheduledTimer(withTimeInterval: Self.batteryRefreshInterval, repeats: true) { [weak self] _ in
            self?.allSessions.forEach { $0.refreshBattery() }
        }
        publishAccessState()
    }

    private func stop() {
        batteryTimer?.invalidate()
        batteryTimer = nil
        allSessions.forEach { $0.release() }
        sessions.removeAll()
        retryAttempts.removeAll()
        lastLoggedStates.removeAll()
        openFailures.removeAll()
        tapLock.withLock { heldButtons.removeAll() }
        removeDragTap()
        transports.values.forEach { $0.close() }
        transports.removeAll()
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        manager = nil
        publishAccessState()
        publish()
    }

    private var allSessions: [LogitechDeviceSession] {
        sessions.values.flatMap(\.values)
    }

    private func currentSettings() -> LogitechSessionSettings {
        LogitechControlSupport.settings(accessibilityTrusted: AXIsProcessTrusted(),
                                        stringsFor: defaults.stringArray(forKey:),
                                        boolFor: defaults.bool(forKey:),
                                        intFor: defaults.integer(forKey:))
    }

    // MARK: - Devices

    private static let deviceMatched: IOHIDDeviceCallback = { context, _, _, device in
        guard let context else { return }
        Unmanaged<LogitechMouseService>.fromOpaque(context).takeUnretainedValue().attach(device)
    }

    private static let deviceRemoved: IOHIDDeviceCallback = { context, _, _, device in
        guard let context else { return }
        Unmanaged<LogitechMouseService>.fromOpaque(context).takeUnretainedValue().detach(device)
    }

    private func attach(_ device: IOHIDDevice) {
        guard let id = LogitechHIDTransport.registryID(of: device), transports[id] == nil else { return }
        let transport = LogitechHIDTransport(device: device, registryID: id)
        guard transport.isPointingDeviceOrReceiver else { return }
        let result = transport.open()
        guard result == kIOReturnSuccess else {
            openFailures[id] = LogitechControlSupport.accessState(forOpenResult: result)
            Self.log.error("IOHIDDeviceOpen \(transport.productID, privacy: .public) failed: \(result, privacy: .public)")
            publishAccessState()
            return
        }
        openFailures[id] = nil
        transports[id] = transport
        sessions[id] = [:]
        transport.onReport = { [weak self, weak transport] report in
            guard let self, let transport else { return }
            self.route(report, from: transport)
        }
        publishAccessState()
        if transport.isReceiver {
            announceReceiverDevices(transport)
        } else {
            startSession(on: transport, deviceIndex: 0xFF)
        }
    }

    /// Found by identity rather than registry ID: the entry may already be
    /// gone from the registry when its removal is reported.
    private func detach(_ device: IOHIDDevice) {
        guard let (id, transport) = transports.first(where: { CFEqual($0.value.device, device) }) else { return }
        sessions[id]?.values.forEach { $0.deviceRemoved() }
        sessions[id] = nil
        retryAttempts[id] = nil
        transport.close()
        transports[id] = nil
        publishAccessState()
        publish()
    }

    private func announceReceiverDevices(_ transport: LogitechHIDTransport) {
        guard transport.send(HIDPPRequest.receiverEnableNotifications()),
              transport.send(HIDPPRequest.receiverAnnounceDevices()) else {
            Self.log.error("Bolt receiver did not take its setup writes")
            return
        }
    }

    private func route(_ report: [UInt8], from transport: LogitechHIDTransport) {
        guard transport.isReceiver, let connection = HIDPPParse.receiverConnection(report) else {
            sessions[transport.registryID]?.values.forEach { $0.handle(report: report) }
            return
        }
        let existing = sessions[transport.registryID]?[connection.slot]
        switch LogitechControlSupport.receiverAction(online: connection.online, kind: connection.kind,
                                                     hasSession: existing != nil) {
        case .create: startSession(on: transport, deviceIndex: connection.slot)
        case .rearm: existing?.rearm()
        case .remove: existing?.deviceRemoved()
        case .ignore: break
        }
        publish()
    }

    private func startSession(on transport: LogitechHIDTransport, deviceIndex: UInt8) {
        let session = LogitechDeviceSession(
            transport: transport, deviceIndex: deviceIndex, acceptsDirectAliases: !transport.isReceiver,
            settings: currentSettings(),
            now: { ProcessInfo.processInfo.systemUptime },
            schedule: { delay, block in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: block) })
        session.onTransitions = { [weak self] in self?.post($0) }
        session.onChange = { [weak self, weak session, weak transport] in
            guard let self, let session, let transport else { return }
            self.sessionChanged(session, on: transport)
            self.publish()
        }
        sessions[transport.registryID, default: [:]][deviceIndex] = session
        session.start()
    }

    /// Logs each state change, and retries a Bluetooth mouse that opened but
    /// did not answer. A fresh pairing can take a few seconds to carry HID++,
    /// and unlike a Bolt receiver, Bluetooth sends no notice when it is ready.
    private func sessionChanged(_ session: LogitechDeviceSession, on transport: LogitechHIDTransport) {
        let id = transport.registryID
        let key = "\(id):\(session.deviceIndex)"
        if lastLoggedStates[key] != session.state {
            lastLoggedStates[key] = session.state
            Self.log.info("\(transport.isReceiver ? "bolt" : "direct", privacy: .public) \(session.deviceIndex, privacy: .public): \(String(describing: session.state), privacy: .public)")
        }
        guard !transport.isReceiver else { return }
        switch session.state {
        case .ready, .unsupported:
            retryAttempts[id] = nil
        case .disconnected:
            let attempt = retryAttempts[id, default: 0]
            retryAttempts[id] = attempt + 1
            let delay = LogitechControlSupport.probeRetryDelay(attempt: attempt)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak session] in
                guard let self, let session, self.sessions[id]?[session.deviceIndex] === session,
                      session.state == .disconnected else { return }
                session.start()
            }
        case .probing, .conflict:
            break
        }
    }

    // MARK: - Output

    /// Re-emits diverted controls as extra mouse buttons at the HID level, so
    /// every tap sees them as hardware buttons. The held set is updated even
    /// when nothing can be posted, so no drag outlives its button.
    private func post(_ transitions: [LogitechButtonTransition]) {
        tapLock.withLock { transitions.forEach { heldButtons.apply($0) } }
        defer { updateDragTap() }
        guard AXIsProcessTrusted() else {
            if !loggedDroppedPost {
                loggedDroppedPost = true
                Self.log.error("Logitech button dropped: Accessibility is not granted")
            }
            return
        }
        let location = CGEvent(source: nil)?.location ?? .zero
        for transition in transitions {
            guard let event = CGEvent(mouseEventSource: eventSource,
                                      mouseType: transition.isDown ? .otherMouseDown : .otherMouseUp,
                                      mouseCursorPosition: location, mouseButton: .center) else { continue }
            event.setIntegerValueField(.mouseEventButtonNumber, value: transition.button)
            // Diverted presses come one at a time; a click count above one
            // is the system's job for real buttons and has no source here.
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Held-button drags (pointer thread)

    /// macOS turns real pointer movement into drags only for buttons it saw
    /// go down at the hardware level, and a posted press is not one of them.
    /// While a diverted control is held, a tap at the head of the HID stream
    /// relabels each move as a drag of that button, so the Spaces gesture and
    /// any app see exactly what a mouse with that button would send. The tap
    /// exists only while a button is held and is served on the pointer
    /// thread, like every tap standing in the path of ordinary pointer events.
    private func updateDragTap() {
        let wanted = tapLock.withLock { !heldButtons.isEmpty }
        guard wanted else { return removeDragTap() }
        guard tapLock.withLock({ dragTap }) == nil else { return }
        let mask = CGEventMask(1 << CGEventType.mouseMoved.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: Self.dragTapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            Self.log.error("Could not create the Logitech drag tap")
            return
        }
        tapLock.withLock {
            dragTap = tap
            dragTapSource = source
        }
        PointerTapRunLoop.add(source)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    /// Lets go of the port before switching it off, so the disable notice
    /// that follows reads as deliberate and is not recovered.
    private func removeDragTap() {
        let (tap, source) = tapLock.withLock { () -> (CFMachPort?, CFRunLoopSource?) in
            defer { dragTap = nil; dragTapSource = nil }
            return (dragTap, dragTapSource)
        }
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source { PointerTapRunLoop.remove(source, invalidating: tap) }
    }

    private static let dragTapCallback: CGEventTapCallBack = { _, type, event, info in
        guard let info else { return Unmanaged.passUnretained(event) }
        return Unmanaged<LogitechMouseService>.fromOpaque(info).takeUnretainedValue().handleDragTap(type: type, event: event)
    }

    private func handleDragTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let (port, held) = tapLock.withLock { (dragTap, !heldButtons.isEmpty) }
            let shouldRun = held && SessionActivitySupport.tapShouldRun(featureWanted: featureWanted,
                                                                       accessibilityGranted: AXIsProcessTrusted(),
                                                                       sessionIsActive: SessionActivity.shared.isActive)
            switch SessionActivitySupport.disabledTapRecovery(tapHeld: port != nil, tapShouldRun: shouldRun) {
            case .rearm:
                if let port { CGEvent.tapEnable(tap: port, enable: true) }
            case .tearDown:
                DispatchQueue.main.async { [weak self] in
                    self?.removeDragTap()
                    self?.syncWithPreferences()
                }
            case .leaveStopped:
                break
            }
            return Unmanaged.passUnretained(event)
        }
        guard type == .mouseMoved, let button = tapLock.withLock({ heldButtons.dragButton }) else {
            return Unmanaged.passUnretained(event)
        }
        event.type = .otherMouseDragged
        event.setIntegerValueField(.mouseEventButtonNumber, value: button)
        return Unmanaged.passUnretained(event)
    }

    // MARK: - Published state

    private func publishAccessState() {
        let state = LogitechControlSupport.cardAccessState(openDevices: transports.count,
                                                           failures: Array(openFailures.values))
        if accessState != state { accessState = state }
    }

    private func publish() {
        let fallbackName = FeatureStrings.logitechMouse(L10n.shared.language).fallbackName
        var summaries: [DeviceSummary] = []
        var batteries: [PeripheralBatteryDevice] = []
        for (registryID, slots) in sessions {
            for (slot, session) in slots {
                // A receiver or device without HID++ 2.0 (a Unifying receiver,
                // an older mouse) never identifies itself; it is not shown.
                if session.state == .unsupported, session.name == nil { continue }
                let key = "\(String(registryID, radix: 16)):\(slot)"
                let name = session.name ?? fallbackName
                let connected = session.state != .disconnected
                summaries.append(DeviceSummary(
                    id: key, name: name, battery: connected ? session.battery : nil, state: session.state,
                    availableControls: LogitechControl.allCases.filter { control in
                        session.availableControls.contains { $0.cid == control.rawValue && $0.isDivertable }
                    },
                    dpiRange: session.dpiRange,
                    tunableTorque: session.hasSmartShift && session.tunableTorque))
                if connected, let battery = LogitechBatterySnapshot.device(name: name, battery: session.battery, key: key) {
                    batteries.append(battery)
                }
            }
        }
        summaries.sort { $0.id < $1.id }
        if summaries != devices { devices = summaries }
        LogitechBatterySnapshot.publish(batteries)
    }

    // MARK: - Observers

    private func installObservers() {
        guard observers.isEmpty else { return }
        // Launch notifications skip menu bar apps such as BetterMouse, so the
        // running-application list itself is watched.
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { self?.syncWithPreferences() }
        }
        observers = [
            // The mouse normally announces its own wake, but a Mac that slept
            // through the mouse's reconnect never heard it.
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                              object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.wakeSettleDelay) { self?.rearmAll() }
            },
        ]
    }

    private func removeObservers() {
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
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
                sessions[transport.registryID]?.values.forEach { $0.rearm() }
            }
        }
    }
}
