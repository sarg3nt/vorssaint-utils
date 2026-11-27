// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Sends wire bytes to one HID++ interface. The IOKit adapter implements it in
/// the app; tests use a recording fake.
protocol HIDPPTransporting: AnyObject {
    /// Bluetooth LE mice expose only the long report.
    var longOnly: Bool { get }
    /// False when the device is gone.
    func send(_ bytes: [UInt8]) -> Bool
}

enum LogitechSessionState: Equatable {
    case probing
    case ready
    /// Other host software keeps taking the controls back.
    case conflict
    /// No reprogrammable controls; battery and wheel settings may still work.
    case unsupported
    /// Asleep, switched off, out of range or unplugged.
    case disconnected
}

/// What the user asked of the mouse. `nil` leaves a setting to the device.
struct LogitechSessionSettings: Equatable {
    struct SmartShift: Equatable {
        var ratchet: Bool
        var autoDisengage: Int
        var torque: Int
    }

    var divertedControls: Set<LogitechControl>
    var dpi: Int?
    var smartShift: SmartShift?
    /// Reverses the thumb wheel in the mouse, which still scrolls natively.
    var thumbwheelInverted = false
}

/// One HID++ 2.0 mouse: a Bolt receiver slot, or a Bluetooth LE mouse at
/// index 0xFF. It finds the features it needs, hands back anything a previous
/// driver left diverted, diverts the wanted controls and re-arms them whenever
/// the mouse reports that it lost its host configuration (sleep, power switch,
/// reconnect). Every diversion is temporary, so even a crash heals on the
/// mouse's next power cycle.
///
/// Requests go out one at a time, tagged with this app's software ID, so a
/// reply is never confused with traffic from other host software sharing the
/// device. Everything runs on the caller's thread (the main run loop).
final class LogitechDeviceSession {
    static let softwareID: UInt8 = 0x0B
    static let requestTimeout: TimeInterval = 1
    /// OpenLogi waits this long after a reconfiguration broadcast before
    /// re-diverting; earlier writes can be lost while the link settles.
    static let rearmDelay: TimeInterval = 0.2

    let deviceIndex: UInt8
    private let transport: HIDPPTransporting
    private let acceptsDirectAliases: Bool
    private let now: () -> TimeInterval
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void

    private(set) var settings: LogitechSessionSettings
    private(set) var state: LogitechSessionState = .probing
    private(set) var name: String?
    private(set) var battery: HIDPPBattery?
    private(set) var availableControls: [HIDPPControlInfo] = []
    private(set) var divertedControls: [LogitechControl] = []
    private(set) var dpiRange: HIDPPDPIRange?
    private(set) var currentDPI: Int?
    private(set) var smartShift: HIDPPSmartShift?
    private(set) var smartShiftCapabilities: HIDPPSmartShiftCapabilities?
    private var thumbwheelStatus: (diverted: Bool, inverted: Bool)?

    /// Synthetic button presses and releases to post, in order.
    var onTransitions: (([LogitechButtonTransition]) -> Void)?
    /// Pointer movement while a diverted control is held. Raw-XY diversion
    /// sends that movement here instead of to the cursor, so it can come back
    /// as drags of the held button (macOS never turns real movement into a
    /// drag of a button it did not see go down).
    var onMotion: ((_ button: Int64, _ dx: Int, _ dy: Int) -> Void)?
    /// Anything shown in the settings card or battery list changed.
    var onChange: (() -> Void)?

    private var features: [HIDPPFeature: UInt8] = [:]
    private var held: Set<UInt16> = []
    private var limiter = RedivertLimiter()
    private var queue: [(call: HIDPPCall, completion: (HIDPPFrame?) -> Void)] = []
    private var inFlight: (call: HIDPPCall, completion: (HIDPPFrame?) -> Void, token: Int, retried: Bool)?
    private var nextToken = 0
    private var rearmToken = 0

    private static let wantedFeatures: [HIDPPFeature] = [
        .deviceName, .unifiedBattery, .reprogControlsV4, .wirelessStatus,
        .smartShiftEnhanced, .adjustableDPI, .thumbwheel, .hiResWheel,
    ]

