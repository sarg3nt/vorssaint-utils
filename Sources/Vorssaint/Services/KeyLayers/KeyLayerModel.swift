// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

// MARK: - Layer model

/// Which keyboards a layer key listens on. A tap cannot tell keyboards apart,
/// but the keyboard mapping table can, so the scope lives with the layer key:
/// only the scoped keyboard's key becomes the layer key. A keyboard whose own
/// firmware already has layers is then never layered twice.
enum LayerDeviceScope: String, Codable, CaseIterable {
    case builtIn, all, external
}

/// How a layer key turns its layer on.
enum LayerMode: String, Codable, CaseIterable {
    /// On while the layer key is down (QMK `MO`).
    case hold
    /// As `hold`; a double tap locks it until the key is tapped again (`TT`).
    case holdDoubleTapToLock
    /// Each tap turns it on or off (`TG`).
    case toggle
}

/// What a key on a layer sends. A key with no mapping is "normal": it falls
/// through to the layer below and finally types its own key (QMK `KC_TRNS`).
enum LayerOutput: Equatable {
    /// A key, optionally with modifiers. `exact` drops the modifiers that are
    /// physically held; otherwise they merge into the output.
    case key(keyCode: UInt16, modifiers: GlobalShortcutModifiers, exact: Bool)
    /// "Blank": the key does nothing while the layer is on (QMK `KC_NO`).
    case blocked
}

struct LayerTrigger: Equatable {
    var keyCode: UInt16
    var scope: LayerDeviceScope
}

struct LayerMapping: Equatable {
    var physicalKeyCode: UInt16
    /// Restricts the mapping to presses made with exactly these modifiers
    /// held. Nil matches any modifiers.
    var whenModifiers: GlobalShortcutModifiers?
    var output: LayerOutput
}

struct KeyLayer: Equatable, Identifiable {
    var id: UUID
    var name: String
    var colorIndex: Int
    /// Nil only while a new layer waits for its key to be recorded.
    var trigger: LayerTrigger?
    var mode: LayerMode
    /// What a quick tap of the layer key sends. Nil does nothing.
    var tapAction: LayerOutput?
    /// Added to keys this layer leaves normal, so the layer key can double as
    /// a Super Key for everything not on the layer. Empty by default.
    var unsetKeyModifiers: GlobalShortcutModifiers
    var mappings: [LayerMapping]

    init(id: UUID = UUID(), name: String, colorIndex: Int = 0, trigger: LayerTrigger?,
         mode: LayerMode = .hold, tapAction: LayerOutput? = nil,
         unsetKeyModifiers: GlobalShortcutModifiers = [], mappings: [LayerMapping] = []) {
        self.id = id
        self.name = name
        self.colorIndex = colorIndex
        self.trigger = trigger
        self.mode = mode
        self.tapAction = tapAction
        self.unsetKeyModifiers = unsetKeyModifiers
        self.mappings = mappings
    }

    /// The mapping the key would use with these modifiers held: a mapping with
    /// a matching modifier condition beats an unconditional one.
    func mapping(for keyCode: UInt16, modifiers: GlobalShortcutModifiers) -> LayerMapping? {
        let candidates = mappings.filter { $0.physicalKeyCode == keyCode }
        return candidates.first { $0.whenModifiers == modifiers }
            ?? candidates.first { $0.whenModifiers == nil }
    }

    /// The unconditional mapping of a key, the one the diagram shows.
    func primaryMapping(for keyCode: UInt16) -> LayerMapping? {
        mappings.first { $0.physicalKeyCode == keyCode && $0.whenModifiers == nil }
    }

    /// Sets (or with nil removes) the unconditional mapping of one key.
    mutating func setOutput(_ output: LayerOutput?, for keyCode: UInt16) {
        mappings.removeAll { $0.physicalKeyCode == keyCode && $0.whenModifiers == nil }
        if let output {
            mappings.append(LayerMapping(physicalKeyCode: keyCode, whenModifiers: nil, output: output))
        }
    }

    // MARK: Layer actions

    /// Every normal key becomes blank, as Keychron's firmware layers usually
    /// ship. Modifiers stay normal so held modifiers still merge, and the layer
    /// key itself is never touched.
    func blankingUnsetKeys(allKeyCodes: [UInt16]) -> KeyLayer {
        var layer = self
        for keyCode in allKeyCodes
        where !KeyLayerKeys.isModifier(keyCode)
            && keyCode != trigger?.keyCode
            && primaryMapping(for: keyCode) == nil {
            layer.mappings.append(LayerMapping(physicalKeyCode: keyCode, whenModifiers: nil,
                                               output: .blocked))
        }
        return layer
    }

