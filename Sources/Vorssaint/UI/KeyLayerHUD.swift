// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// A small pill near the bottom of the screen while a layer is locked on.
///
/// Only locked layers show: a held layer is under your finger already, and a
/// locked one is the only way to lose track of what the keyboard is doing.
/// It never takes focus or clicks.
final class KeyLayerHUD {
    static let shared = KeyLayerHUD()

    private var panel: OverlayPanel?

    private init() {}

    /// Main thread. Reads what to show from the service and the stored layers.
    func update() {
        let configuration = KeyLayerStorage.load(from: .standard)
        let locked = KeyLayersService.shared.lockedLayerIDs
        let layers: [KeyLayer]
        switch configuration.hudMode {
        case .never: layers = []
        case .lockedOnly: layers = configuration.layers.filter { locked.contains($0.id) }
        case .always: layers = configuration.layers.filter { KeyLayersService.shared.activeLayerIDs.contains($0.id) }
        }
        guard !layers.isEmpty, let screen = NSScreen.main else {
            panel?.orderOut(nil)
            return
        }
        let host = NSHostingView(rootView: KeyLayerHUDView(layers: layers))
        let size = host.fittingSize
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.contentView = host
        let frame = screen.visibleFrame
        panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.minY + 40,
                              width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
    }

    private func makePanel() -> OverlayPanel {
        let panel = OverlayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return panel
    }
}

private struct KeyLayerHUDView: View {
    let layers: [KeyLayer]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(layers) { layer in
                HStack(spacing: 6) {
                    Circle().fill(KeyLayersSettings.color(layer.colorIndex)).frame(width: 9, height: 9)
                    Text(layer.name).font(.system(size: 13, weight: .semibold))
                    Image(systemName: "lock.fill").font(.system(size: 10))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.secondary.opacity(0.25)))
        .padding(6)
        .accessibilityElement(children: .combine)
    }
}
