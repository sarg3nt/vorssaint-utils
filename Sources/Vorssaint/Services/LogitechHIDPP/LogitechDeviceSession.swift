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
    /// No reprogrammable controls, or no HID++ 2.0 at all. Battery and wheel
    /// settings still work when the mouse has them.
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
    /// Reverses the thumb wheel in the mouse itself; it keeps scrolling
    /// natively. Off leaves the direction the mouse had.
    var reverseThumbwheel = false
}

/// One HID++ 2.0 mouse: a Bolt receiver slot, or a Bluetooth LE mouse at
/// index 0xFF (issues #4451, #2510).
///
/// A probe finds the features the mouse has, hands back anything a previous
/// driver left diverted, diverts the wanted controls and writes the chosen
/// wheel and DPI settings. Every diversion is temporary: the mouse forgets it
/// when it sleeps or reconnects and announces that, which re-arms the session;
/// a crashed app leaves nothing the next power cycle does not undo. `release`
/// hands every control back and restores the DPI, SmartShift and thumb wheel
/// values the mouse had before this app changed them.
///
/// Requests go out one at a time, each with its own software ID from this
/// app's range, so a late or duplicate reply can never answer a later request
/// and other host software's traffic is told apart from ours. Everything runs
/// on the caller's thread (the main run loop).
final class LogitechDeviceSession {
    /// Software IDs this app stamps on requests. Linux claims 0x1, 0 marks
    /// notifications, and the lower half is left to other host software so
    /// its replies are recognised as foreign.
    static let softwareIDs: ClosedRange<UInt8> = 0x8...0xF
    static let requestTimeout: TimeInterval = 1
    /// OpenLogi waits this long after a reconfiguration broadcast before
    /// re-diverting; earlier writes can be lost while the link settles.
    static let rearmDelay: TimeInterval = 0.2

    /// A request's outcome. A refusal carries the device's error.
    enum Reply {
        case answered(HIDPPFrame)
        case refused(HIDPPError)

        var frame: HIDPPFrame? {
            if case .answered(let frame) = self { return frame }
            return nil
        }
    }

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
    private(set) var tunableTorque = false

    var hasSmartShift: Bool { features[.smartShiftEnhanced] != nil }

    /// Synthetic button presses and releases to post, in order.
    var onTransitions: (([LogitechButtonTransition]) -> Void)?

    /// Anything shown in the settings card or battery list changed.
    var onChange: (() -> Void)?

    private var features: [HIDPPFeature: UInt8] = [:]
    /// Name, features and controls are read once per session; a re-arm only
    /// pings, reclaims and writes the settings again.
    private var identified = false
    private var held: Set<UInt16> = []
    private var limiter = RedivertLimiter()
    private var queue: [(call: HIDPPCall, completion: (Reply) -> Void)] = []
    private var inFlight: (call: HIDPPCall, completion: (Reply) -> Void, softwareID: UInt8, retried: Bool)?
    private var nextSoftwareID = LogitechDeviceSession.softwareIDs.lowerBound
    private var rearmToken = 0

    /// What the mouse had before this app wrote anything, read on the first
    /// probe, so turning a setting off or releasing puts it back.
    private var originalDPI: Int?
    private var originalSmartShift: HIDPPSmartShift?
    private var originalThumbwheelInverted: Bool?
    private var thumbwheel: (diverted: Bool, inverted: Bool)?
    private var wroteDPI = false
    private var wroteSmartShift = false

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

    // MARK: - Lifecycle

    /// Probes the mouse and applies the settings. Also the re-arm path, since
    /// the mouse forgets every diversion when it sleeps or reconnects: any
    /// held button is released first, so a reconnect mid-press never leaves
    /// one stuck down.
    func start() {
        dropPendingWork()
        releaseHeld()
        divertedControls = []
        limiter = RedivertLimiter()
        state = .probing
        onChange?()
        request(HIDPPRequest.ping(data: 0x5A)) { [weak self] reply in
            guard let self else { return }
            switch reply {
            case .answered:
                if self.identified {
                    self.reclaimControls(LogitechControlSupport.reclaimableControls[...])
                } else {
                    self.resolve(Self.wantedFeatures[...]) { self.readIdentity() }
                }
            case .refused(let error) where error.isLegacy:
                // Only a directly addressed device gets here (a receiver's
                // refusal already marked the slot disconnected): it speaks
                // HID++ 1.0 at most, so there is nothing to drive.
                self.finishProbe(as: .unsupported)
            case .refused:
                self.markDisconnected()
            }
        }
    }