    /// Every blank key becomes normal again; assigned keys stay.
    func restoringNormalKeys() -> KeyLayer {
        var layer = self
        layer.mappings.removeAll { $0.output == .blocked }
        return layer
    }

    /// Every key back to normal. The layer keeps its name, key and mode.
    func cleared() -> KeyLayer {
        var layer = self
        layer.mappings = []
        return layer
    }
}

enum KeyLayerHUDMode: String, Codable, CaseIterable {
    case lockedOnly, always, never
}

struct KeyLayerConfiguration: Equatable {
    static let tapTermRange = 120...400
    static let defaultTapTermMilliseconds = 200

    /// Order is priority: a later layer wins over an earlier one.
    var layers: [KeyLayer]
    var tapTermMilliseconds: Int
    var hudMode: KeyLayerHUDMode

    init(layers: [KeyLayer], tapTermMilliseconds: Int = defaultTapTermMilliseconds,
         hudMode: KeyLayerHUDMode = .lockedOnly) {
        self.layers = layers
        self.tapTermMilliseconds = tapTermMilliseconds
        self.hudMode = hudMode
    }

    /// One empty "Navigation" layer on the built-in keyboard's Caps Lock,
    /// held to use, with no tap action.
    static let defaultLayerID = UUID(uuidString: "6C415952-0000-4000-8000-000000000001")!

    static func makeDefault(name: String = "Navigation") -> KeyLayerConfiguration {
        KeyLayerConfiguration(layers: [
            KeyLayer(id: defaultLayerID, name: name, colorIndex: 0,
                     trigger: LayerTrigger(keyCode: KeyLayerKeys.capsLock, scope: .builtIn)),
        ])
    }

    /// Makes any decoded configuration safe to run: the tap term is clamped,
    /// a layer key used twice on the same keyboards keeps only its first
    /// layer, and nothing may send or be a key the feature does not support.
    static func sanitized(_ configuration: KeyLayerConfiguration) -> KeyLayerConfiguration {
        var result = configuration
        result.tapTermMilliseconds = min(tapTermRange.upperBound,
                                         max(tapTermRange.lowerBound, configuration.tapTermMilliseconds))
        var seenTriggers: [LayerTrigger] = []
        let triggerKeys = Set(configuration.layers.compactMap { $0.trigger?.keyCode })
        result.layers = configuration.layers.map { layer in
            var layer = layer
            if let trigger = layer.trigger {
                let overlaps = seenTriggers.contains {
                    $0.keyCode == trigger.keyCode && KeyLayerKeys.scopesOverlap($0.scope, trigger.scope)
                }
                if overlaps || !KeyLayerKeys.canBeLayerKey(trigger.keyCode) {
                    layer.trigger = nil
                } else {
                    seenTriggers.append(trigger)
                }
            }
            layer.mappings = layer.mappings.filter { mapping in
                guard KeyLayerKeys.canBeMapped(mapping.physicalKeyCode),
                      !triggerKeys.contains(mapping.physicalKeyCode) else { return false }
                if case .key(let keyCode, _, _) = mapping.output {
                    return KeyLayerKeys.canBeOutput(keyCode) && !triggerKeys.contains(keyCode)
                }
                return true
            }
            if case .key(let keyCode, _, _)? = layer.tapAction,
               !KeyLayerKeys.canBeOutput(keyCode) {
                layer.tapAction = nil
            }
            return layer
        }
        return result
    }
}

// MARK: - Storage

/// The JSON written to defaults. Kept apart from the model so the model stays
/// free of coding concerns, and so an unknown value from a newer build drops
/// one mapping instead of failing the whole load.
enum KeyLayerStorage {
    private struct StoredConfiguration: Codable {
        var version = 1
        var layers: [StoredLayer]
        var tapTermMilliseconds: Int?
        var hudMode: String?
    }

    private struct StoredLayer: Codable {
        var id: String
        var name: String
        var colorIndex: Int
        var trigger: StoredTrigger?
        var mode: String
        var tapAction: StoredOutput?
        var unsetKeyModifiers: [String]
        var mappings: [StoredMapping]
    }

    private struct StoredTrigger: Codable {
        var keyCode: Int
        var scope: String
    }

    private struct StoredMapping: Codable {
        var key: Int
        var when: [String]?
        var output: StoredOutput
    }

    /// `kind` is the discriminator: a kind this build does not know decodes to
    /// nil and its mapping is dropped.
    private struct StoredOutput: Codable {
        var kind: String
        var keyCode: Int?
        var modifiers: [String]?
        var exact: Bool?
    }