    /// `acceptsDirectAliases` is for a mouse addressed directly at 0xFF: some
    /// firmware answers from index 0x00 instead.
    init(transport: HIDPPTransporting, deviceIndex: UInt8, acceptsDirectAliases: Bool,
         settings: LogitechSessionSettings,
         now: @escaping () -> TimeInterval,
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void) {
        self.transport = transport
        self.deviceIndex = deviceIndex
        self.acceptsDirectAliases = acceptsDirectAliases
        self.settings = settings
        self.now = now
        self.schedule = schedule
    }

    var featureIndices: [HIDPPFeature: UInt8] { features }

    // MARK: Lifecycle

    /// Probes from scratch. Also the re-arm path: the mouse forgets every
    /// diversion when it sleeps or reconnects.
    func start() {
        queue.removeAll()
        inFlight = nil
        state = .probing
        onChange?()
        request(HIDPPRequest.ping(data: 0x5A)) { [weak self] reply in
            guard let self else { return }
            guard reply != nil else { return self.markDisconnected() }
            self.resolve(Self.wantedFeatures[...]) { self.readIdentity() }
        }
    }

    /// Applies new preferences to a ready mouse without probing again.
    func update(settings: LogitechSessionSettings) {
        let previous = self.settings
        self.settings = settings
        guard state == .ready || state == .unsupported, previous != settings else { return }
        apply(previous: previous)
    }

    func refreshBattery() {
        guard state == .ready || state == .unsupported, let index = features[.unifiedBattery] else { return }
        request(HIDPPRequest.batteryStatus(index: index)) { [weak self] reply in
            guard let self, let reply, let battery = HIDPPParse.unifiedBattery(reply) else { return }
            self.battery = battery
            self.onChange?()
        }
    }

    /// Hands every diverted control back to the mouse right now. Used on quit,
    /// when the feature is turned off and when the user unticks a control.
    /// Writes go out without waiting: the app may be about to exit.
    func release() {
        if let index = features[.reprogControlsV4] {
            for control in divertedControls {
                _ = transport.send(frame(HIDPPRequest.setReporting(index: index, cid: control.rawValue, divert: false,
                                                                   rawXY: hasRawXY(control))))
            }
        }
        divertedControls = []
        releaseHeld()
        queue.removeAll()
        inFlight = nil
        rearmToken += 1
    }

    /// The device vanished; nothing can be sent, but held buttons still need
    /// their releases.
    func deviceRemoved() {
        divertedControls = []
        markDisconnected()
    }

    // MARK: Input

    /// Every input report from the interface this mouse lives on.
    func handle(report: [UInt8]) {
        guard let frame = HIDPPFrame(report: report), addressesThisDevice(frame) else { return }

        if let pending = inFlight {
            if frame.softwareID == Self.softwareID,
               frame.featureIndex == pending.call.featureIndex,
               frame.function == pending.call.function {
                return complete(with: frame)
            }
            if let error = HIDPPError.parse(frame), error.softwareID == Self.softwareID,
               error.featureIndex == pending.call.featureIndex, error.function == pending.call.function {
                return complete(with: nil)
            }
        }

        if frame.isNotification {
            handleNotification(frame)
        } else if frame.softwareID != Self.softwareID {
            handleForeignReply(frame)
        }
    }

    private func addressesThisDevice(_ frame: HIDPPFrame) -> Bool {
        frame.deviceIndex == deviceIndex
            || (acceptsDirectAliases && (frame.deviceIndex == 0x00 || frame.deviceIndex == 0xFF))
    }

    private func handleNotification(_ frame: HIDPPFrame) {
        if frame.featureIndex == features[.reprogControlsV4], frame.function == 0 {
            let diverted = Set(divertedControls.map(\.rawValue))
            let now = HIDPPParse.divertedButtons(frame).intersection(diverted)
            let transitions = LogitechControlSupport.transitions(from: held, to: now)
            held = now
            if !transitions.isEmpty { onTransitions?(transitions) }
        } else if frame.featureIndex == features[.reprogControlsV4], frame.function == 1,
                  let button = LogitechControlSupport.dragButton(held: held),
                  let motion = HIDPPParse.rawXY(frame), motion.dx != 0 || motion.dy != 0 {
            onMotion?(button, motion.dx, motion.dy)
        } else if frame.featureIndex == features[.unifiedBattery], frame.function == 0,
                  let battery = HIDPPParse.unifiedBattery(frame) {
            self.battery = battery
            onChange?()
        } else if frame.featureIndex == features[.wirelessStatus], frame.function == 0 {
            scheduleRearm()
        }
    }

