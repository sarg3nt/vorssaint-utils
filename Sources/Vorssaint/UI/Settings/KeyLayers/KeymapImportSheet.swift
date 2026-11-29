// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

struct ImportState: Identifiable {
    let id = UUID()
    let keymap: KeymapImport.Keymap
    let name: String
}

/// Pick a layer from an export, see what comes across, and add it.
struct KeymapImportSheet: View {
    let state: ImportState
    let text: KeyLayersStrings
    let onImport: (KeyLayer) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var layerIndex = 1
    @State private var keepBlank = true

    var body: some View {
        let imported = state.keymap.layer(layerIndex, keepBlankKeys: keepBlank)
        let assigned = imported.mappings.filter { $0.output != .blocked }.count
        let blank = imported.mappings.count - assigned
        VStack(alignment: .leading, spacing: 12) {
            Text(text.importTitle).font(.headline)
            Text(text.importCaption).font(.caption).foregroundStyle(.secondary)
            Picker(text.importLayer, selection: $layerIndex) {
                ForEach(1..<state.keymap.layers.count, id: \.self) { Text("\($0)").tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle(text.importKeepBlank, isOn: $keepBlank)
            Text(String(format: text.importSummaryFormat, assigned, blank, imported.skipped.count))
                .font(.callout)
            if imported.layerKeyCount > 0 {
                Text(String(format: text.importLayerKeysFormat, imported.layerKeyCount))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(text.cancel, role: .cancel) { dismiss() }
                Button(text.importAction) {
                    onImport(KeyLayer(name: "\(state.name) \(layerIndex)", trigger: nil,
                                      mappings: imported.mappings))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(imported.mappings.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
