// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import IOKit
import IOKit.hidsystem
import os

/// What the Keyboard Layers page shows about the running feature.
enum KeyLayersStatus: Equatable {
    case off
    case running
    case needsAccessibility
    case waitingForKeyboard
    /// Another mapping (the Super Key, or one made elsewhere) already owns these
    /// layer keys, by key code.
    case conflict(Set<UInt16>)
    case inconsistentKeyboards
    case systemRefused
}

/// QMK-style layers on any Mac keyboard.
///
/// Two halves, like the Super Key: the keyboard mapping table turns each layer
/// key into a spare function key (`KeyLayerHIDMapping`), and an event tap feeds
/// every key event through `KeyLayerEngine`, rewriting events in place so
/// timestamps, autorepeat and the event source all stay real. Nothing is
/// installed while the feature is off, and the mapping comes out whenever it
/// goes off, the session ends or the app quits.
final class KeyLayersService: ObservableObject {
    static let shared = KeyLayersService()

    @Published private(set) var status: KeyLayersStatus = .off
    @Published private(set) var activeLayerIDs: Set<UUID> = []
    /// True while the Super Key is on, which widens every layer key to all
    /// keyboards (see `KeyLayerHIDMappingSupport.entries`).
    @Published private(set) var scopesWidenedForSuperKey = false
    /// The last physical key pressed, for the editor's live preview. Only
    /// published while something asked for it.
    @Published private(set) var lastPressedKeyCode: UInt16?
    var publishesPressedKeys = false {
        didSet { stateLock.withLock { reportPresses = publishesPressedKeys } }
    }

    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "vorssaint", category: "KeyLayers")

    // Tap thread state, guarded by stateLock.
    private let stateLock = NSLock()
    private var engine = KeyLayerEngine(configuration: KeyLayerConfiguration(layers: []))
    private var triggerLayers: [UInt16: UUID] = [:]
    private var capturing = false
    private var reportPresses = false

    // Lifecycle, guarded by lifecycleLock.
    private let lifecycleLock = NSLock()
    private var tap: CFMachPort?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?
    /// The tap thread is on its way out; a start meanwhile restarts it after.
    private var tapStopping = false
    private var pendingTapRestart = false

    // Main thread.
    private var appliedConfiguration: KeyLayerConfiguration?
    private var appliedEntries: [KeyLayerHIDEntry] = []
    private var wakeObserver: NSObjectProtocol?
    private var holdWatchdog: DispatchWorkItem?
    private var keyboardRetry: DispatchWorkItem?

    /// Writes happen off main, in order. `mappingGuard` is touched only there.
    private let mappingQueue = DispatchQueue(label: "com.vorssaint.utils.key-layers-mapping")
    private var mappingGuard: KeyLayerMappingGuard.Handle?
    private var mappingGeneration: UInt = 0

    private init() {
        SessionActivity.shared.onChange { [weak self] _ in self?.syncWithPreferences() }
    }

    // MARK: - Lifecycle

    func syncWithPreferences() {
        let defaults = UserDefaults.standard
        let enabled = AppFeature.keyboardLayers.isAvailable
            && defaults.bool(forKey: DefaultsKey.keyLayersEnabled)
            && SessionActivity.shared.isActive
        guard enabled else {
            stop()
            return
        }
        guard AXIsProcessTrusted() else {
            stop()
            status = .needsAccessibility
            return
        }
        let superKeyOn = AppFeature.superKey.isAvailable && defaults.bool(forKey: DefaultsKey.superKeyEnabled)
        var configuration = KeyLayerStorage.load(from: defaults)
        // The Super Key's own key is never a layer key while it is on: it owns
        // that key, and its table entry would otherwise read as a conflict.
        let superKeySource = SuperKeySource.sanitized(defaults.string(forKey: DefaultsKey.superKeySource))
        var superKeyConflicts: Set<UInt16> = []
        if superKeyOn {
            for index in configuration.layers.indices
            where configuration.layers[index].trigger?.keyCode == UInt16(superKeySource.keyCode) {
                superKeyConflicts.insert(UInt16(superKeySource.keyCode))
                configuration.layers[index].trigger = nil
            }
        }
        scopesWidenedForSuperKey = superKeyOn
        let entries = KeyLayerHIDMappingSupport.entries(for: configuration, widenScopes: superKeyOn)
        let deadTap = lifecycleLock.withLock { tap.map { !CGEvent.tapIsEnabled(tap: $0) } ?? false }
        if deadTap { stopTap() }

        if configuration != appliedConfiguration {
            let releases = stateLock.withLock { () -> [KeyLayerEngine.Decision] in
                let releases = engine.reset()
                engine = KeyLayerEngine(configuration: configuration)
                triggerLayers = KeyLayerHIDMappingSupport.layerIDs(for: configuration)
                return releases
            }
            perform(releases)
            appliedConfiguration = configuration
        }
        startTap()
        if entries != appliedEntries || !mappingSettled {
            appliedEntries = entries
            applyMapping(entries, extraConflicts: superKeyConflicts)
        } else if !superKeyConflicts.isEmpty {
            status = .conflict(superKeyConflicts)
        }
        observeWake()
    }

    /// Quitting takes the mapping out on the spot.
    func suspend() {
        stop(synchronously: true)
    }

    private func stop(synchronously: Bool = false) {
        cancelWatchdogs()
        stopTap()
        let releases = stateLock.withLock { () -> [KeyLayerEngine.Decision] in
            capturing = false
            return engine.reset()
        }
        perform(releases)
        appliedConfiguration = nil
        appliedEntries = []
        mappingGeneration &+= 1
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        let clear = { [weak self] in
            guard let self else { return }
            if let handle = self.mappingGuard {
                // The guard clears for us; a failed guard falls back to a direct clear.
                if !handle.stop() { KeyLayerHIDMapping.clear() }
                self.mappingGuard = nil
            } else if UserDefaults.standard.bool(forKey: DefaultsKey.keyLayersMappingApplied) {
                KeyLayerHIDMapping.clear()
            }
            UserDefaults.standard.set(false, forKey: DefaultsKey.keyLayersMappingApplied)
        }
        if synchronously { mappingQueue.sync(execute: clear) } else { mappingQueue.async(execute: clear) }
        status = .off
        activeLayerIDs = []
    }

    // MARK: - Mapping

    /// The mapping is in place, or refused for a reason a retry won't change.
    private var mappingSettled: Bool {
        switch status {
        case .running, .conflict: return true
        default: return false
        }
    }

    private func applyMapping(_ entries: [KeyLayerHIDEntry], extraConflicts: Set<UInt16>) {
        keyboardRetry?.cancel()
        keyboardRetry = nil
        let generation = mappingGeneration
        let clearsCapsLock = entries.contains { $0.source == 0x700000039 }
        mappingQueue.async { [weak self] in
            guard let self else { return }
            if self.mappingGuard == nil, !entries.isEmpty {
                self.mappingGuard = KeyLayerMappingGuard.start()
                guard self.mappingGuard != nil else {
                    DispatchQueue.main.async { self.finishMapping(.systemRefused, generation: generation,
                                                                  extraConflicts: extraConflicts) }
                    return
                }
            }
            // Written ahead: a crash mid-write leaves the next launch allowed to clean.
            UserDefaults.standard.set(true, forKey: DefaultsKey.keyLayersMappingApplied)
            let result = KeyLayerHIDMapping.apply(entries)
            if result == .applied, clearsCapsLock { Self.setCapsLock(false) }
            DispatchQueue.main.async {
                self.finishMapping(result, generation: generation, extraConflicts: extraConflicts)
            }
        }
    }

    private func finishMapping(_ result: KeyLayerHIDMapping.Result, generation: UInt,
                               extraConflicts: Set<UInt16>) {
        guard generation == mappingGeneration else { return }
        stateLock.withLock { capturing = result == .applied }
        switch result {
        case .applied:
            status = extraConflicts.isEmpty ? .running : .conflict(extraConflicts)
        case .noKeyboard:
            status = .waitingForKeyboard
            let retry = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.applyMapping(self.appliedEntries, extraConflicts: extraConflicts)
            }
            keyboardRetry = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: retry)
        case .conflict(let usages):
            let keyCodes = Set(usages.compactMap { usage in
                KeyLayerKeys.keyCodeForHIDUsage[UInt8(truncatingIfNeeded: usage & 0xFF)]
            })
            status = .conflict(keyCodes.union(extraConflicts))
        case .inconsistent:
            status = .inconsistentKeyboards
        case .systemRefused:
            logger.error("The keyboard mapping for layer keys was refused")
            status = .systemRefused
        }
    }

    /// Sleep can bring a keyboard back without its mapping; waking is the
    /// moment to put it back and to forget any hold whose release was lost.
    private func observeWake() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.resetEngine()
            self.applyMapping(self.appliedEntries, extraConflicts: [])
        }
    }

    // MARK: - Tap

    private func startTap() {
        let thread = lifecycleLock.withLock { () -> Thread? in
            guard tapThread == nil else {
                if tapStopping { pendingTapRestart = true }
                return nil
            }
            let thread = Thread { [weak self] in self?.runEventTap() }
            thread.name = "Vorssaint Keyboard Layers"
            thread.qualityOfService = .userInteractive
            tapThread = thread
            return thread
        }
        thread?.start()
    }

    private func stopTap() {
        let runLoop = lifecycleLock.withLock { () -> CFRunLoop? in
            if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
            if tapThread != nil { tapStopping = true }
            pendingTapRestart = false
            return tapRunLoop
        }
        if let runLoop {
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { CFRunLoopStop(runLoop) }
            CFRunLoopWakeUp(runLoop)
        }
    }

    private func runEventTap() {
        autoreleasepool {
            let runLoop = CFRunLoopGetCurrent()
            let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
                | (CGEventMask(1) << CGEventType.keyUp.rawValue)
                | (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
            // Tail of the HID stage, like the Super Key: after raw filters such
            // as Keyboard Debounce, before every session shortcut consumer.
            guard let tap = CGEvent.tapCreate(
                tap: .cghidEventTap, place: .tailAppendEventTap, options: .defaultTap,
                eventsOfInterest: mask,
                callback: { _, type, event, userInfo in
                    guard let userInfo else { return Unmanaged.passUnretained(event) }
                    return Unmanaged<KeyLayersService>.fromOpaque(userInfo).takeUnretainedValue()
                        .handle(type: type, event: event)
                },
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            ) else {
                lifecycleLock.withLock {
                    tapThread = nil
                    tapStopping = false
                }
                DispatchQueue.main.async { [weak self] in self?.status = .systemRefused }
                return
            }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            lifecycleLock.withLock {
                self.tap = tap
                self.tapRunLoop = runLoop
            }
            CFRunLoopAddSource(runLoop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            // A stop that came before the run loop was published could not
            // reach it; honour it here instead of running on.
            if !lifecycleLock.withLock({ tapStopping }) { CFRunLoopRun() }
            CGEvent.tapEnable(tap: tap, enable: false)
            CFRunLoopRemoveSource(runLoop, source, .commonModes)
            CFMachPortInvalidate(tap)
            let restart = lifecycleLock.withLock { () -> Bool in
                self.tap = nil
                self.tapRunLoop = nil
                self.tapThread = nil
                self.tapStopping = false
                defer { self.pendingTapRestart = false }
                return self.pendingTapRestart
            }
            if restart { DispatchQueue.main.async { [weak self] in self?.startTap() } }
        }
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = lifecycleLock.withLock({ tap }), SessionActivity.shared.isActive {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            DispatchQueue.main.async { [weak self] in self?.resetEngine() }
            return Unmanaged.passUnretained(event)
        }
        guard !OwnKeyEvent.isPosted(event) else { return Unmanaged.passUnretained(event) }
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let flags = GlobalShortcutModifiers(cgFlags: event.flags)
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        typealias Outcome = (decisions: [KeyLayerEngine.Decision], report: Bool, isTrigger: Bool)
        let result = stateLock.withLock { () -> Outcome? in
            guard capturing else { return nil }
            let engineEvent: KeyLayerEngine.Event
            if let layerID = triggerLayers[keyCode] {
                switch type {
                case .keyDown:
                    if isRepeat { return ([.swallow], false, true) }
                    engineEvent = .triggerDown(layerID: layerID, flags: flags, timestamp: event.timestamp)
                case .keyUp:
                    engineEvent = .triggerUp(layerID: layerID, timestamp: event.timestamp)
                default:
                    return ([.pass], false, true)
                }
                return (engine.handle(engineEvent), false, true)
            }
            switch type {
            case .keyDown: engineEvent = .keyDown(keyCode: keyCode, flags: flags, isRepeat: isRepeat)
            case .keyUp: engineEvent = .keyUp(keyCode: keyCode)
            case .flagsChanged: engineEvent = .modifiersChanged
            default: return ([.pass], false, false)
            }
            return (engine.handle(engineEvent), reportPresses && type == .keyDown && !isRepeat, false)
        }
        guard let result else { return Unmanaged.passUnretained(event) }
        if result.report {
            DispatchQueue.main.async { [weak self] in
                self?.lastPressedKeyCode = keyCode
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    if self?.lastPressedKeyCode == keyCode { self?.lastPressedKeyCode = nil }
                }
            }
        }

        var outcome: Unmanaged<CGEvent>? = Unmanaged.passUnretained(event)
        for (index, decision) in result.decisions.enumerated() {
            if index == 0 {
                switch decision {
                case .pass:
                    break
                case .swallow:
                    outcome = nil
                case .rewrite(let output, let modifiers):
                    event.setIntegerValueField(.keyboardEventKeycode, value: Int64(output))
                    event.flags = Self.flags(event.flags, replacingWith: output, modifiers: modifiers)
                default:
                    perform([decision])
                }
            } else {
                perform([decision])
            }
        }
        if result.isTrigger, type == .keyDown, !isRepeat {
            DispatchQueue.main.async { [weak self] in self?.armHoldWatchdog(keyCode: keyCode) }
        }
        return outcome
    }

    /// The modifier and keypad bits are replaced; every other bit (the
    /// non-coalesced and device bits) is left as the hardware set it.
    private static func flags(_ original: CGEventFlags, replacingWith keyCode: UInt16,
                              modifiers: GlobalShortcutModifiers) -> CGEventFlags {
        let replaced: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift,
                                      .maskSecondaryFn, .maskNumericPad]
        return original.subtracting(replaced).union(KeyLayerKeys.eventFlags(for: keyCode, modifiers: modifiers))
    }

    // MARK: - Decisions

    private func perform(_ decisions: [KeyLayerEngine.Decision]) {
        for decision in decisions {
            switch decision {
            case .pass, .swallow, .rewrite:
                continue
            case .postKey(let keyCode, let modifiers, let down):
                guard let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: down) else { continue }
                event.flags = KeyLayerKeys.eventFlags(for: keyCode, modifiers: modifiers)
                event.post(tap: .cgSessionEventTap)
            case .toggleCapsLock:
                DispatchQueue.main.async { Self.setCapsLock(!(Self.capsLockIsOn() ?? false)) }
            case .activeLayersChanged(let layers):
                DispatchQueue.main.async { [weak self] in
                    self?.activeLayerIDs = layers
                    if layers.isEmpty { self?.cancelWatchdogs() }
                }
            }
        }
    }

    private func resetEngine() {
        let releases = stateLock.withLock { engine.reset() }
        perform(releases)
        cancelWatchdogs()
    }

    // MARK: - Lost releases

    /// The layer key arrives as a function key that does not autorepeat, so a
    /// lost key-up cannot be noticed from events. While a layer key is held,
    /// its real state is polled; a key found up ends the hold.
    private func armHoldWatchdog(keyCode: UInt16) {
        holdWatchdog?.cancel()
        let check = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if CGEventSource.keyState(.hidSystemState, key: CGKeyCode(keyCode)) {
                self.armHoldWatchdog(keyCode: keyCode)
            } else {
                self.resetEngine()
            }
        }
        holdWatchdog = check
        let firstRepeat = NSEvent.keyRepeatDelay
        let interval = firstRepeat.isFinite && firstRepeat > 0 ? min(30, max(3, firstRepeat * 2)) : 3
        DispatchQueue.main.asyncAfter(deadline: .now() + interval, execute: check)
    }

    private func cancelWatchdogs() {
        holdWatchdog?.cancel()
        holdWatchdog = nil
    }

    // MARK: - Caps Lock

    private static func withHIDSystem<T>(_ body: (io_connect_t) -> T?) -> T? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connection) == KERN_SUCCESS
        else { return nil }
        defer { IOServiceClose(connection) }
        return body(connection)
    }

    private static func capsLockIsOn() -> Bool? {
        withHIDSystem { connection in
            var state = false
            guard IOHIDGetModifierLockState(connection, Int32(kIOHIDCapsLockState), &state) == KERN_SUCCESS
            else { return nil }
            return state
        }
    }

    @discardableResult
    private static func setCapsLock(_ on: Bool) -> Bool {
        withHIDSystem { connection in
            IOHIDSetModifierLockState(connection, Int32(kIOHIDCapsLockState), on) == KERN_SUCCESS
        } ?? false
    }
}