    /// Debounced re-arm for "the mouse came back" signals, which often arrive
    /// in pairs (a receiver's arrival notice and the mouse's own broadcast).
    func rearm() {
        rearmToken += 1
        let token = rearmToken
        schedule(Self.rearmDelay) { [weak self] in
            guard let self, self.rearmToken == token else { return }
            self.start()
        }
    }

    /// Applies new preferences to a ready mouse without probing again. A
    /// session stepped aside for another driver gets a fresh chance, since
    /// preference syncs follow that driver quitting.
    func update(settings: LogitechSessionSettings) {
        let previous = self.settings
        self.settings = settings
        switch state {
        case .conflict:
            start()
        case .ready, .unsupported:
            if previous != settings { apply(previous: previous) }
        case .probing, .disconnected:
            break
        }
    }

    func refreshBattery() {
        guard state == .ready || state == .unsupported, let index = features[.unifiedBattery] else { return }
        request(HIDPPRequest.batteryStatus(index: index)) { [weak self] reply in
            guard let self, let frame = reply.frame, let battery = HIDPPParse.unifiedBattery(frame) else { return }
            self.battery = battery
            self.onChange?()
        }
    }

    /// Hands every diverted control back and restores what this app changed,
    /// on quit, when the feature stops and when another driver takes over.
    /// Writes go out without waiting for replies: the app may be about to exit.
    func release() {
        var writes: [HIDPPCall] = []
        if let index = features[.reprogControlsV4] {
            writes += divertedControls.map { HIDPPRequest.setReporting(index: index, cid: $0.rawValue, divert: false) }
        }
        writes += restoreCalls()
        dropPendingWork()
        for call in writes { _ = transport.send(frame(call, softwareID: takeSoftwareID())) }
        divertedControls = []
        wroteDPI = false
        wroteSmartShift = false
        releaseHeld()
    }

    /// The device vanished; nothing can be sent, but held buttons still need
    /// their releases.
    func deviceRemoved() {
        markDisconnected()
    }

    // MARK: - Input

    /// Every input report from the interface this mouse lives on.
    func handle(report: [UInt8]) {
        guard let frame = HIDPPFrame(report: report), addressesThisDevice(frame) else { return }

        if let pending = inFlight {
            if frame.softwareID == pending.softwareID, Self.answers(frame, pending.call) {
                return complete(with: .answered(frame))
            }
            if let error = HIDPPError.parse(frame), error.softwareID == pending.softwareID,
               error.featureIndex == pending.call.featureIndex, error.function == pending.call.function {
                return complete(with: .refused(error))
            }
        }

        if frame.isNotification {
            handleNotification(frame)
        } else if !Self.softwareIDs.contains(frame.softwareID) {
            handleForeignReply(frame)
        }
        // Anything else is a late reply to one of our own requests that was
        // already retried or dropped; it answers nothing now.
    }

    private func addressesThisDevice(_ frame: HIDPPFrame) -> Bool {
        frame.deviceIndex == deviceIndex
            || (acceptsDirectAliases && (frame.deviceIndex == 0x00 || frame.deviceIndex == 0xFF))
    }

    /// Whether a reply with the right software ID really answers `call`.
    /// Replies that echo part of the request (a ping's data byte, the control
    /// a reporting call names) must echo it back.
    private static func answers(_ frame: HIDPPFrame, _ call: HIDPPCall) -> Bool {
        guard frame.featureIndex == call.featureIndex, frame.function == call.function else { return false }
        if call.featureIndex == 0, call.function == 1 {
            return frame.parameters.count > 2 && frame.parameters[2] == call.parameters[2]
        }
        return true
    }