    /// Another program changed one of our controls' reporting. Take it back a
    /// few times (it may be a one-off), then step aside and say so.
    private func handleForeignReply(_ frame: HIDPPFrame) {
        guard state == .ready, frame.featureIndex == features[.reprogControlsV4], frame.function == 3,
              let cid = HIDPPParse.reportingChange(frame),
              let control = divertedControls.first(where: { $0.rawValue == cid }),
              let index = features[.reprogControlsV4] else { return }
        if limiter.allow(at: now()) {
            request(HIDPPRequest.setReporting(index: index, cid: control.rawValue, divert: true,
                                              rawXY: hasRawXY(control))) { _ in }
        } else {
            divertedControls = []
            releaseHeld()
            state = .conflict
            onChange?()
        }
    }

    private func scheduleRearm() {
        rearmToken += 1
        let token = rearmToken
        schedule(Self.rearmDelay) { [weak self] in
            guard let self, self.rearmToken == token else { return }
            self.divertedControls = []
            self.releaseHeld()
            self.start()
        }
    }

    // MARK: Probe

    private func resolve(_ remaining: ArraySlice<HIDPPFeature>, then done: @escaping () -> Void) {
        guard let feature = remaining.first else { return done() }
        request(HIDPPRequest.getFeature(feature)) { [weak self] reply in
            guard let self else { return }
            if let reply, let found = HIDPPParse.rootFeature(reply) { self.features[feature] = found.index }
            self.resolve(remaining.dropFirst(), then: done)
        }
    }

    private func readIdentity() {
        guard let index = features[.deviceName] else { return readBattery() }
        request(HIDPPRequest.nameLength(index: index)) { [weak self] reply in
            guard let self else { return }
            guard let reply, let length = HIDPPParse.nameLength(reply), length > 0 else { return self.readBattery() }
            self.readName(index: index, length: length, collected: []) { bytes in
                self.name = String(decoding: bytes, as: UTF8.self)
                self.readBattery()
            }
        }
    }

    private func readName(index: UInt8, length: Int, collected: [UInt8], done: @escaping ([UInt8]) -> Void) {
        guard collected.count < length, collected.count <= 0xFF else { return done(collected) }
        request(HIDPPRequest.nameChunk(index: index, offset: UInt8(collected.count))) { [weak self] reply in
            guard let self, let reply, !reply.parameters.isEmpty else { return done(collected) }
            let chunk = reply.parameters.prefix(length - collected.count)
            self.readName(index: index, length: length, collected: collected + chunk, done: done)
        }
    }

    private func readBattery() {
        guard let index = features[.unifiedBattery] else { return readControls() }
        request(HIDPPRequest.batteryStatus(index: index)) { [weak self] reply in
            guard let self else { return }
            if let reply { self.battery = HIDPPParse.unifiedBattery(reply) }
            self.readControls()
        }
    }

    private func readControls() {
        guard let index = features[.reprogControlsV4] else { return readWheelSettings() }
        request(HIDPPRequest.controlCount(index: index)) { [weak self] reply in
            guard let self else { return }
            let count = reply.flatMap(HIDPPParse.controlCount) ?? 0
            self.readControlInfo(index: index, slot: 0, count: count, found: [])
        }
    }

    private func readControlInfo(index: UInt8, slot: Int, count: Int, found: [HIDPPControlInfo]) {
        guard slot < count, slot <= 0xFF else {
            availableControls = found
            return reclaimControls(Array(LogitechControlSupport.reclaimableControls))
        }
        request(HIDPPRequest.controlInfo(index: index, slot: UInt8(slot))) { [weak self] reply in
            guard let self else { return }
            let info = reply.flatMap(HIDPPParse.controlInfo)
            self.readControlInfo(index: index, slot: slot + 1, count: count, found: found + (info.map { [$0] } ?? []))
        }
    }