    static func encode(_ configuration: KeyLayerConfiguration) -> String {
        let stored = StoredConfiguration(
            layers: configuration.layers.map(storedLayer),
            tapTermMilliseconds: configuration.tapTermMilliseconds,
            hudMode: configuration.hudMode.rawValue
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(stored),
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }

    /// Nil for anything that is not a stored configuration at all.
    static func decode(_ text: String?) -> KeyLayerConfiguration? {
        guard let data = text?.data(using: .utf8),
              let stored = try? JSONDecoder().decode(StoredConfiguration.self, from: data)
        else { return nil }
        let layers = stored.layers.compactMap(layer(from:))
        return KeyLayerConfiguration.sanitized(KeyLayerConfiguration(
            layers: layers,
            tapTermMilliseconds: stored.tapTermMilliseconds ?? KeyLayerConfiguration.defaultTapTermMilliseconds,
            hudMode: stored.hudMode.flatMap(KeyLayerHUDMode.init(rawValue:)) ?? .lockedOnly
        ))
    }

    static func load(from defaults: UserDefaults) -> KeyLayerConfiguration {
        decode(defaults.string(forKey: DefaultsKey.keyLayersConfiguration))
            ?? KeyLayerConfiguration.makeDefault()
    }

    static func save(_ configuration: KeyLayerConfiguration, to defaults: UserDefaults) {
        defaults.set(encode(configuration), forKey: DefaultsKey.keyLayersConfiguration)
    }

    private static func storedLayer(_ layer: KeyLayer) -> StoredLayer {
        StoredLayer(
            id: layer.id.uuidString,
            name: layer.name,
            colorIndex: layer.colorIndex,
            trigger: layer.trigger.map { StoredTrigger(keyCode: Int($0.keyCode), scope: $0.scope.rawValue) },
            mode: layer.mode.rawValue,
            tapAction: layer.tapAction.map(storedOutput),
            unsetKeyModifiers: layer.unsetKeyModifiers.storageTokens,
            mappings: layer.mappings.map {
                StoredMapping(key: Int($0.physicalKeyCode),
                              when: $0.whenModifiers?.storageTokens,
                              output: storedOutput($0.output))
            }
        )
    }

    private static func storedOutput(_ output: LayerOutput) -> StoredOutput {
        switch output {
        case .key(let keyCode, let modifiers, let exact):
            return StoredOutput(kind: "key", keyCode: Int(keyCode),
                                modifiers: modifiers.storageTokens, exact: exact)
        case .blocked:
            return StoredOutput(kind: "blocked")
        }
    }

    private static func layer(from stored: StoredLayer) -> KeyLayer? {
        guard let id = UUID(uuidString: stored.id) else { return nil }
        return KeyLayer(
            id: id,
            name: stored.name,
            colorIndex: stored.colorIndex,
            trigger: stored.trigger.flatMap { trigger in
                guard let keyCode = keyCode(trigger.keyCode),
                      let scope = LayerDeviceScope(rawValue: trigger.scope) else { return nil }
                return LayerTrigger(keyCode: keyCode, scope: scope)
            },
            mode: LayerMode(rawValue: stored.mode) ?? .hold,
            tapAction: stored.tapAction.flatMap(output(from:)),
            unsetKeyModifiers: modifiers(stored.unsetKeyModifiers),
            mappings: stored.mappings.compactMap { mapping in
                guard let keyCode = keyCode(mapping.key),
                      let output = output(from: mapping.output) else { return nil }
                return LayerMapping(physicalKeyCode: keyCode,
                                    whenModifiers: mapping.when.map(modifiers),
                                    output: output)
            }
        )
    }

    private static func output(from stored: StoredOutput) -> LayerOutput? {
        switch stored.kind {
        case "key":
            guard let keyCode = stored.keyCode.flatMap(keyCode) else { return nil }
            return .key(keyCode: keyCode, modifiers: modifiers(stored.modifiers ?? []),
                        exact: stored.exact ?? false)
        case "blocked":
            return .blocked
        default:
            return nil
        }
    }

    private static func keyCode(_ value: Int) -> UInt16? {
        (0...0x7F).contains(value) ? UInt16(value) : nil
    }

    private static func modifiers(_ tokens: [String]) -> GlobalShortcutModifiers {
        var modifiers: GlobalShortcutModifiers = []
        for token in tokens {
            switch token {
            case "control": modifiers.insert(.control)
            case "option": modifiers.insert(.option)
            case "shift": modifiers.insert(.shift)
            case "command": modifiers.insert(.command)
            default: break
            }
        }
        return modifiers
    }
}
