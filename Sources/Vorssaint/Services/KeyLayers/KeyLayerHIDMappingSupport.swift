// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Carbon.HIToolbox
import Foundation

/// One layer key in the keyboard mapping table: the physical key becomes a
/// spare function key that no app ever sees, so the tap can tell a layer key
/// from typing and the key's own meaning (Caps Lock's lock, a modifier's flag)
/// never fires.
struct KeyLayerHIDEntry: Equatable {
    let source: UInt64
    let destination: UInt64
    let scope: LayerDeviceScope

    var mapping: SuperKeyMapping { SuperKeyMapping(source: source, destination: destination) }
}

/// The pure half of how Keyboard Layers shares `UserKeyMapping` with the
/// Super Key and with mappings made elsewhere.
///
/// Ownership is by destination: F13–F17, F19 and F20 belong to this feature
/// (F18 is the Super Key's). Every write keeps every other entry exactly as
/// it was; every clear removes only entries pointing at our destinations.
enum KeyLayerHIDMappingSupport {
    /// Destination usages in the order layers claim them, with the key code
    /// they arrive as in key events.
    static let destinations: [(usage: UInt64, keyCode: UInt16)] = [
        (0x70000006E, UInt16(kVK_F19)), (0x70000006F, UInt16(kVK_F20)),
        (0x70000006C, UInt16(kVK_F17)), (0x70000006B, UInt16(kVK_F16)),
        (0x70000006A, UInt16(kVK_F15)), (0x700000069, UInt16(kVK_F14)),
        (0x700000068, UInt16(kVK_F13)),
    ]

    static var maximumLayerKeys: Int { destinations.count }

    static func isOwnedDestination(_ usage: UInt64) -> Bool {
        destinations.contains { $0.usage == usage }
    }

    static func usage(forKeyCode keyCode: UInt16) -> UInt64? {
        KeyLayerKeys.keyCodeForHIDUsage.first { $0.value == keyCode }
            .map { 0x700000000 | UInt64($0.key) }
    }

    /// The entries a configuration needs, one per layer key, in layer order.
    /// While the Super Key is on, every scope widens to all keyboards: it
    /// refuses to run over keyboards whose tables differ.
    static func entries(for configuration: KeyLayerConfiguration,
                        widenScopes: Bool) -> [KeyLayerHIDEntry] {
        var result: [KeyLayerHIDEntry] = []
        for layer in configuration.layers {
            guard let trigger = layer.trigger, result.count < destinations.count,
                  let source = usage(forKeyCode: trigger.keyCode) else { continue }
            result.append(KeyLayerHIDEntry(source: source,
                                           destination: destinations[result.count].usage,
                                           scope: widenScopes ? .all : trigger.scope))
        }
        return result
    }

    /// Which layer a key event belongs to, by the destination its key arrives as.
    static func layerIDs(for configuration: KeyLayerConfiguration) -> [UInt16: UUID] {
        var result: [UInt16: UUID] = [:]
        var index = 0
        for layer in configuration.layers {
            guard let trigger = layer.trigger, index < destinations.count,
                  usage(forKeyCode: trigger.keyCode) != nil else { continue }
            result[destinations[index].keyCode] = layer.id
            index += 1
        }
        return result
    }

    enum ForeignRead: Equatable {
        case noKeyboard
        /// Every keyboard carries the same entries apart from ours.
        case consistent([SuperKeyMapping])
        case inconsistent
        case unreadable
    }

    /// Reads a `hidutil --get UserKeyMapping` report into the entries that are
    /// not ours. Keyboards may differ only by our own scoped entries.
    static func foreignMappings(in report: String) -> ForeignRead {
        let tables = SuperKeySupport.mappingTables(report, property: SuperKeySupport.userMappingProperty)
            .map { $0.filter { !isOwnedDestination($0.destination) } }
        guard let first = tables.first else {
            return SuperKeySupport.reportsNoKeyboard(report) ? .noKeyboard : .unreadable
        }
        guard tables.dropFirst().allSatisfy({ SuperKeySupport.mappingsMatch($0, first) }) else {
            return .inconsistent
        }
        return .consistent(first)
    }

    /// A layer key whose physical key something else already maps.
    static func conflictingSources(_ entries: [KeyLayerHIDEntry],
                                   foreign: [SuperKeyMapping]) -> Set<UInt64> {
        Set(entries.map(\.source)).intersection(foreign.map(\.source))
    }

    /// The table for every keyboard, then the one for the built-in keyboard,
    /// which is written second and so wins there.
    static func tables(foreign: [SuperKeyMapping],
                       entries: [KeyLayerHIDEntry]) -> (all: [SuperKeyMapping], builtIn: [SuperKeyMapping]) {
        let everywhere = entries.filter { $0.scope == .all }.map(\.mapping)
        let external = entries.filter { $0.scope == .external }.map(\.mapping)
        let builtIn = entries.filter { $0.scope == .builtIn }.map(\.mapping)
        return (foreign + everywhere + external, foreign + everywhere + builtIn)
    }

    /// Every keyboard must end up with one of the two tables. The report does
    /// not say which keyboard is built in, so this is as strict as it can be.
    static func reportConfirms(_ report: String,
                               tables: (all: [SuperKeyMapping], builtIn: [SuperKeyMapping])) -> Bool {
        let found = SuperKeySupport.mappingTables(report, property: SuperKeySupport.userMappingProperty)
        return !found.isEmpty && found.allSatisfy {
            SuperKeySupport.mappingsMatch($0, tables.all) || SuperKeySupport.mappingsMatch($0, tables.builtIn)
        }
    }
}
