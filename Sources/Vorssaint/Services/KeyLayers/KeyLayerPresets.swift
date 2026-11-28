// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Carbon.HIToolbox
import Foundation

/// Ready-made layers. Applying one always adds a layer; it never edits one.
enum KeyLayerPreset: String, CaseIterable, Identifiable {
    /// The navigation layer many Keychron owners build: IJKL arrows, U/O for
    /// Home/End, E/D for the page keys, H and N for the two deletes.
    case navigationIJKL
    case arrowsHJKL

    var id: String { rawValue }

    var mappings: [(physical: Int, output: Int)] {
        switch self {
        case .navigationIJKL:
            return [(kVK_ANSI_I, kVK_UpArrow), (kVK_ANSI_J, kVK_LeftArrow), (kVK_ANSI_K, kVK_DownArrow),
                    (kVK_ANSI_L, kVK_RightArrow), (kVK_ANSI_U, kVK_Home), (kVK_ANSI_O, kVK_End),
                    (kVK_ANSI_E, kVK_PageUp), (kVK_ANSI_D, kVK_PageDown), (kVK_ANSI_H, kVK_Delete),
                    (kVK_ANSI_N, kVK_ForwardDelete)]
        case .arrowsHJKL:
            return [(kVK_ANSI_H, kVK_LeftArrow), (kVK_ANSI_J, kVK_DownArrow), (kVK_ANSI_K, kVK_UpArrow),
                    (kVK_ANSI_L, kVK_RightArrow)]
        }
    }

    /// The configuration with this preset added as a new layer on the first
    /// layer key nobody uses yet, or with no key when every one is taken.
    func applying(to configuration: KeyLayerConfiguration, name: String) -> KeyLayerConfiguration {
        var result = configuration
        let layer = KeyLayer(
            name: name,
            colorIndex: configuration.layers.count,
            trigger: KeyLayerPresets.firstFreeTrigger(in: configuration),
            mappings: mappings.map {
                LayerMapping(physicalKeyCode: UInt16($0.physical), whenModifiers: nil,
                             output: .key(keyCode: UInt16($0.output), modifiers: [], exact: false))
            }
        )
        result.layers.append(layer)
        return result
    }
}

enum KeyLayerPresets {
    /// Layer keys offered first for a new layer, in order.
    static let preferredTriggers: [UInt16] = [
        KeyLayerKeys.capsLock, UInt16(kVK_RightOption), UInt16(kVK_RightCommand),
        UInt16(kVK_RightControl), UInt16(kVK_RightShift),
    ]

    static func firstFreeTrigger(in configuration: KeyLayerConfiguration) -> LayerTrigger? {
        let used = Set(configuration.layers.compactMap { $0.trigger?.keyCode })
        return preferredTriggers.first { !used.contains($0) }
            .map { LayerTrigger(keyCode: $0, scope: .builtIn) }
    }
}