    /// Hands back controls a previous driver left diverted and this app does
    /// not want, so they work natively again without a mouse power cycle.
    private func reclaimControls(_ remaining: [UInt16]) {
        guard let index = features[.reprogControlsV4] else { return reclaimWheels() }
        let divertable = Set(availableControls.filter(\.isDivertable).map(\.cid))
        let wanted = Set(settings.divertedControls.map(\.rawValue))
        guard let cid = remaining.first(where: { divertable.contains($0) && !wanted.contains($0) }) else {
            return reclaimWheels()
        }
        let rest = Array(remaining.drop { $0 != cid }.dropFirst())
        request(HIDPPRequest.controlReporting(index: index, cid: cid)) { [weak self] reply in
            guard let self else { return }
            if let reply, let status = HIDPPParse.controlIsDiverted(reply), status.cid == cid, status.diverted {
                self.request(HIDPPRequest.setReporting(index: index, cid: cid, divert: false)) { _ in
                    self.reclaimControls(rest)
                }
            } else {
                self.reclaimControls(rest)
            }
        }
    }

    /// A thumbwheel or main wheel left diverted by another driver stops
    /// scrolling once that driver quits. The main wheel is handed back here;
    /// the thumbwheel's state is read and set in `apply`, together with the
    /// direction the user chose.
    private func reclaimWheels() {
        readThumbwheel { [weak self] in self?.reclaimHiResWheel { self?.readWheelSettings() } }
    }

    private func readThumbwheel(then done: @escaping () -> Void) {
        guard let index = features[.thumbwheel] else { return done() }
        request(HIDPPRequest.thumbwheelStatus(index: index)) { [weak self] reply in
            self?.thumbwheelStatus = reply.flatMap(HIDPPParse.thumbwheelStatus)
            done()
        }
    }

    private func reclaimHiResWheel(then done: @escaping () -> Void) {
        guard let index = features[.hiResWheel] else { return done() }
        request(HIDPPRequest.hiResWheelMode(index: index)) { [weak self] reply in
            guard let self, let mode = reply?.parameters.first, mode & 0x01 != 0 else { return done() }
            self.request(HIDPPRequest.setHiResWheelMode(index: index, mode: mode & ~0x01)) { _ in done() }
        }
    }

    private func readWheelSettings() {
        readDPI { [weak self] in self?.readSmartShift { self?.apply(previous: nil) } }
    }

    private func readDPI(then done: @escaping () -> Void) {
        guard let index = features[.adjustableDPI] else { return done() }
        request(HIDPPRequest.dpiList(index: index)) { [weak self] reply in
            guard let self else { return }
            self.dpiRange = reply.flatMap(HIDPPParse.dpiRange)
            self.request(HIDPPRequest.currentDPI(index: index)) { reply in
                self.currentDPI = reply.flatMap(HIDPPParse.currentDPI)
                done()
            }
        }
    }

    private func readSmartShift(then done: @escaping () -> Void) {
        guard let index = features[.smartShiftEnhanced] else { return done() }
        request(HIDPPRequest.smartShiftCapabilities(index: index)) { [weak self] reply in
            guard let self else { return }
            self.smartShiftCapabilities = reply.flatMap(HIDPPParse.smartShiftCapabilities)
            self.request(HIDPPRequest.smartShiftStatus(index: index)) { reply in
                self.smartShift = reply.flatMap(HIDPPParse.smartShift)
                done()
            }
        }
    }

    // MARK: Apply