    private func handleNotification(_ frame: HIDPPFrame) {
        if frame.featureIndex == features[.reprogControlsV4], frame.function == 0 {
            let diverted = Set(divertedControls.map(\.rawValue))
            let now = HIDPPParse.divertedButtons(frame).intersection(diverted)
            let transitions = LogitechControlSupport.transitions(from: held, to: now)
            held = now
            if !transitions.isEmpty { onTransitions?(transitions) }
        } else if frame.featureIndex == features[.unifiedBattery], frame.function == 0,
                  let battery = HIDPPParse.unifiedBattery(frame) {
            self.battery = battery
            onChange?()
        } else if frame.featureIndex == features[.wirelessStatus], frame.function == 0 {
            rearm()
        }
    }

    /// Another program changed one of our controls' reporting. Take it back a
    /// few times (it may be a one-off), then step aside: hand back every other
    /// control this app still holds, so none is left diverted with nobody
    /// translating it, and say so.
    private func handleForeignReply(_ frame: HIDPPFrame) {
        guard state == .ready, let index = features[.reprogControlsV4], frame.featureIndex == index,
              frame.function == 3, let cid = HIDPPParse.reportingControl(frame),
              divertedControls.contains(where: { $0.rawValue == cid }) else { return }
        if limiter.allow(at: now()) {
            request(HIDPPRequest.setReporting(index: index, cid: cid, divert: true)) { _ in }
            return
        }
        for control in divertedControls where control.rawValue != cid {
            request(HIDPPRequest.setReporting(index: index, cid: control.rawValue, divert: false)) { _ in }
        }
        divertedControls = []
        releaseHeld()
        state = .conflict
        onChange?()
    }

    // MARK: - Probe

    private func resolve(_ remaining: ArraySlice<HIDPPFeature>, then done: @escaping () -> Void) {
        guard let feature = remaining.first else { return done() }
        request(HIDPPRequest.getFeature(feature)) { [weak self] reply in
            guard let self else { return }
            if let index = reply.frame.flatMap(HIDPPParse.rootFeatureIndex) { self.features[feature] = index }
            self.resolve(remaining.dropFirst(), then: done)
        }
    }

