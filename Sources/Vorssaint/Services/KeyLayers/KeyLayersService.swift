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
    /// An app on the feature's exception list is in front, or open.
    case pausedForApplication(KeyLayerAppPause.Reason)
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
/// timestamps, autorepeat and the event source all stay real. The mapping is
/// only written while the tap is live, and it comes out whenever the feature
/// goes off, a write fails, the session ends or the app quits, so a layer key
/// is never left mapped to a key nobody listens for.
final class KeyLayersService: ObservableObject {
    static let shared = KeyLayersService()

    @Published private(set) var status: KeyLayersStatus = .off
    @Published private(set) var activeLayerIDs: Set<UUID> = []
    /// Layers on without their key held, for the on-screen pill and the menu.
    @Published private(set) var lockedLayerIDs: Set<UUID> = []
    /// True while the Super Key is on, which widens every layer key to all
    /// keyboards (see `KeyLayerHIDMappingSupport.requests`).
    @Published private(set) var scopesWidenedForSuperKey = false
    /// Layer keys taken from a layer because the Super Key is on and uses
    /// that key. The page offers to hand the key over.
    @Published private(set) var superKeyConflictKeys: Set<UInt16> = []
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
    /// Bumped by every stop and every new mapping request. A queued write
    /// whose generation is stale does nothing.
    private var mappingGeneration: UInt = 0

    // Main thread.
    private var appliedConfiguration: KeyLayerConfiguration?
    private var wantedRequests: [KeyLayerHIDRequest] = []
    private var appliedRequests: [KeyLayerHIDRequest]?
    private var superKeyConflicts: Set<UInt16> = []
    private var mappingPendingTap = false
    private var wakeObserver: NSObjectProtocol?
    private var keyboardRetry: DispatchWorkItem?
    private var appObservers: [NSObjectProtocol] = []
    /// Launches and quits of every kind of app. The launch and terminate
    /// notifications skip menu-bar-only apps such as BetterDisplay, which is
    /// exactly the kind a "While open" exception is for.
    private var runningAppsObservation: NSKeyValueObservation?
    private var listObservation: AnyCancellable?
    private var lastPauseReason: KeyLayerAppPause.Reason?