    /// Brings the mouse in line with `settings`. With `previous == nil` (a
    /// fresh probe or re-arm) everything wanted is written; otherwise only
    /// what changed.
    private func apply(previous: LogitechSessionSettings?) {
        if let index = features[.reprogControlsV4] {
            let wanted = LogitechControlSupport.controlsToDivert(available: availableControls,
                                                                  enabled: settings.divertedControls)
            let dropped = divertedControls.filter { !wanted.contains($0) }
            let added = previous == nil ? wanted : wanted.filter { !divertedControls.contains($0) }
            for control in dropped {
                let releases = LogitechControlSupport.releaseAll(held.intersection([control.rawValue]))
                held.remove(control.rawValue)
                if !releases.isEmpty { onTransitions?(releases) }
                request(HIDPPRequest.setReporting(index: index, cid: control.rawValue, divert: false,
                                                  rawXY: hasRawXY(control))) { _ in }
            }
            for control in added {
                request(HIDPPRequest.setReporting(index: index, cid: control.rawValue, divert: true,
                                                  rawXY: hasRawXY(control))) { _ in }
            }
            divertedControls = wanted
        }

        if let index = features[.thumbwheel] {
            let inverted = settings.thumbwheelInverted
            let needsWrite = previous.map { $0.thumbwheelInverted != inverted }
                ?? (thumbwheelStatus.map { $0.diverted || $0.inverted != inverted } ?? false)
            if needsWrite {
                request(HIDPPRequest.thumbwheelNative(index: index, inverted: inverted)) { [weak self] reply in
                    guard reply != nil else { return }
                    self?.thumbwheelStatus = (false, inverted)
                }
            }
        }

        if let dpi = settings.dpi, previous == nil || previous?.dpi != dpi,
           let index = features[.adjustableDPI] {
            let target = dpiRange?.nearest(to: dpi) ?? dpi
            request(HIDPPRequest.setDPI(index: index, dpi: target)) { [weak self] reply in
                guard let self, reply != nil else { return }
                self.currentDPI = target
                self.onChange?()
            }
        }

        if let wanted = settings.smartShift, previous == nil || previous?.smartShift != wanted,
           let index = features[.smartShiftEnhanced] {
            let tunable = smartShiftCapabilities?.tunableTorque ?? false
            let disengage = LogitechControlSupport.clampedAutoDisengage(wanted.autoDisengage)
            let torque = tunable ? LogitechControlSupport.clampedTorque(wanted.torque) : 0
            request(HIDPPRequest.setSmartShift(index: index, ratchet: wanted.ratchet,
                                               autoDisengage: disengage, torque: torque)) { [weak self] reply in
                guard let self, reply != nil else { return }
                self.smartShift = HIDPPSmartShift(ratchet: wanted.ratchet, autoDisengage: disengage,
                                                  torque: tunable ? torque : (self.smartShift?.torque ?? 0))
                self.onChange?()
            }
        }

        if previous == nil {
            state = features[.reprogControlsV4] == nil ? .unsupported : .ready
        }
        onChange?()
    }

    private func hasRawXY(_ control: LogitechControl) -> Bool {
        availableControls.contains { $0.cid == control.rawValue && $0.hasRawXY }
    }

    // MARK: Requests

    private func frame(_ call: HIDPPCall) -> [UInt8] {
        HIDPPFrame(deviceIndex: deviceIndex, featureIndex: call.featureIndex, function: call.function,
                   softwareID: Self.softwareID, parameters: call.parameters).encoded(longOnly: transport.longOnly)
    }

    /// Queues a request. The completion gets the reply, or nil when the device
    /// refused it. A request that times out twice marks the mouse disconnected
    /// and drops the rest of the queue instead of completing.
    private func request(_ call: HIDPPCall, _ completion: @escaping (HIDPPFrame?) -> Void) {
        queue.append((call, completion))
        if inFlight == nil { sendNext() }
    }

    private func sendNext(retrying pending: (call: HIDPPCall, completion: (HIDPPFrame?) -> Void)? = nil) {
        guard let next = pending ?? (queue.isEmpty ? nil : queue.removeFirst()) else { return }
        nextToken += 1
        let token = nextToken
        inFlight = (next.call, next.completion, token, pending != nil)
        guard transport.send(frame(next.call)) else { return markDisconnected() }
        schedule(Self.requestTimeout) { [weak self] in
            guard let self, let current = self.inFlight, current.token == token else { return }
            if current.retried {
                self.markDisconnected()
            } else {
                self.sendNext(retrying: (current.call, current.completion))
            }
        }
    }

    private func complete(with reply: HIDPPFrame?) {
        guard let pending = inFlight else { return }
        inFlight = nil
        pending.completion(reply)
        if inFlight == nil { sendNext() }
    }

    private func markDisconnected() {
        divertedControls = []
        queue.removeAll()
        inFlight = nil
        releaseHeld()
        guard state != .disconnected else { return }
        state = .disconnected
        onChange?()
    }

    private func releaseHeld() {
        let releases = LogitechControlSupport.releaseAll(held)
        held = []
        if !releases.isEmpty { onTransitions?(releases) }
    }
}
