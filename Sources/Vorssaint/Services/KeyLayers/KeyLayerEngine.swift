// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Turns physical key events into what Keyboard Layers sends instead.
///
/// Pure: no clock, no events, no threads. The service feeds it events with
/// their hardware timestamps and carries out the decisions it returns. For key
/// events the first decision is always what happens to that event; any after it
/// are extra events to post.
struct KeyLayerEngine {
    enum Event: Equatable {
        /// A layer key went down. `flags` are the modifiers already held.
        case triggerDown(layerID: UUID, flags: GlobalShortcutModifiers, timestamp: UInt64)
        case triggerUp(layerID: UUID, timestamp: UInt64)
        case keyDown(keyCode: UInt16, flags: GlobalShortcutModifiers, isRepeat: Bool)
        case keyUp(keyCode: UInt16)
        /// A modifier changed while nothing else did.
        case modifiersChanged
    }

    enum Decision: Equatable {
        case pass
        case swallow
        /// Send the event on as this key with exactly these modifiers.
        case rewrite(keyCode: UInt16, flags: GlobalShortcutModifiers)
        /// Post a new key event (tap actions, and releases on reset).
        case postKey(keyCode: UInt16, flags: GlobalShortcutModifiers, down: Bool)
        case toggleCapsLock
        case activeLayersChanged(Set<UUID>)
    }

    private struct Hold {
        let downTimestamp: UInt64
        let flags: GlobalShortcutModifiers
        var interrupted = false
        /// The press that unlocked a locked layer never turns it back on.
        var unlocking = false
    }

    private let layers: [KeyLayer]
    private let tapTerm: UInt64
    private var held: [UUID: Hold] = [:]
    private var locked: Set<UUID> = []
    private var lastTapEnd: [UUID: UInt64] = [:]
    /// What each physical key down was resolved to, so its repeats and its
    /// release follow it even after the layer or the modifiers change.
    private var pressed: [UInt16: Decision] = [:]

    init(configuration: KeyLayerConfiguration) {
        layers = configuration.layers
        tapTerm = UInt64(configuration.tapTermMilliseconds) * 1_000_000
    }

    var activeLayerIDs: Set<UUID> {
        Set(held.filter { !$0.value.unlocking }.keys).union(locked)
    }

    mutating func handle(_ event: Event) -> [Decision] {
        let before = activeLayerIDs
        var decisions: [Decision]
        switch event {
        case .triggerDown(let id, let flags, let timestamp):
            decisions = triggerDown(id, flags: flags, timestamp: timestamp)
        case .triggerUp(let id, let timestamp):
            decisions = triggerUp(id, timestamp: timestamp)
        case .keyDown(let keyCode, let flags, let isRepeat):
            decisions = [keyDown(keyCode, flags: flags, isRepeat: isRepeat)]
        case .keyUp(let keyCode):
            decisions = [keyUp(keyCode)]
        case .modifiersChanged:
            interruptHolds()
            decisions = [.pass]
        }
        let after = activeLayerIDs
        if after != before { decisions.append(.activeLayersChanged(after)) }
        return decisions
    }

    /// Forgets every layer and releases every key it changed. Used when a key
    /// release may have been lost: sleep, a disabled tap, a stopped feature.
    mutating func reset() -> [Decision] {
        var decisions: [Decision] = pressed.keys.sorted().compactMap { keyCode in
            guard case .rewrite(let output, let flags)? = pressed[keyCode] else { return nil }
            return .postKey(keyCode: output, flags: flags, down: false)
        }
        let hadLayers = !activeLayerIDs.isEmpty
        pressed = [:]
        held = [:]
        locked = []
        lastTapEnd = [:]
        if hadLayers { decisions.append(.activeLayersChanged([])) }
        return decisions
    }

    // MARK: - Layer keys

    private func layer(_ id: UUID) -> KeyLayer? { layers.first { $0.id == id } }

    private mutating func triggerDown(_ id: UUID, flags: GlobalShortcutModifiers,
                                      timestamp: UInt64) -> [Decision] {
        guard let layer = layer(id), held[id] == nil else { return [.swallow] }
        interruptHolds()
        var hold = Hold(downTimestamp: timestamp, flags: flags)
        switch layer.mode {
        case .toggle:
            if locked.remove(id) == nil { locked.insert(id) }
            hold.unlocking = true
        case .holdDoubleTapToLock:
            if locked.remove(id) != nil { hold.unlocking = true }
        case .hold:
            break
        }
        held[id] = hold
        return [.swallow]
    }

    private mutating func triggerUp(_ id: UUID, timestamp: UInt64) -> [Decision] {
        guard let hold = held.removeValue(forKey: id), let layer = layer(id) else { return [.swallow] }
        let quick = !hold.interrupted && timestamp >= hold.downTimestamp
            && timestamp - hold.downTimestamp <= tapTerm
        guard quick, layer.mode != .toggle else { return [.swallow] }
        if layer.trigger?.keyCode == KeyLayerKeys.capsLock, hold.flags.contains(.shift) {
            return [.swallow, .toggleCapsLock]
        }
        if hold.unlocking { return [.swallow] }
        if layer.mode == .holdDoubleTapToLock, let last = lastTapEnd[id],
           timestamp >= last, timestamp - last <= tapTerm * 2 {
            lastTapEnd[id] = nil
            locked.insert(id)
            return [.swallow]
        }
        lastTapEnd[id] = timestamp
        guard case .key(let keyCode, let modifiers, let exact)? = layer.tapAction else { return [.swallow] }
        let flags = exact ? modifiers : modifiers.union(hold.flags)
        return [.swallow,
                .postKey(keyCode: keyCode, flags: flags, down: true),
                .postKey(keyCode: keyCode, flags: flags, down: false)]
    }

    private mutating func interruptHolds() {
        for id in held.keys { held[id]?.interrupted = true }
    }

    // MARK: - Other keys

    private mutating func keyDown(_ keyCode: UInt16, flags: GlobalShortcutModifiers,
                                  isRepeat: Bool) -> Decision {
        if isRepeat, let decision = pressed[keyCode] { return decision }
        interruptHolds()
        let decision = resolve(keyCode, flags: flags)
        pressed[keyCode] = decision
        return decision
    }

    private mutating func keyUp(_ keyCode: UInt16) -> Decision {
        pressed.removeValue(forKey: keyCode) ?? .pass
    }

    /// The topmost active layer with a mapping for the key decides; a normal
    /// key falls through to the next one down, and finally types itself.
    private func resolve(_ keyCode: UInt16, flags: GlobalShortcutModifiers) -> Decision {
        let active = activeLayerIDs
        let stack = layers.reversed().filter { active.contains($0.id) }
        for layer in stack {
            guard let mapping = layer.mapping(for: keyCode, modifiers: flags) else { continue }
            switch mapping.output {
            case .blocked:
                return .swallow
            case .key(let output, let modifiers, let exact):
                return .rewrite(keyCode: output, flags: exact ? modifiers : flags.union(modifiers))
            }
        }
        if let extra = stack.first(where: { !$0.unsetKeyModifiers.isEmpty })?.unsetKeyModifiers,
           !KeyLayerKeys.isModifier(keyCode) {
            return .rewrite(keyCode: keyCode, flags: flags.union(extra))
        }
        return .pass
    }
}