    /// Writes happen off main, in order. `mappingGuard` is touched only there.
    private let mappingQueue = DispatchQueue(label: "com.vorssaint.utils.key-layers-mapping")
    private var mappingGuard: KeyLayerMappingGuard.Handle?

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
            syncExceptionMonitoring(enabled: false)
            stop()
            return
        }
        guard AXIsProcessTrusted() else {
            syncExceptionMonitoring(enabled: false)
            stop()
            status = .needsAccessibility
            return
        }
        let superKeyOn = AppFeature.superKey.isAvailable && defaults.bool(forKey: DefaultsKey.superKeyEnabled)
        var configuration = KeyLayerStorage.load(from: defaults)
        // The Super Key's own key is never a layer key while it is on: it owns
        // that key in the mapping table.
        let superKeyCode = UInt16(SuperKeySource.sanitized(defaults.string(forKey: DefaultsKey.superKeySource)).keyCode)
        var conflicts: Set<UInt16> = []
        if superKeyOn {
            for index in configuration.layers.indices where configuration.layers[index].trigger?.keyCode == superKeyCode {
                conflicts.insert(superKeyCode)
                configuration.layers[index].trigger = nil
            }
        }
        superKeyConflicts = conflicts
        // Paused for an app only after the conflicts are known: they describe
        // the configuration, so the page shows them whether or not layers run.
        if let reason = syncExceptionMonitoring(enabled: true) {
            stop()
            superKeyConflictKeys = conflicts
            status = .pausedForApplication(reason)
            return
        }
        if superKeyConflictKeys != conflicts { superKeyConflictKeys = conflicts }
        // Widen while the Super Key's mapping may still be in the table, not
        // just while its switch is on: it refuses to clear over keyboards
        // whose tables differ, so narrowing first would strand its key.
        let widen = superKeyOn || defaults.bool(forKey: DefaultsKey.superKeyMappingApplied)
        scopesWidenedForSuperKey = widen
        wantedRequests = KeyLayerHIDMappingSupport.requests(for: configuration, widenScopes: widen)
        logger.debug("Sync: widen \(widen), layer keys \(self.wantedRequests.map { "\($0.source & 0xFF):\($0.scope.rawValue)" }, privacy: .public)")

        let deadTap = lifecycleLock.withLock { tap.map { !CGEvent.tapIsEnabled(tap: $0) } ?? false }
        if deadTap {
            stopTap()
            appliedRequests = nil
        }
        if configuration != appliedConfiguration {
            let releases = stateLock.withLock { () -> [KeyLayerEngine.Decision] in
                let releases = engine.reset()
                engine = KeyLayerEngine(configuration: configuration)
                return releases
            }
            perform(releases)
            appliedConfiguration = configuration
        }
        startTap()
        if wantedRequests != appliedRequests || !mappingSettled {
            requestMapping()
        } else {
            publishSettledStatus()
        }
        observeWake()
    }

    /// Blocks until every queued table write has finished. The Super Key's
    /// mapping queue calls this so its write reads the table after ours.
    /// Never call it on main: a write here saves a preference, which notifies
    /// observers on main and waits for them, so main waiting here deadlocks.
    func waitForPendingMapping() {
        dispatchPrecondition(condition: .notOnQueue(.main))
        mappingQueue.sync {}
    }

    /// Locks or unlocks a layer from the menu bar. Only while layers run.
    func toggleLock(_ layerID: UUID) {
        guard appliedConfiguration != nil else { return }
        let decisions = stateLock.withLock { engine.toggleLock(layerID) }
        perform(decisions)
    }

    /// Gives the Super Key's key to the layers: the Super Key turns off. With
    /// `combine`, each layer on that key adds the Super Key's modifiers to
    /// the keys it leaves normal, so the one key still works as a Super Key.
    func takeKeyFromSuperKey(combine: Bool) {
        let defaults = UserDefaults.standard
        if combine {
            let keyCode = UInt16(SuperKeySource.sanitized(defaults.string(forKey: DefaultsKey.superKeySource)).keyCode)
            let modifiers = SuperKeySupport.modifiers(from: defaults.string(forKey: DefaultsKey.superKeyModifiers))
            var configuration = KeyLayerStorage.load(from: defaults)
            for index in configuration.layers.indices where configuration.layers[index].trigger?.keyCode == keyCode {
                configuration.layers[index].unsetKeyModifiers = modifiers
            }
            KeyLayerStorage.save(configuration, to: defaults)
        }
        defaults.set(false, forKey: DefaultsKey.superKeyEnabled)
        // The Super Key's sync clears its mapping and then resyncs layers.
        SuperKeyService.shared.syncWithPreferences()
    }

    /// Quitting takes the mapping out on the spot.
    func suspend() {
        stop(synchronously: true)
    }

    private func stop(synchronously: Bool = false) {
        keyboardRetry?.cancel()
        keyboardRetry = nil
        mappingPendingTap = false
        stopTap()
        lifecycleLock.withLock { mappingGeneration &+= 1 }
        let releases = stateLock.withLock { () -> [KeyLayerEngine.Decision] in
            capturing = false
            return engine.reset()
        }
        perform(releases)
        appliedConfiguration = nil
        appliedRequests = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        enqueueClear(synchronously: synchronously)
        status = .off
        superKeyConflictKeys = []
        activeLayerIDs = []
        lockedLayerIDs = []
        KeyLayerHUD.shared.update()
    }

    /// Watches app switches, launches and quits while the feature is on,
    /// and answers whether an app on the exception list pauses layers now.
    /// Watching outlives a pause, so leaving or quitting that app resumes.
    @discardableResult
    private func syncExceptionMonitoring(enabled: Bool) -> KeyLayerAppPause.Reason? {
        let exceptions = MouseAppExceptions.shared.list(.keyLayers)
        guard enabled, !exceptions.isEmpty else {
            appObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
            appObservers = []
            runningAppsObservation = nil
            listObservation = enabled ? listObservation ?? observeList() : nil
            lastPauseReason = nil
            return nil
        }
        if listObservation == nil { listObservation = observeList() }
        if appObservers.isEmpty {
            appObservers = [NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] _ in self?.resyncIfPauseChanged() }]
            runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.resyncIfPauseChanged() }
            }
        }
        let reason = currentPauseReason()
        lastPauseReason = reason
        return reason
    }

    private func resyncIfPauseChanged() {
        guard currentPauseReason() != lastPauseReason else { return }
        syncWithPreferences()
    }

    /// Main thread: what the front and running apps say right now.
    private func currentPauseReason() -> KeyLayerAppPause.Reason? {
        let exceptions = MouseAppExceptions.shared.list(.keyLayers)
        guard !exceptions.isEmpty else { return nil }
        let whileOpen = Set(UserDefaults.standard.stringArray(forKey: DefaultsKey.keyLayersExceptionsWhileOpen) ?? [])
        let readsPath = exceptions.contains { MouseAppExceptionSupport.isExecutablePathIdentity($0) }
        func identities(_ app: NSRunningApplication?) -> [String] {
            guard let app else { return [] }
            return MouseAppExceptionSupport.identities(bundleID: app.bundleIdentifier,
                                                       executablePath: app.executableURL?.path,
                                                       readsPath: readsPath)
        }
        let running = whileOpen.isEmpty ? [] : NSWorkspace.shared.runningApplications.map(identities)
        return KeyLayerAppPause.reason(exceptions: exceptions, whileOpen: whileOpen,
                                       frontmost: identities(NSWorkspace.shared.frontmostApplication),
                                       running: running)
    }

    /// Adding or removing an app resyncs.
    private func observeList() -> AnyCancellable {
        MouseAppExceptions.shared.$lists
            .map { $0[.keyLayers] ?? [] }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncWithPreferences() }
    }

    // MARK: - Mapping

    /// The mapping is in place, or refused for a reason a retry won't change.
    private var mappingSettled: Bool {
        switch status {
        case .running, .conflict: return true
        default: return false
        }
    }

    private func publishSettledStatus() {
        guard mappingSettled else { return }
        status = superKeyConflicts.isEmpty ? .running : .conflict(superKeyConflicts)
    }

    private var tapIsLive: Bool {
        lifecycleLock.withLock { (tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false) && !tapStopping }
    }

    /// Writes the wanted layer keys once the tap can hear them. A request made
    /// before the tap is up waits for `tapDidStart`.
    private func requestMapping() {
        keyboardRetry?.cancel()
        keyboardRetry = nil
        guard tapIsLive else {
            mappingPendingTap = true
            return
        }
        mappingPendingTap = false
        let requests = wantedRequests
        let generation = lifecycleLock.withLock { () -> UInt in
            mappingGeneration &+= 1
            return mappingGeneration
        }
        let clearsCapsLock = requests.contains { $0.source == 0x700000039 }
        mappingQueue.async { [weak self] in
            guard let self else { return }
            // Re-checked on the queue: a stop or a newer request since then
            // means this write must not happen.
            let authorized = self.lifecycleLock.withLock {
                generation == self.mappingGeneration && !self.tapStopping && self.tap != nil
            }
            guard authorized else { return }
            if self.mappingGuard == nil {
                self.mappingGuard = KeyLayerMappingGuard.start()
            }
            let result: KeyLayerHIDMapping.Result
            if self.mappingGuard == nil {
                result = .systemRefused
            } else if requests.isEmpty {
                result = KeyLayerHIDMapping.clear() ? .applied([:]) : .systemRefused
            } else {
                result = KeyLayerHIDMapping.apply(requests)
            }
            if case .applied = result, clearsCapsLock { Self.setCapsLock(false) }
            DispatchQueue.main.async { self.finishMapping(result, requests: requests, generation: generation) }
        }
    }

    private func finishMapping(_ result: KeyLayerHIDMapping.Result, requests: [KeyLayerHIDRequest],
                               generation: UInt) {
        logger.debug("Mapping \(String(describing: result), privacy: .public) for \(requests.map { "\($0.source & 0xFF):\($0.scope.rawValue)" }, privacy: .public)")
        guard lifecycleLock.withLock({ generation == mappingGeneration }) else { return }
        if case .applied(let keyCodes) = result {
            stateLock.withLock {
                triggerLayers = Dictionary(uniqueKeysWithValues: keyCodes.map { ($0.value, $0.key) })
                capturing = true
            }
            appliedRequests = requests
            status = superKeyConflicts.isEmpty ? .running : .conflict(superKeyConflicts)
            return
        }
        // A failed apply clears our entries. If that clear failed too, the
        // ones left keep working as layer keys; otherwise the tap lets go.
        let leftover = appliedConfiguration.map {
            KeyLayerHIDMappingSupport.layerKeyCodes(owned: KeyLayerHIDMapping.ownedEntries, configuration: $0)
        } ?? [:]
        stateLock.withLock {
            capturing = !leftover.isEmpty
            triggerLayers = leftover
        }
        appliedRequests = nil
        switch result {
        case .applied:
            break
        case .noKeyboard:
            status = .waitingForKeyboard
            let retry = DispatchWorkItem { [weak self] in
                guard let self, self.appliedConfiguration != nil else { return }
                self.requestMapping()
            }
            keyboardRetry = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: retry)
        case .conflict(let usages):
            let keyCodes = Set(usages.compactMap { usage in
                KeyLayerKeys.keyCodeForHIDUsage[UInt8(truncatingIfNeeded: usage & 0xFF)]
            })
            status = .conflict(keyCodes.union(superKeyConflicts))
        case .inconsistent:
            status = .inconsistentKeyboards
        case .systemRefused:
            logger.error("The keyboard mapping for layer keys was refused")
            status = .systemRefused
        }
    }

    /// The guard clears for us when it is running; without one, or if it
    /// fails, the clear runs here. Either way only our own entries go.
    private func enqueueClear(synchronously: Bool) {
        let clear = { [weak self] in
            guard let self else { return }
            if let handle = self.mappingGuard {
                self.mappingGuard = nil
                if handle.stop() { return }
            }
            if KeyLayerHIDMapping.mayHaveEntries { KeyLayerHIDMapping.clear() }
        }
        if synchronously { mappingQueue.sync(execute: clear) } else { mappingQueue.async(execute: clear) }
    }

    /// Sleep can bring a keyboard back without its mapping; waking is the
    /// moment to put it back and to forget any hold whose release was lost.
    private func observeWake() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, self.appliedConfiguration != nil else { return }
            self.resetEngine()
            self.requestMapping()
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

    private func tapDidStart() {
        if mappingPendingTap, appliedConfiguration != nil { requestMapping() }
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
                // No tap, so no mapping: a layer key nobody hears is a dead key.
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.mappingPendingTap = false
                    self.appliedRequests = nil
                    self.enqueueClear(synchronously: false)
                    self.status = .systemRefused
                }
                return
            }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            lifecycleLock.withLock {
                self.tap = tap
                self.tapRunLoop = runLoop
            }
            CFRunLoopAddSource(runLoop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            DispatchQueue.main.async { [weak self] in self?.tapDidStart() }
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
            logger.notice("Keyboard Layers tap was disabled (\(type == .tapDisabledByTimeout ? "timeout" : "user input")); re-enabling")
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
        // Hardware events at the HID stage are stamped in machine ticks, not
        // nanoseconds (#1689); raw, a 200 ms tap window was about 8 seconds.
        let timestamp = EventTimestamp.nanoseconds(of: event)

        typealias Outcome = (decisions: [KeyLayerEngine.Decision], report: Bool, trigger: UUID?)
        let result = stateLock.withLock { () -> Outcome? in
            guard capturing else { return nil }
            if let layerID = triggerLayers[keyCode] {
                switch type {
                case .keyDown:
                    if isRepeat { return ([.swallow], false, layerID) }
                    return (engine.handle(.triggerDown(layerID: layerID, flags: flags, timestamp: timestamp)),
                            false, layerID)
                case .keyUp:
                    return (engine.handle(.triggerUp(layerID: layerID, timestamp: timestamp)), false, layerID)
                default:
                    return ([.pass], false, layerID)
                }
            }
            let engineEvent: KeyLayerEngine.Event
            switch type {
            case .keyDown: engineEvent = .keyDown(keyCode: keyCode, flags: flags, isRepeat: isRepeat)
            case .keyUp: engineEvent = .keyUp(keyCode: keyCode)
            case .flagsChanged: engineEvent = .modifiersChanged
            default: return ([.pass], false, nil)
            }
            return (engine.handle(engineEvent), reportPresses && type == .keyDown && !isRepeat, nil)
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
            guard index == 0 else {
                perform([decision])
                continue
            }
            switch decision {
            case .pass:
                break
            case .swallow:
                outcome = nil
            case .rewrite(let output, let modifiers) where output == keyCode:
                // Same key, different modifiers (a layer's unset-key
                // modifiers): changing the flags in place is safe.
                event.flags = Self.flags(event.flags, replacingWith: output, modifiers: modifiers)
            case .rewrite(let output, let modifiers):
                // A different key is posted fresh and the real one swallowed.
                // Changing the key code in place is not enough: the event keeps
                // the original key's identity, which text input and the Globe
                // key shortcuts still read, so Caps + O typed "o" and Caps + S
                // became Fn + S.
                Self.post(keyCode: output, modifiers: modifiers, down: type == .keyDown,
                          isRepeat: isRepeat, timestamp: event.timestamp)
                outcome = nil
            default:
                perform([decision])
            }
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
                Self.post(keyCode: keyCode, modifiers: modifiers, down: down, isRepeat: false, timestamp: nil)
            case .toggleCapsLock:
                DispatchQueue.main.async { Self.setCapsLock(!(Self.capsLockIsOn() ?? false)) }
            case .activeLayersChanged(let layers):
                let locked = stateLock.withLock { engine.lockedLayerIDs }
                DispatchQueue.main.async { [weak self] in
                    self?.activeLayerIDs = layers
                    self?.lockedLayerIDs = locked
                    KeyLayerHUD.shared.update()
                }
            }
        }
    }

    /// Its own state, so posted keys never show up as held in the shared
    /// keyboard state other apps read.
    private static let postSource = CGEventSource(stateID: .privateState)

    /// Posts a key as this app. The tap lets its own events through
    /// (`OwnKeyEvent`), so a posted key is never layered twice.
    private static func post(keyCode: UInt16, modifiers: GlobalShortcutModifiers, down: Bool,
                             isRepeat: Bool, timestamp: CGEventTimestamp?) {
        guard let event = CGEvent(keyboardEventSource: postSource, virtualKey: keyCode, keyDown: down) else { return }
        event.flags = KeyLayerKeys.eventFlags(for: keyCode, modifiers: modifiers)
        if isRepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        if let timestamp { event.timestamp = timestamp }
        event.post(tap: .cgSessionEventTap)
    }

    private func resetEngine() {
        let releases = stateLock.withLock { engine.reset() }
        perform(releases)
    }

    // MARK: - Lost releases

    // A lost layer-key release is not polled for. The layer key arrives as a
    // function key this tap swallows, so `CGEventSource.keyState` never sees
    // it down and a poll ended every hold a few seconds in (hardware test,
    // 2026-11-28). A lost release instead heals on the next press of that
    // key: the engine ignores the second down and ends the hold on its up.
    // Sleep, a disabled tap and a stopped feature reset the engine outright.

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