    private func readIdentity() {
        guard let index = features[.deviceName] else { return readBattery() }
        request(HIDPPRequest.nameLength(index: index)) { [weak self] reply in
            guard let self else { return }
            guard let length = reply.frame.flatMap(HIDPPParse.leadingCount), length > 0 else { return self.readBattery() }
            self.readName(index: index, length: length, collected: []) { bytes in
                let name = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .controlCharacters)
                self.name = name.isEmpty ? nil : name
                self.readBattery()
            }
        }
    }

    private func readName(index: UInt8, length: Int, collected: [UInt8], done: @escaping ([UInt8]) -> Void) {
        guard collected.count < length, collected.count <= 0xFF else { return done(collected) }
        request(HIDPPRequest.nameChunk(index: index, offset: UInt8(collected.count))) { [weak self] reply in
            guard let self, let frame = reply.frame, !frame.parameters.isEmpty else { return done(collected) }
            let chunk = frame.parameters.prefix(length - collected.count)
            self.readName(index: index, length: length, collected: collected + chunk, done: done)
        }
    }

    private func readBattery() {
        guard let index = features[.unifiedBattery] else { return readControls() }
        request(HIDPPRequest.batteryStatus(index: index)) { [weak self] reply in
            guard let self else { return }
            self.battery = reply.frame.flatMap(HIDPPParse.unifiedBattery)
            self.readControls()
        }
    }

    private func readControls() {
        guard let index = features[.reprogControlsV4] else { return readWheelSettings() }
        request(HIDPPRequest.controlCount(index: index)) { [weak self] reply in
            guard let self else { return }
            let count = reply.frame.flatMap(HIDPPParse.leadingCount) ?? 0
            self.readControlInfo(index: index, slot: 0, count: count, found: [])
        }
    }

    private func readControlInfo(index: UInt8, slot: Int, count: Int, found: [HIDPPControlInfo]) {
        guard slot < count, slot <= 0xFF else {
            availableControls = found
            return readWheelSettings()
        }
        request(HIDPPRequest.controlInfo(index: index, slot: UInt8(slot))) { [weak self] reply in
            guard let self else { return }
            let info = reply.frame.flatMap(HIDPPParse.controlInfo)
            self.readControlInfo(index: index, slot: slot + 1, count: count, found: found + (info.map { [$0] } ?? []))
        }
    }

    /// DPI range and SmartShift capabilities, plus the values the mouse had
    /// before this app wrote anything.
    private func readWheelSettings() {
        readDPI { [weak self] in
            self?.readSmartShift {
                guard let self else { return }
                self.identified = true
                self.reclaimControls(LogitechControlSupport.reclaimableControls[...])
            }
        }
    }

    private func readDPI(then done: @escaping () -> Void) {
        guard let index = features[.adjustableDPI] else { return done() }
        request(HIDPPRequest.dpiList(index: index)) { [weak self] reply in
            guard let self else { return }
            self.dpiRange = reply.frame.flatMap(HIDPPParse.dpiRange)
            self.request(HIDPPRequest.currentDPI(index: index)) { reply in
                self.originalDPI = reply.frame.flatMap(HIDPPParse.currentDPI)
                done()
            }
        }
    }

    private func readSmartShift(then done: @escaping () -> Void) {
        guard let index = features[.smartShiftEnhanced] else { return done() }
        request(HIDPPRequest.smartShiftCapabilities(index: index)) { [weak self] reply in
            guard let self else { return }
            self.tunableTorque = reply.frame.flatMap(HIDPPParse.smartShiftTunableTorque) ?? false
            self.request(HIDPPRequest.smartShiftStatus(index: index)) { reply in
                self.originalSmartShift = reply.frame.flatMap(HIDPPParse.smartShift)
                done()
            }
        }
    }

    // MARK: - Reclaim

    /// Hands back controls a previous driver (Logi Options+, BetterMouse, a
    /// crashed run) left diverted and this app does not want, so they work
    /// natively again without a mouse power cycle.
    private func reclaimControls(_ remaining: ArraySlice<UInt16>) {
        guard let index = features[.reprogControlsV4] else { return reclaimWheels() }
        let divertable = Set(availableControls.filter(\.isDivertable).map(\.cid))
        let wanted = Set(settings.divertedControls.map(\.rawValue))
        guard let position = remaining.firstIndex(where: { divertable.contains($0) && !wanted.contains($0) }) else {
            return reclaimWheels()
        }
        let cid = remaining[position]
        let rest = remaining[(position + 1)...]
        request(HIDPPRequest.controlReporting(index: index, cid: cid)) { [weak self] reply in
            guard let self else { return }
            if let status = reply.frame.flatMap(HIDPPParse.controlIsDiverted), status.cid == cid, status.diverted {
                self.request(HIDPPRequest.setReporting(index: index, cid: cid, divert: false)) { _ in
                    self.reclaimControls(rest)
                }
            } else {
                self.reclaimControls(rest)
            }
        }
    }

    /// A thumb wheel or main wheel left diverted by another driver stops
    /// scrolling once that driver quits. The main wheel is handed back here;
    /// the thumb wheel's state is read and set in `apply`, together with the
    /// direction the user chose.
    private func reclaimWheels() {
        readThumbwheel { [weak self] in
            self?.reclaimHiResWheel { self?.apply(previous: nil) }
        }
    }

    private func readThumbwheel(then done: @escaping () -> Void) {
        guard let index = features[.thumbwheel] else { return done() }
        request(HIDPPRequest.thumbwheelStatus(index: index)) { [weak self] reply in
            guard let self else { return }
            self.thumbwheel = reply.frame.flatMap(HIDPPParse.thumbwheelStatus)
            if self.originalThumbwheelInverted == nil { self.originalThumbwheelInverted = self.thumbwheel?.inverted }
            done()
        }
    }

    private func reclaimHiResWheel(then done: @escaping () -> Void) {
        guard let index = features[.hiResWheel] else { return done() }
        request(HIDPPRequest.hiResWheelMode(index: index)) { [weak self] reply in
            guard let self, let mode = reply.frame?.parameters.first, mode & 0x01 != 0 else { return done() }
            self.request(HIDPPRequest.setHiResWheelMode(index: index, mode: mode & ~0x01)) { _ in done() }
        }
    }

    // MARK: - Apply

    /// Brings the mouse in line with `settings`. With `previous == nil` (a
    /// fresh probe or re-arm) everything wanted is written; otherwise only
    /// what changed, and a setting switched off goes back to the mouse's own
    /// value. State follows the mouse's replies, so a refused write never
    /// shows as applied.
    private func apply(previous: LogitechSessionSettings?) {
        applyControls(fresh: previous == nil)
        applyThumbwheel()
        applyDPI(previous: previous)
        applySmartShift(previous: previous)
        if previous == nil { finishProbe(as: features[.reprogControlsV4] == nil ? .unsupported : .ready) }
        onChange?()
    }

    private func applyControls(fresh: Bool) {
        guard let index = features[.reprogControlsV4] else { return }
        let wanted = LogitechControlSupport.controlsToDivert(available: availableControls,
                                                             enabled: settings.divertedControls)
        for control in divertedControls where !wanted.contains(control) {
            let releases = LogitechControlSupport.releaseAll(held.intersection([control.rawValue]))
            held.remove(control.rawValue)
            if !releases.isEmpty { onTransitions?(releases) }
            request(HIDPPRequest.setReporting(index: index, cid: control.rawValue, divert: false)) { [weak self] reply in
                guard let self, reply.frame != nil else { return }
                self.divertedControls.removeAll { $0 == control }
                self.onChange?()
            }
        }
        for control in wanted where fresh || !divertedControls.contains(control) {
            request(HIDPPRequest.setReporting(index: index, cid: control.rawValue, divert: true)) { [weak self] reply in
                guard let self, reply.frame != nil, !self.divertedControls.contains(control) else { return }
                self.divertedControls = LogitechControl.allCases.filter { $0 == control || self.divertedControls.contains($0) }
                self.onChange?()
            }
        }
    }

    /// Reverse on writes "inverted"; off goes back to the direction the mouse
    /// had. Either way a thumb wheel another driver left diverted is handed
    /// back to native scrolling.
    private func applyThumbwheel() {
        guard let index = features[.thumbwheel], let current = thumbwheel else { return }
        let target = settings.reverseThumbwheel || (originalThumbwheelInverted ?? false)
        guard current.diverted || current.inverted != target else { return }
        request(HIDPPRequest.thumbwheelNative(index: index, inverted: target)) { [weak self] reply in
            guard reply.frame != nil else { return }
            self?.thumbwheel = (false, target)
        }
    }

    private func applyDPI(previous: LogitechSessionSettings?) {
        guard let index = features[.adjustableDPI] else { return }
        if let dpi = settings.dpi {
            guard previous == nil || previous?.dpi != dpi else { return }
            let target = dpiRange?.nearest(to: dpi) ?? dpi
            request(HIDPPRequest.setDPI(index: index, dpi: target)) { [weak self] reply in
                if reply.frame != nil { self?.wroteDPI = true }
            }
        } else if wroteDPI, let original = originalDPI {
            request(HIDPPRequest.setDPI(index: index, dpi: original)) { [weak self] reply in
                if reply.frame != nil { self?.wroteDPI = false }
            }
        }
    }

    private func applySmartShift(previous: LogitechSessionSettings?) {
        guard let index = features[.smartShiftEnhanced] else { return }
        if let wanted = settings.smartShift {
            guard previous == nil || previous?.smartShift != wanted else { return }
            let value = HIDPPSmartShift(
                ratchet: wanted.ratchet,
                autoDisengage: LogitechControlSupport.clamped(wanted.autoDisengage, to: LogitechControlSupport.autoDisengageRange),
                torque: tunableTorque ? LogitechControlSupport.clamped(wanted.torque, to: LogitechControlSupport.torqueRange) : 0)
            request(HIDPPRequest.setSmartShift(index: index, value)) { [weak self] reply in
                if reply.frame != nil { self?.wroteSmartShift = true }
            }
        } else if wroteSmartShift, let original = originalSmartShift {
            request(HIDPPRequest.setSmartShift(index: index, original)) { [weak self] reply in
                if reply.frame != nil { self?.wroteSmartShift = false }
            }
        }
    }

    /// Writes that put back what this app changed: DPI, SmartShift and the
    /// thumb wheel direction.
    private func restoreCalls() -> [HIDPPCall] {
        var calls: [HIDPPCall] = []
        if wroteDPI, let index = features[.adjustableDPI], let original = originalDPI {
            calls.append(HIDPPRequest.setDPI(index: index, dpi: original))
        }
        if wroteSmartShift, let index = features[.smartShiftEnhanced], let original = originalSmartShift {
            calls.append(HIDPPRequest.setSmartShift(index: index, original))
        }
        if let index = features[.thumbwheel], let current = thumbwheel, let original = originalThumbwheelInverted,
           current.inverted != original {
            calls.append(HIDPPRequest.thumbwheelNative(index: index, inverted: original))
            thumbwheel = (false, original)
        }
        return calls
    }

    private func finishProbe(as finalState: LogitechSessionState) {
        // A write that failed outright already marked the mouse disconnected.
        guard state == .probing else { return }
        state = finalState
        onChange?()
    }

    // MARK: - Requests

    private func takeSoftwareID() -> UInt8 {
        let id = nextSoftwareID
        nextSoftwareID = id == Self.softwareIDs.upperBound ? Self.softwareIDs.lowerBound : id + 1
        return id
    }

    private func frame(_ call: HIDPPCall, softwareID: UInt8) -> [UInt8] {
        HIDPPFrame(deviceIndex: deviceIndex, featureIndex: call.featureIndex, function: call.function,
                   softwareID: softwareID, parameters: call.parameters).encoded(longOnly: transport.longOnly)
    }

    /// Queues a request. The completion gets the reply or the refusal. A
    /// request that times out twice, or that a receiver refuses because the
    /// mouse did not answer, marks the mouse disconnected and drops the rest
    /// of the queue instead of completing.
    private func request(_ call: HIDPPCall, _ completion: @escaping (Reply) -> Void) {
        queue.append((call, completion))
        if inFlight == nil { sendNext() }
    }

    private func sendNext(retrying pending: (call: HIDPPCall, completion: (Reply) -> Void)? = nil) {
        guard let next = pending ?? (queue.isEmpty ? nil : queue.removeFirst()) else { return }
        let softwareID = takeSoftwareID()
        inFlight = (next.call, next.completion, softwareID, pending != nil)
        guard transport.send(frame(next.call, softwareID: softwareID)) else { return markDisconnected() }
        schedule(Self.requestTimeout) { [weak self] in
            guard let self, let current = self.inFlight, current.softwareID == softwareID else { return }
            if current.retried {
                self.markDisconnected()
            } else {
                self.sendNext(retrying: (current.call, current.completion))
            }
        }
    }

    private func complete(with reply: Reply) {
        guard let pending = inFlight else { return }
        inFlight = nil
        if case .refused(let error) = reply, error.isLegacy, !acceptsDirectAliases {
            // The receiver answered for a paired mouse that did not.
            return markDisconnected()
        }
        pending.completion(reply)
        if inFlight == nil { sendNext() }
    }

    /// Forgets queued requests, the one in flight and any pending re-arm. A
    /// late reply to the dropped request carries a software ID nothing waits
    /// for any more, so it answers nothing.
    private func dropPendingWork() {
        queue.removeAll()
        inFlight = nil
        rearmToken += 1
    }

    private func markDisconnected() {
        dropPendingWork()
        divertedControls = []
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
