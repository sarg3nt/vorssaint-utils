// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Carbon.HIToolbox
import SwiftUI
import UniformTypeIdentifiers

/// The Keyboard Layers page: one tab per layer and a drawing of the keyboard
/// whose legends are that layer's, the way firmware configurators show it.
/// Click a key to give it a meaning on the layer.
struct KeyLayersSettings: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var permissions = Permissions.shared
    @ObservedObject private var service = KeyLayersService.shared
    @ObservedObject private var secureInput = SecureInputMonitor.shared
    @AppStorage(DefaultsKey.keyLayersEnabled) private var enabled = false

    @State private var configuration = KeyLayerStorage.load(from: .standard)
    @State private var selectedLayerID: UUID?
    @State private var editingKey: UInt16?
    @State private var confirmingClear = false
    @State private var confirmingDelete = false
    @State private var importState: ImportState?
    @State private var importError = false

    private var text: KeyLayersStrings { FeatureStrings.keyLayers(l10n.language) }

    static let layerColors: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .yellow]

    static func color(_ index: Int) -> Color { layerColors[abs(index) % layerColors.count] }

    var body: some View {
        Form {
            Section(text.pageTitle) {
                Toggle(text.enableToggle, isOn: $enabled)
                    .onChange(of: enabled) { _, value in
                        KeyLayersService.shared.syncWithPreferences()
                        guard value, !permissions.accessibility else { return }
                        permissions.requestAccessibility()
                        permissions.openAccessibilitySettings()
                    }
                Text(text.enableCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if enabled { statusRows }
            }
            Section {
                layerTabs
                if let index = selectedIndex { layerControls(configuration.layers[index].id) }
            }
            if let index = selectedIndex {
                Section {
                    KeyboardDiagramView(
                        layer: configuration.layers[index],
                        color: Self.color(configuration.layers[index].colorIndex),
                        isActive: service.activeLayerIDs.contains(configuration.layers[index].id),
                        pressedKeyCode: service.lastPressedKeyCode,
                        editingKey: $editingKey,
                        text: text,
                        onChange: { layer in
                            guard let i = configuration.layers.firstIndex(where: { $0.id == layer.id }) else { return }
                            configuration.layers[i] = layer
                        }
                    )
                    legend(index)
                    actionRow(configuration.layers[index].id)
                }
            }
            if enabled {
                // Its own always-open section, laid out like Quit on close's.
                Section(l10n.s.autoQuitExceptionsTitle) {
                    exceptionsList
                }
            }
        }
        .formStyle(.grouped)
        // Without this the monitor never polls on this page, so the Secure
        // Input warning could not appear.
        .observesSecureInput(isActive: enabled)
        .onAppear {
            configuration = KeyLayerStorage.load(from: .standard)
            if selectedLayerID == nil { selectedLayerID = configuration.layers.first?.id }
            service.publishesPressedKeys = true
        }
        .onDisappear { service.publishesPressedKeys = false }
        .onChange(of: configuration) { _, value in
            KeyLayerStorage.save(value, to: .standard)
            KeyLayersService.shared.syncWithPreferences()
        }
        .sheet(item: $importState) { state in
            KeymapImportSheet(state: state, text: text) { layer in
                var next = configuration
                var layer = layer
                layer.colorIndex = next.layers.count
                layer.trigger = KeyLayerPresets.firstFreeTrigger(in: next)
                next.layers.append(layer)
                configuration = KeyLayerConfiguration.sanitized(next)
                selectedLayerID = layer.id
            }
        }
        .alert(text.importFailed, isPresented: $importError) {
            Button(text.assignDone, role: .cancel) {}
        }
    }

    private var selectedIndex: Int? {
        configuration.layers.firstIndex { $0.id == selectedLayerID } ?? (configuration.layers.isEmpty ? nil : 0)
    }

    // MARK: - Exceptions

    @ObservedObject private var exceptions = MouseAppExceptions.shared
    /// Bumped on every change so the rows redraw. The choices themselves live
    /// in `keyLayersExceptionsWhileOpen` as a string array; nothing else may
    /// write that key.
    @State private var whileOpenRevision = 0

    /// Laid out like Quit on close's list. Each app chooses when it pauses
    /// layers; the caption says which kind of app wants which.
    private var exceptionsList: some View {
        let strings = FeatureStrings.mouseExceptions(l10n.language)
        return AppBundleList(title: l10n.s.autoQuitExceptionsTitle,
                             caption: text.exceptionsCaption,
                             addTitle: strings.addButton,
                             removeLabel: strings.removeButton,
                             bundleIDs: exceptions.list(.keyLayers),
                             reachesEveryApp: true,
                             acceptsExecutables: true,
                             onAdd: { exceptions.add($0, to: .keyLayers) },
                             onRemove: { id in
                                 exceptions.remove(id, from: .keyLayers)
                                 setWhileOpen(false, for: id)
                             },
                             collapsible: false) { id in
            Picker("", selection: Binding(
                get: { _ = whileOpenRevision; return whileOpen.contains(id) },
                set: { setWhileOpen($0, for: id) }
            )) {
                Text(text.whenInFront).tag(false)
                Text(text.whenOpen).tag(true)
            }
            .labelsHidden()
            .fixedSize()
            .help(whileOpen.contains(id) ? text.helpOpen : text.helpInFront)
        }
    }

    private var whileOpen: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: DefaultsKey.keyLayersExceptionsWhileOpen) ?? [])
    }

    private func setWhileOpen(_ on: Bool, for id: String) {
        var set = whileOpen
        if on { set.insert(id) } else { set.remove(id) }
        UserDefaults.standard.set(set.sorted(), forKey: DefaultsKey.keyLayersExceptionsWhileOpen)
        whileOpenRevision &+= 1
        KeyLayersService.shared.syncWithPreferences()
    }

    // MARK: - Status

    @ViewBuilder
    private var statusRows: some View {
        switch service.status {
        case .needsAccessibility:
            warning(text.statusNeedsAccessibility)
        case .waitingForKeyboard:
            warning(text.statusWaitingForKeyboard)
        case .conflict(let keys):
            warning(String(format: text.statusConflictFormat,
                           keys.sorted().compactMap { KeyLayerKeys.names[$0]?.name }.joined(separator: ", ")))
        case .inconsistentKeyboards:
            warning(text.statusInconsistent)
        case .systemRefused:
            warning(text.statusSystemRefused)
        case .pausedForApplication(let reason):
            Label(reason == .inFront ? text.pausedInFront : FeatureStrings.mouseExceptions(l10n.language).pausedKeyLayers,
                  systemImage: "pause.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .off, .running:
            EmptyView()
        }
        switch secureInput.holder {
        case .app(let name, _):
            warning(String(format: text.secureInputPausedFormat, name))
            Button(String(format: l10n.s.secureInputRevealFormat, name)) { secureInput.revealHolder() }
                .controlSize(.small)
        case .unattributed, .unknown:
            warning(text.secureInputPausedUnknown)
        case .off:
            EmptyView()
        }
        if service.scopesWidenedForSuperKey {
            Label(text.superKeyWidened, systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func warning(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.orange)
    }

    // MARK: - Layers

    private var layerTabs: some View {
        HStack(spacing: 8) {
            ForEach(configuration.layers) { layer in
                let selected = layer.id == configuration.layers[selectedIndex ?? 0].id
                Button {
                    selectedLayerID = layer.id
                    editingKey = nil
                } label: {
                    HStack(spacing: 5) {
                        Circle().fill(Self.color(layer.colorIndex)).frame(width: 8, height: 8)
                        Text(layer.name).lineLimit(1)
                        if service.activeLayerIDs.contains(layer.id) {
                            Image(systemName: "bolt.fill").font(.caption2)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(selected ? Self.color(layer.colorIndex).opacity(0.25) : .clear))
                    .overlay(Capsule().strokeBorder(.secondary.opacity(0.4)))
                }
                .buttonStyle(.plain)
            }
            Button {
                var next = configuration
                let layer = KeyLayer(name: String(format: text.newLayerNameFormat, next.layers.count + 1),
                                     colorIndex: next.layers.count,
                                     trigger: KeyLayerPresets.firstFreeTrigger(in: next))
                next.layers.append(layer)
                configuration = next
                selectedLayerID = layer.id
            } label: {
                Image(systemName: "plus")
            }
            .help(text.addLayer)
            .disabled(configuration.layers.count >= KeyLayerHIDMappingSupport.maximumLayerKeys)
            Spacer()
            Menu(text.presets) {
                ForEach(KeyLayerPreset.allCases) { preset in
                    Button(presetName(preset)) {
                        let next = preset.applying(to: configuration, name: presetName(preset))
                        configuration = next
                        selectedLayerID = next.layers.last?.id
                    }
                }
            }
            .fixedSize()
            .disabled(configuration.layers.count >= KeyLayerHIDMappingSupport.maximumLayerKeys)
            Button(text.importButton) { chooseImportFile() }
                .disabled(configuration.layers.count >= KeyLayerHIDMappingSupport.maximumLayerKeys)
        }
    }

    private func presetName(_ preset: KeyLayerPreset) -> String {
        switch preset {
        case .navigationIJKL: return text.presetIJKL
        case .arrowsHJKL: return text.presetHJKL
        }
    }

    /// Bindings look the layer up by id on every access: a binding that held
    /// an index would read past the end once its layer is deleted.
    private func layerBinding(_ id: UUID) -> Binding<KeyLayer> {
        Binding(
            get: { configuration.layers.first { $0.id == id } ?? KeyLayer(id: id, name: "", trigger: nil) },
            set: { layer in
                guard let index = configuration.layers.firstIndex(where: { $0.id == id }) else { return }
                configuration.layers[index] = layer
            }
        )
    }

    @ViewBuilder
    private func layerControls(_ id: UUID) -> some View {
        let layer = layerBinding(id)
        TextField(text.layerName, text: layer.name)
        Picker(text.layerKey, selection: triggerKeyBinding(layer)) {
            Text(text.noLayerKey).tag(UInt16?.none)
            ForEach(triggerChoices(excluding: id), id: \.self) { keyCode in
                Text(KeyLayerKeys.names[keyCode]?.name ?? "?").tag(UInt16?.some(keyCode))
            }
        }
        if let keyCode = layer.wrappedValue.trigger?.keyCode, KeyLayerKeys.isLeftModifier(keyCode) {
            Text(text.leftModifierWarning).font(.caption).foregroundStyle(.orange)
        }
        if let keyCode = layer.wrappedValue.trigger?.keyCode, service.superKeyConflictKeys.contains(keyCode) {
            superKeyConflict(keyCode: keyCode)
        }
        Picker(text.mode, selection: layer.mode) {
            Text(text.modeHold).tag(LayerMode.hold)
            Text(text.modeHoldLock).tag(LayerMode.holdDoubleTapToLock)
            Text(text.modeToggle).tag(LayerMode.toggle)
        }
        Picker(text.scope, selection: scopeBinding(layer)) {
            Text(text.scopeBuiltIn).tag(LayerDeviceScope.builtIn)
            Text(text.scopeAll).tag(LayerDeviceScope.all)
            Text(text.scopeExternal).tag(LayerDeviceScope.external)
        }
        .disabled(layer.wrappedValue.trigger == nil)
        unsetModifiersRow(layer)
        if layer.wrappedValue.mode != .toggle {
            Picker(text.tapAction, selection: tapActionBinding(layer)) {
                Text(text.tapNothing).tag(UInt16?.none)
                ForEach(Self.tapActionKeys, id: \.self) { keyCode in
                    Text(KeyLayerKeys.names[keyCode]?.name ?? "?").tag(UInt16?.some(keyCode))
                }
            }
        }
        HStack {
            Spacer()
            Button(text.deleteLayer, role: .destructive) { confirmingDelete = true }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .confirmationDialog(text.deleteConfirmTitle, isPresented: $confirmingDelete) {
                    Button(text.deleteLayer, role: .destructive) {
                        editingKey = nil
                        configuration.layers.removeAll { $0.id == id }
                        selectedLayerID = configuration.layers.first?.id
                    }
                    Button(text.cancel, role: .cancel) {}
                } message: {
                    Text(String(format: text.deleteConfirmMessageFormat, layer.wrappedValue.name))
                }
        }
    }

    /// The Super Key already owns this layer key. Offer it to the layer alone
    /// or to both, with the Super Key's modifiers riding on unset keys.
    private func superKeyConflict(keyCode: UInt16) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(String(format: text.superKeyConflictFormat, KeyLayerKeys.names[keyCode]?.name ?? ""),
                  systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            HStack {
                Button(text.takeOverButton) { KeyLayersService.shared.takeKeyFromSuperKey(combine: false) }
                Button(text.combineButton) {
                    KeyLayersService.shared.takeKeyFromSuperKey(combine: true)
                    configuration = KeyLayerStorage.load(from: .standard)
                }
            }
            .controlSize(.small)
            Text(text.combineCaption).font(.caption).foregroundStyle(.secondary)
        }
        .font(.caption)
    }

    /// Modifiers added to the keys a layer doesn't assign: the layer key also
    /// working as a Super Key. Drawn like the Super Key page's own diagram, so
    /// the two read as the same idea.
    @ViewBuilder
    private func unsetModifiersRow(_ layer: Binding<KeyLayer>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text.unsetModifiersLabel)
            HStack(spacing: 10) {
                VStack(spacing: 3) {
                    layerKeyCap(layer.wrappedValue.trigger?.keyCode)
                    Text(FeatureStrings.superKey(l10n.language).holdHint)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                Image(systemName: "arrow.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 14)
                HStack(spacing: 5) {
                    ForEach([(GlobalShortcutModifiers.shift, "⇧"), (.control, "⌃"), (.option, "⌥"), (.command, "⌘")],
                            id: \.1) { modifier, symbol in
                        modifierKeyCap(symbol, selected: layer.wrappedValue.unsetKeyModifiers.contains(modifier)) {
                            if layer.wrappedValue.unsetKeyModifiers.contains(modifier) {
                                layer.wrappedValue.unsetKeyModifiers.remove(modifier)
                            } else {
                                layer.wrappedValue.unsetKeyModifiers.insert(modifier)
                            }
                        }
                    }
                }
                .padding(.bottom, 14)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            Text(text.unsetModifiersCaption).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func layerKeyCap(_ keyCode: UInt16?) -> some View {
        HStack(spacing: 4) {
            if keyCode == KeyLayerKeys.capsLock {
                Image(systemName: "capslock").font(.system(size: 11, weight: .semibold))
            }
            Text(keyCode.flatMap { KeyLayerKeys.names[$0]?.name } ?? text.noLayerKey)
                .font(.system(size: 12, weight: .medium))
        }
        .padding(.horizontal, 8)
        .frame(minWidth: 84, minHeight: 30)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
    }

    private func modifierKeyCap(_ symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(minWidth: 30, minHeight: 30)
                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.1)))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private static let tapActionKeys: [UInt16] = [
        UInt16(kVK_Escape), UInt16(kVK_Return), UInt16(kVK_Tab), UInt16(kVK_Delete), UInt16(kVK_Space),
    ]

    private static let triggerKeys: [UInt16] = [
        KeyLayerKeys.capsLock, UInt16(kVK_RightOption), UInt16(kVK_RightCommand), UInt16(kVK_RightControl),
        UInt16(kVK_RightShift), UInt16(kVK_Option), UInt16(kVK_Command), UInt16(kVK_Control), UInt16(kVK_Shift),
        UInt16(kVK_Escape), UInt16(kVK_Help), UInt16(kVK_Home), UInt16(kVK_End), UInt16(kVK_PageUp),
        UInt16(kVK_PageDown), UInt16(kVK_ForwardDelete), UInt16(kVK_ANSI_KeypadClear), UInt16(kVK_ISO_Section),
        UInt16(kVK_JIS_Eisu), UInt16(kVK_JIS_Kana),
    ].filter(KeyLayerKeys.canBeLayerKey)

    /// Keys another layer already holds on overlapping keyboards are left out.
    private func triggerChoices(excluding id: UUID) -> [UInt16] {
        let scope = configuration.layers.first { $0.id == id }?.trigger?.scope ?? .builtIn
        let taken = configuration.layers.compactMap { layer -> UInt16? in
            guard layer.id != id, let trigger = layer.trigger,
                  KeyLayerKeys.scopesOverlap(trigger.scope, scope) else { return nil }
            return trigger.keyCode
        }
        return Self.triggerKeys.filter { !taken.contains($0) }
    }

    private func triggerKeyBinding(_ layer: Binding<KeyLayer>) -> Binding<UInt16?> {
        Binding(
            get: { layer.wrappedValue.trigger?.keyCode },
            set: { keyCode in
                var next = layer.wrappedValue
                let scope = next.trigger?.scope ?? .builtIn
                next.trigger = keyCode.map { LayerTrigger(keyCode: $0, scope: scope) }
                // A layer key means nothing on its own layer.
                if let keyCode { next.setOutput(nil, for: keyCode) }
                layer.wrappedValue = next
            }
        )
    }

    private func scopeBinding(_ layer: Binding<KeyLayer>) -> Binding<LayerDeviceScope> {
        Binding(
            get: { layer.wrappedValue.trigger?.scope ?? .builtIn },
            set: { scope in layer.wrappedValue.trigger?.scope = scope }
        )
    }

    private func tapActionBinding(_ layer: Binding<KeyLayer>) -> Binding<UInt16?> {
        Binding(
            get: {
                guard case .key(let keyCode, _, _)? = layer.wrappedValue.tapAction else { return nil }
                return keyCode
            },
            set: { keyCode in
                layer.wrappedValue.tapAction = keyCode.map { .key(keyCode: $0, modifiers: [], exact: false) }
            }
        )
    }

    // MARK: - Diagram footer

    private func legend(_ index: Int) -> some View {
        let color = Self.color(configuration.layers[index].colorIndex)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                Label(text.legendNormal, systemImage: "triangle").labelStyle(LegendStyle(color: .secondary))
                Label(text.legendBlank, systemImage: "square.dashed").labelStyle(LegendStyle(color: .secondary))
                Label(text.legendAssigned, systemImage: "arrow.left").labelStyle(LegendStyle(color: color))
            }
            Text("\(text.topRowNote) \(text.tryIt)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func actionRow(_ id: UUID) -> some View {
        let layer = layerBinding(id)
        return HStack {
            Button(text.blankUnset) {
                layer.wrappedValue = layer.wrappedValue.blankingUnsetKeys(allKeyCodes: KeyboardLayoutGeometry.allKeyCodes)
            }
            Button(text.restoreNormal) {
                layer.wrappedValue = layer.wrappedValue.restoringNormalKeys()
            }
            Spacer()
            Button(text.clearLayer, role: .destructive) { confirmingClear = true }
                .confirmationDialog(text.clearConfirmTitle, isPresented: $confirmingClear) {
                    Button(text.clearConfirmButton, role: .destructive) {
                        layer.wrappedValue = layer.wrappedValue.cleared()
                    }
                    Button(text.cancel, role: .cancel) {}
                } message: {
                    Text(text.clearConfirmMessage)
                }
        }
    }

    // MARK: - Import

    private func chooseImportFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, UTType(filenameExtension: "vil") ?? .json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url), let keymap = try? KeymapImport.parse(data) else {
            importError = true
            return
        }
        importState = ImportState(keymap: keymap, name: url.deletingPathExtension().lastPathComponent)
    }
}

private struct LegendStyle: LabelStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.foregroundStyle(color)
            configuration.title
        }
        .font(.caption)
    }
}

struct ImportState: Identifiable {
    let id = UUID()
    let keymap: KeymapImport.Keymap
    let name: String
}

/// Pick a layer from an export, see what comes across, and add it.
private struct KeymapImportSheet: View {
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
