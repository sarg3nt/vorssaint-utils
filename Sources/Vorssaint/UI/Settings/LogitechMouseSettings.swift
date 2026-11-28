// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// The Logitech mice card on the Mouse page (issues #4451, #2510): connected
/// mice with their battery, which hidden controls become extra buttons, and
/// the optional DPI, scroll wheel and thumb wheel settings written to the
/// mouse. Everything below the status is locked while another driver owns
/// the mouse or macOS refuses access, since none of it could reach the mouse.
struct LogitechMouseSection: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var service = LogitechMouseService.shared
    @ObservedObject private var permissions = Permissions.shared
    @AppStorage(DefaultsKey.logitechMouseEnabled) private var enabled = false
    @AppStorage(DefaultsKey.logitechMouseDPIEnabled) private var dpiEnabled = false
    @AppStorage(DefaultsKey.logitechMouseDPI) private var dpi = Defaults.defaultLogitechMouseDPI
    @AppStorage(DefaultsKey.logitechMouseWheelEnabled) private var wheelEnabled = false
    @AppStorage(DefaultsKey.logitechMouseRatchet) private var ratchet = true
    @AppStorage(DefaultsKey.logitechMouseFreeSpinThreshold) private var freeSpinThreshold =
        Defaults.defaultLogitechMouseFreeSpinThreshold
    @AppStorage(DefaultsKey.logitechMouseRatchetForce) private var ratchetForce =
        Defaults.defaultLogitechMouseRatchetForce
    @AppStorage(DefaultsKey.logitechMouseThumbwheelInverted) private var thumbwheelInverted = false
    @State private var controls = LogitechControl.decode(
        UserDefaults.standard.stringArray(forKey: DefaultsKey.logitechMouseControls) ?? LogitechControl.defaultStorage)
    @State private var draftDPI: Double?

    private var text: LogitechMouseStrings { FeatureStrings.logitechMouse(l10n.language) }

    var body: some View {
        SettingsCard {
            SettingsRow(symbol: "computermouse", title: text.enableLabel, caption: text.caption) {
                Toggle(text.enableLabel, isOn: $enabled)
                    .labelsHidden()
                    .onChange(of: enabled) { _, on in
                        apply()
                        if on && !permissions.accessibility { permissions.requestAccessibility() }
                    }
            }
            if enabled {
                VStack(alignment: .leading, spacing: 12) {
                    status
                    VStack(alignment: .leading, spacing: 12) {
                        Divider()
                        buttons
                        Divider()
                        dpiSettings
                        Divider()
                        wheelSettings
                        Divider()
                        Toggle(text.thumbwheelInvert, isOn: $thumbwheelInverted)
                            .onChange(of: thumbwheelInverted) { _, _ in apply() }
                    }
                    .disabled(isBlocked)
                    .opacity(isBlocked ? 0.45 : 1)
                }
                .padding(.leading, settingsRowTextInset)
            }
        }
        .settingsSectionAnchor(.logitechMouse, cornerRadius: 16)
    }

    private var isBlocked: Bool {
        service.conflictingApp != nil || service.accessState != .ok
    }

    private func apply() {
        LogitechMouseService.shared.syncWithPreferences()
    }

    // MARK: - Status

    @ViewBuilder private var status: some View {
        if let app = service.conflictingApp {
            notice(String(format: text.conflictFormat, app), symbol: "exclamationmark.triangle.fill")
        } else if service.accessState == .notPermitted {
            notice(text.notPermitted, symbol: "lock.fill")
        } else if service.accessState == .seizedByOtherApp {
            notice(text.seized, symbol: "exclamationmark.triangle.fill")
        } else if service.devices.isEmpty {
            notice(text.noDevice, symbol: "computermouse")
        } else {
            ForEach(service.devices) { device in
                HStack(spacing: 8) {
                    Image(systemName: "computermouse.fill").foregroundStyle(.secondary)
                    Text(device.name)
                    Spacer()
                    Text(stateText(device))
                        .foregroundStyle(device.state == .conflict ? .orange : .secondary)
                        .monospacedDigit()
                }
            }
        }
    }

    private func stateText(_ device: LogitechMouseService.DeviceSummary) -> String {
        switch device.state {
        case .probing: return text.searching
        case .disconnected: return text.asleep
        case .unsupported: return text.unsupported
        case .conflict: return text.conflictUnknown
        case .ready:
            guard let battery = device.battery else { return "" }
            return battery.charging ? "\(battery.percent)% · \(text.charging)" : "\(battery.percent)%"
        }
    }

    private func notice(_ message: String, symbol: String) -> some View {
        Label(message, systemImage: symbol)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Buttons

    /// Controls offered by the connected mice, or every known control while
    /// none is connected so the choice can be made ahead of time.
    private var offeredControls: [LogitechControl] {
        let offered = Set(service.devices.flatMap(\.availableControls))
        return offered.isEmpty ? LogitechControl.allCases : LogitechControl.allCases.filter(offered.contains)
    }

    private var buttons: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text.buttonsHeader).font(.headline)
            ForEach(offeredControls) { control in
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(text.name(of: control), isOn: binding(for: control))
                    if control == .gesture {
                        caption(text.gestureHint)
                    }
                    if controls.contains(control) {
                        caption(String(format: text.bindFootnoteFormat, buttonName(control)))
                    }
                }
            }
        }
    }

    private func caption(_ string: String) -> some View {
        Text(string)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func buttonName(_ control: LogitechControl) -> String {
        MouseButtonShortcutSupport.buttonName(for: control.buttonNumber,
                                              strings: FeatureStrings.mouseButtons(l10n.language))
    }

    private func binding(for control: LogitechControl) -> Binding<Bool> {
        Binding(
            get: { controls.contains(control) },
            set: { on in
                if on { controls.insert(control) } else { controls.remove(control) }
                UserDefaults.standard.set(LogitechControl.allCases.filter(controls.contains).map(\.storageValue),
                                          forKey: DefaultsKey.logitechMouseControls)
                apply()
            })
    }

    // MARK: - DPI

    /// The connected mouse's own range, or the MX Master 4's before one connects.
    private var dpiBounds: ClosedRange<Int> {
        guard let range = service.devices.compactMap(\.dpiRange).first, range.maximum > range.minimum else {
            return LogitechControlSupport.fallbackDPIRange
        }
        return range.minimum...range.maximum
    }

    @ViewBuilder private var dpiSettings: some View {
        Toggle(text.dpiToggle, isOn: $dpiEnabled)
            .onChange(of: dpiEnabled) { _, _ in apply() }
        if dpiEnabled {
            let bounds = dpiBounds
            let range = service.devices.compactMap(\.dpiRange).first
            HStack {
                // Only a released slider writes: every write is a round trip
                // to the mouse.
                Slider(value: Binding(get: { draftDPI ?? Double(dpi) }, set: { draftDPI = $0 }),
                       in: Double(bounds.lowerBound)...Double(bounds.upperBound),
                       step: Double(LogitechControlSupport.dpiSliderStep)) { editing in
                    guard !editing, let draft = draftDPI else { return }
                    dpi = range?.nearest(to: Int(draft)) ?? Int(draft)
                    draftDPI = nil
                    apply()
                }
                Text("\(Int(draftDPI ?? Double(dpi))) DPI")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 80, alignment: .trailing)
            }
        }
    }

    // MARK: - Wheel

    private var tunableTorque: Bool {
        service.devices.isEmpty || service.devices.contains(where: \.tunableTorque)
    }

    @ViewBuilder private var wheelSettings: some View {
        Toggle(text.wheelToggle, isOn: $wheelEnabled)
            .onChange(of: wheelEnabled) { _, _ in apply() }
        if wheelEnabled {
            Toggle(text.ratchetLabel, isOn: $ratchet)
                .onChange(of: ratchet) { _, _ in apply() }
            if ratchet {
                labeledSlider(text.disengageLabel, value: $freeSpinThreshold,
                              range: LogitechControlSupport.autoDisengageRange)
                if tunableTorque {
                    labeledSlider(text.torqueLabel, value: $ratchetForce, range: LogitechControlSupport.torqueRange)
                }
            }
        }
    }

    private func labeledSlider(_ title: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        HStack {
            Text(title)
            Slider(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
                   in: Double(range.lowerBound)...Double(range.upperBound), step: 1) { editing in
                if !editing { apply() }
            }
            Text("\(value.wrappedValue)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 32, alignment: .trailing)
        }
    }
}
