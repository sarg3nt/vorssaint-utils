// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Logitech HID++ framing, parsing and the per-device session. The simulated
/// mouse answers with bytes captured from an MX Master 4 (firmware protocol
/// 4.5) on a Bolt receiver, slot 2, so feature indices and control IDs match a
/// real device rather than a reading of the protocol.
enum LogitechHIDPPTests {
    static func run(_ suite: TestSuite) {
        framing(suite)
        parsing(suite)
        controls(suite)
        session(suite)
        integration(suite)
    }

    // MARK: Catalog, strings and battery

    private static func integration(_ suite: TestSuite) {
        let feature = AppFeature.logitechMouse
        suite.expect(feature.group == .mouseKeyboard && !feature.installedByDefault
                        && feature.permissions == [.accessibility]
                        && feature.enabledKeys == [DefaultsKey.logitechMouseEnabled]
                        && feature.settingsDestination.sectionAnchor == .logitechMouse,
                     "Logitech mice is an opt-in Mouse and keyboard feature with its own Mouse card")
        suite.expect(Defaults.registeredDefaults[DefaultsKey.logitechMouseEnabled] as? Bool == false
                        && Defaults.registeredDefaults[DefaultsKey.logitechMouseControls] as? [String] == ["00C3", "01A0"]
                        && Defaults.registeredDefaults[DefaultsKey.logitechMouseDPIEnabled] as? Bool == false
                        && Defaults.registeredDefaults[DefaultsKey.logitechMouseWheelEnabled] as? Bool == false,
                     "nothing is written to the mouse until the user turns a setting on")
        suite.expect(SettingsBackupSupport.exportKeys().isSuperset(of: [
            DefaultsKey.logitechMouseEnabled, DefaultsKey.logitechMouseControls,
            DefaultsKey.logitechMouseDPIEnabled, DefaultsKey.logitechMouseDPI,
            DefaultsKey.logitechMouseWheelEnabled, DefaultsKey.logitechMouseRatchet,
            DefaultsKey.logitechMouseFreeSpinThreshold, DefaultsKey.logitechMouseRatchetForce,
            DefaultsKey.logitechMouseThumbwheelInverted,
        ]), "backup and restore include every Logitech mouse setting")

        let english = FeatureStrings.logitechMouse(.enUS)
        for language in AppLanguage.allCases {
            let strings = FeatureStrings.logitechMouse(language)
            let all = [strings.title, strings.caption, strings.enableLabel, strings.searching, strings.noDevice,
                       strings.asleep, strings.unsupported, strings.conflictFormat, strings.conflictUnknown,
                       strings.notPermitted, strings.seized, strings.charging, strings.buttonsHeader,
                       strings.gestureButton, strings.modeShiftButton, strings.hapticPanel,
                       strings.bindFootnoteFormat, strings.dpiToggle, strings.wheelToggle,
                       strings.ratchetLabel, strings.disengageLabel, strings.torqueLabel, strings.thumbwheelInvert]
            suite.expect(all.allSatisfy { !$0.isEmpty }, "\(language) has every Logitech mouse string")
            suite.expect(strings.conflictFormat.components(separatedBy: "%@").count
                            == english.conflictFormat.components(separatedBy: "%@").count
                            && strings.bindFootnoteFormat.components(separatedBy: "%@").count == 2,
                         "\(language) keeps the Logitech placeholders")
        }

        let staleBluetooth = PeripheralBatteryDevice(id: "bt:mx", name: "MX Master 4", percent: 70, kind: .mouse)
        let receiver = PeripheralBatteryDevice(id: "logitech-hidpp:1:2", name: "MX Master 4", percent: 100, kind: .mouse)
        let keyboard = PeripheralBatteryDevice(id: "bt:kb", name: "MX Keys", percent: 50, kind: .keyboard)
        let merged = PeripheralBatterySampler.uniqueDevices(from: [staleBluetooth, keyboard, receiver], preferring: [receiver])
        suite.expect(merged.count == 2 && merged.contains(receiver) && merged.contains(keyboard),
                     "the receiver's HID++ reading replaces a stale Bluetooth copy of the same mouse")
        suite.expect(PeripheralBatterySampler.uniqueDevices(from: [staleBluetooth, keyboard]).count == 2,
                     "without a Logitech reading the list is unchanged")
        suite.expect(LogitechBatterySnapshot.device(name: nil, battery: nil, key: "x") == nil
                        && LogitechBatterySnapshot.device(name: "MX Master 4", battery: HIDPPBattery(percent: 40, level: .good, charging: false),
                                                          key: "1:2")?.kind == .mouse,
                     "only mice with a battery reading join the list")
        suite.expect(LogitechControlSupport.isPointingDevice(receiverReport: [0x10, 0x02, 0x41, 0x10, 0x02, 0x42, 0xB0])
                        && !LogitechControlSupport.isPointingDevice(receiverReport: [0x10, 0x01, 0x41, 0x10, 0x01, 0x6B, 0xB3]),
                     "a mouse on the receiver is driven, a keyboard is left alone")
    }

    // MARK: Framing

    private static func framing(_ suite: TestSuite) {
        let battery = HIDPPFrame(deviceIndex: 0x02, featureIndex: 0x09, function: 1, softwareID: 0xB)
        suite.expect(battery.encoded(longOnly: false) == [0x10, 0x02, 0x09, 0x1B, 0, 0, 0],
                     "a parameterless request fits a short report")
        let ble = battery.encoded(longOnly: true)
        suite.expect(ble.count == 20 && ble[0] == 0x11 && Array(ble[1...3]) == [0x02, 0x09, 0x1B],
                     "a long-only Bluetooth interface promotes short requests to long")
        let divert = HIDPPFrame(deviceIndex: 0x02, featureIndex: 0x0D, function: 3, softwareID: 0xB,
                                parameters: [0x00, 0xC3, 0x03, 0x00, 0x00]).encoded(longOnly: false)
        suite.expect(divert.count == 20 && divert[0] == 0x11, "more than three parameters need a long report")

        let reply = HIDPPFrame(report: [0x11, 0x02, 0x09, 0x1B, 0x64, 0x08, 0x00] + Array(repeating: 0, count: 13))
        suite.expect(reply == HIDPPFrame(deviceIndex: 0x02, featureIndex: 0x09, function: 1, softwareID: 0xB,
                                         parameters: [0x64, 0x08, 0x00] + Array(repeating: 0, count: 13)),
                     "a long reply decodes device, feature, function, software ID and parameters")
        suite.expect(HIDPPFrame(report: []) == nil && HIDPPFrame(report: [0x10, 0x02, 0x09]) == nil
                        && HIDPPFrame(report: [0x11, 0x02, 0x09, 0x1B, 0x64, 0x08, 0x00]) == nil
                        && HIDPPFrame(report: [0x20, 0, 0, 0, 0, 0, 0]) == nil,
                     "truncated reports and other report IDs are rejected, never read past their end")

        let error = HIDPPFrame(report: [0x11, 0x02, 0xFF, 0x0D, 0x3B, 0x05] + Array(repeating: 0, count: 14))!
        suite.expect(HIDPPError.parse(error) == HIDPPError(featureIndex: 0x0D, function: 3, softwareID: 0xB, code: 5),
                     "a 2.0 error reply names the refused feature, function and software ID")
        let sleeping = HIDPPFrame(report: [0x10, 0x02, 0x8F, 0x00, 0x1B, 0x04, 0x00])!
        suite.expect(HIDPPError.parse(sleeping)?.featureIndex == 0x00 && HIDPPError.parse(sleeping)?.code == 4,
                     "a receiver's 1.0 error for an unreachable device is recognised")

        suite.expect(HIDPPRequest.receiverEnableNotifications() == [0x10, 0xFF, 0x80, 0x00, 0x00, 0x09, 0x00]
                        && HIDPPRequest.receiverAnnounceDevices() == [0x10, 0xFF, 0x80, 0x02, 0x02, 0x00, 0x00],
                     "receiver register writes match the bytes the Bolt receiver accepted")
    }

    // MARK: Parsing

    private static func parsing(_ suite: TestSuite) {
        func frame(_ feature: UInt8, _ function: UInt8, _ params: [UInt8], swid: UInt8 = 0xB) -> HIDPPFrame {
            HIDPPFrame(deviceIndex: 2, featureIndex: feature, function: function, softwareID: swid, parameters: params)
        }

        suite.expect(HIDPPParse.unifiedBattery(frame(0x09, 1, [0x64, 0x08, 0x00]))
                        == HIDPPBattery(percent: 100, level: .full, charging: false)
                        && HIDPPParse.unifiedBattery(frame(0x09, 1, [0x28, 0x04, 0x01]))
                        == HIDPPBattery(percent: 40, level: .good, charging: true),
                     "unified battery reads percent, level and charging")
        suite.expect(HIDPPParse.unifiedBattery(frame(0x09, 1, [0xC8, 0x08, 0x00])) == nil
                        && HIDPPParse.unifiedBattery(frame(0x09, 1, [0x64])) == nil,
                     "an impossible percentage or short reply is not a battery reading")

        suite.expect(HIDPPParse.rootFeature(frame(0, 0, [0x0D, 0x00, 0x06]))! == (0x0D, 0x06)
                        && HIDPPParse.rootFeature(frame(0, 0, [0x00, 0x00, 0x00])) == nil,
                     "root getFeature reports the index, with 0 meaning absent")

        let gesture = HIDPPParse.controlInfo(frame(0x0D, 1, [0x00, 0xC3, 0x00, 0x9C, 0x31, 0x00, 0x02, 0x03, 0x05]))
        suite.expect(gesture?.cid == 0x00C3 && gesture?.isDivertable == true && gesture?.hasRawXY == true,
                     "the gesture button is divertable with raw XY")
        let leftClick = HIDPPParse.controlInfo(frame(0x0D, 1, [0x00, 0x50, 0x00, 0x38, 0x01, 0x00, 0x01, 0x00, 0x04]))
        suite.expect(leftClick?.isDivertable == false, "the left click is never divertable")

        suite.expect(HIDPPParse.divertedButtons(frame(0x0D, 0, [0x00, 0xC3, 0, 0, 0, 0, 0, 0], swid: 0)) == [0x00C3]
                        && HIDPPParse.divertedButtons(frame(0x0D, 0, [0x00, 0xC3, 0x01, 0xA0, 0, 0, 0, 0], swid: 0))
                        == [0x00C3, 0x01A0]
                        && HIDPPParse.divertedButtons(frame(0x0D, 0, Array(repeating: 0, count: 16), swid: 0)).isEmpty,
                     "diverted-button events list every held control; all zeros releases everything")

        for divert in [false, true] {
            for raw in [false, true] {
                let call = HIDPPRequest.setReporting(index: 0x0D, cid: 0x00C3, divert: divert, rawXY: raw)
                suite.expect(call.parameters[2] & 0x0C == 0,
                             "setCidReporting never touches persistent diversion (divert \(divert), rawXY \(raw))")
            }
        }
        suite.expect(HIDPPRequest.setReporting(index: 0x0D, cid: 0x00C3, divert: true).parameters == [0x00, 0xC3, 0x03, 0, 0]
                        && HIDPPRequest.setReporting(index: 0x0D, cid: 0x00C3, divert: false).parameters == [0x00, 0xC3, 0x02, 0, 0]
                        && HIDPPRequest.setReporting(index: 0x0D, cid: 0x00C3, divert: true, rawXY: true).parameters[2] == 0x33,
                     "divert, release and divert-with-raw-XY use flags 0x03, 0x02 and 0x33")

        let dpi = HIDPPParse.dpiRange(frame(0x14, 1, [0x00, 0x00, 0xC8, 0xE0, 0x32, 0x1F, 0x40, 0x00, 0x00]))
        suite.expect(dpi?.minimum == 200 && dpi?.maximum == 8000 && dpi?.values.count == 157
                        && dpi?.nearest(to: 1010) == 1000 && dpi?.nearest(to: 99_999) == 8000,
                     "the MX Master 4 DPI list expands to 200…8000 in steps of 50")
        suite.expect(HIDPPParse.dpiRange(frame(0x14, 1, [0x00, 0x01, 0x90, 0x03, 0x20, 0x06, 0x40]))?.values == [400, 800, 1600],
                     "a discrete DPI list stays as listed")
        suite.expect(HIDPPParse.dpiRange(frame(0x14, 1, [0x00, 0xE0, 0x32, 0x1F, 0x40])) == nil,
                     "a step marker without a lower bound is rejected")
        suite.expect(HIDPPParse.currentDPI(frame(0x14, 2, [0x00, 0x03, 0xE8, 0x03, 0xE8])) == 1000,
                     "current DPI reads the first value")

        suite.expect(HIDPPParse.smartShift(frame(0x11, 1, [0x02, 0x0F, 0x64]))
                        == HIDPPSmartShift(ratchet: true, autoDisengage: 15, torque: 100)
                        && HIDPPParse.smartShiftCapabilities(frame(0x11, 0, [0x01, 0x0A, 0x4B, 0x0E]))
                        == HIDPPSmartShiftCapabilities(tunableTorque: true, defaultAutoDisengage: 10, defaultTorque: 75),
                     "SmartShift status and capabilities match the captured MX Master 4 values")
        suite.expect(HIDPPRequest.setSmartShift(index: 0x11, ratchet: false, autoDisengage: 11, torque: 100).parameters
                        == [0x01, 0x0B, 0x64],
                     "SmartShift writes mode, auto-disengage and torque")

        suite.expect(HIDPPParse.thumbwheelStatus(frame(0x13, 1, [0x01, 0x00]))! == (true, false),
                     "a thumbwheel left diverted by another driver is detected")

        let bolt = HIDPPParse.receiverConnection([0x10, 0x02, 0x41, 0x10, 0x02, 0x42, 0xB0])
        suite.expect(bolt?.slot == 2 && bolt?.online == true && bolt?.wirelessPID == 0xB042,
                     "the Bolt arrival notification captured from an MX Master 4 decodes")
        suite.expect(HIDPPParse.receiverConnection([0x10, 0x02, 0x41, 0x10, 0x42, 0x42, 0xB0])?.online == false
                        && HIDPPParse.receiverConnection([0x10, 0x07, 0x41, 0x10, 0x02, 0x42, 0xB0]) == nil,
                     "offline devices and impossible slots are recognised")
    }

    // MARK: Controls

    private static func controls(_ suite: TestSuite) {
        suite.expect(LogitechControl.allCases.allSatisfy {
            MouseButtonShortcutSupport.buttonRange.contains($0.buttonNumber)
                && $0.buttonNumber != MouseButtonShortcutSupport.backButtonNumber
                && $0.buttonNumber != MouseButtonShortcutSupport.forwardButtonNumber
        } && Set(LogitechControl.allCases.map(\.buttonNumber)).count == LogitechControl.allCases.count,
                     "every diverted control gets its own bindable button, clear of Back and Forward")
        suite.expect(LogitechControl.gesture.buttonNumber == 5, "the gesture button arrives as button 5 (shown as Button 6)")
        suite.expect(LogitechControl.decode(LogitechControl.defaultStorage) == [.gesture, .hapticPanel],
                     "mode-shift stays native by default so the wheel keeps toggling ratchet")
        suite.expect(LogitechControl.decode(["00C3", "nonsense", "FFFF"]) == [.gesture],
                     "unknown stored controls are ignored")

        suite.expect(LogitechControlSupport.transitions(from: [], to: [0x00C3])
                        == [LogitechButtonTransition(button: 5, isDown: true)]
                        && LogitechControlSupport.transitions(from: [0x00C3], to: [])
                        == [LogitechButtonTransition(button: 5, isDown: false)],
                     "press and release become one down and one up")
        suite.expect(LogitechControlSupport.transitions(from: [0x00C3], to: [0x00C4])
                        == [LogitechButtonTransition(button: 5, isDown: false), LogitechButtonTransition(button: 6, isDown: true)],
                     "releases come before presses")
        suite.expect(LogitechControlSupport.dragButton(held: [0x01A0, 0x00C3]) == 5
                        && LogitechControlSupport.dragButton(held: []) == nil
                        && LogitechControlSupport.dragButton(held: [0x0052]) == nil,
                     "a drag belongs to the lowest held diverted button")
        suite.expect(HIDPPParse.rawXY(HIDPPFrame(deviceIndex: 2, featureIndex: 0x0D, function: 1, softwareID: 0,
                                                 parameters: [0x80, 0x00, 0x7F, 0xFF]))! == (-32768, 32767),
                     "raw XY deltas are signed big-endian")
        suite.expect(LogitechControlSupport.transitions(from: [], to: [0x0052]).isEmpty,
                     "controls without a mapping produce nothing")
        suite.expect(LogitechControlSupport.releaseAll([0x00C3, 0x01A0]).count == 2
                        && LogitechControlSupport.releaseAll([0x00C3, 0x01A0]).allSatisfy { !$0.isDown },
                     "a disconnect releases every held control")

        let infos = [HIDPPControlInfo(cid: 0x00C3, task: 0x9C, flags: 0x31, additionalFlags: 5),
                     HIDPPControlInfo(cid: 0x00C4, task: 0x9D, flags: 0x01, additionalFlags: 0)]
        suite.expect(LogitechControlSupport.controlsToDivert(available: infos, enabled: [.gesture, .modeShift, .hapticPanel])
                        == [.gesture],
                     "only controls the mouse has and lets host software divert are diverted")

        var limiter = RedivertLimiter()
        let allowed = (0..<4).map { limiter.allow(at: TimeInterval($0) * 3) }
        suite.expect(allowed == [true, true, true, false] && limiter.allow(at: 10.5),
                     "re-diverting stops after three foreign changes in ten seconds, then recovers")

        suite.expect(LogitechControlSupport.accessState(forOpenResult: 0) == .ok
                        && LogitechControlSupport.accessState(forOpenResult: Int32(bitPattern: 0xE00002E2)) == .notPermitted
                        && LogitechControlSupport.accessState(forOpenResult: Int32(bitPattern: 0xE00002C5)) == .seizedByOtherApp
                        && LogitechControlSupport.accessState(forOpenResult: Int32(bitPattern: 0xE00002BC)) == .failed,
                     "open failures map to a state the settings card can explain")
        suite.expect(LogitechControlSupport.conflictingAppName(runningBundleIDs: ["com.apple.finder", "com.naotanhaocan.BetterMouse"])
                        == "BetterMouse"
                        && LogitechControlSupport.conflictingAppName(runningBundleIDs: ["com.apple.finder"]) == nil,
                     "a running BetterMouse is named as the conflict")
    }

    // MARK: Session

    private static func session(_ suite: TestSuite) {
        let defaults = LogitechSessionSettings(divertedControls: [.gesture, .hapticPanel], dpi: nil, smartShift: nil)

        do {
            let mouse = SimulatedMXMaster4()
            let session = mouse.makeSession(settings: defaults)
            session.start()
            mouse.deliverAll(to: session)
            suite.expect(session.state == .ready && session.name == "MX Master 4"
                            && session.battery == HIDPPBattery(percent: 100, level: .full, charging: false),
                         "probing a Bolt MX Master 4 ends ready with its name and battery")
            suite.expect(session.featureIndices[.reprogControlsV4] == 0x0D && session.featureIndices[.wirelessStatus] == 0x04,
                         "feature indices come from the device, not constants")
            suite.expect(mouse.diverted == [0x00C3, 0x01A0], "the gesture button and haptic panel are diverted, mode-shift is not")
            suite.expect(mouse.thumbwheelDiverted == false,
                         "a thumbwheel BetterMouse left diverted is handed back to native scrolling")
            suite.expect(!mouse.sent.contains { $0.count > 6 && $0[2] == 0x0D && $0[3] >> 4 == 3 && $0[6] & 0x04 != 0 },
                         "no request ever sets persistent diversion")

            var posted: [LogitechButtonTransition] = []
            session.onTransitions = { posted += $0 }
            session.handle(report: mouse.notification(feature: 0x0D, [0x00, 0xC3]))
            session.handle(report: mouse.notification(feature: 0x0D, []))
            suite.expect(posted == [LogitechButtonTransition(button: 5, isDown: true), LogitechButtonTransition(button: 5, isDown: false)],
                         "gesture button events become button 5 down and up")
            posted = []
            session.handle(report: mouse.notification(feature: 0x0D, [0x00, 0xC4]))
            suite.expect(posted.isEmpty, "events for controls this app did not divert are ignored")

            session.handle(report: mouse.notification(feature: 0x09, [0x27, 0x04, 0x01]))
            suite.expect(session.battery?.percent == 39 && session.battery?.charging == true,
                         "an unsolicited battery event updates the reading")

            // The mouse slept: firmware forgot every diversion and broadcast it.
            mouse.diverted = []
            session.handle(report: mouse.notification(feature: 0x04, [0x01, 0x01, 0x00]))
            mouse.advance(by: 0.1)
            suite.expect(mouse.diverted.isEmpty, "re-arming waits for the link to settle")
            mouse.advance(by: 0.2)
            mouse.deliverAll(to: session)
            suite.expect(session.state == .ready && mouse.diverted == [0x00C3, 0x01A0],
                         "a wireless-status broadcast re-arms both diversions")

            session.handle(report: mouse.notification(feature: 0x0D, [0x01, 0xA0]))
            posted = []
            session.release()
            suite.expect(mouse.diverted.isEmpty, "release hands every diverted control back")
            suite.expect(posted == [LogitechButtonTransition(button: 7, isDown: false)],
                         "release lifts a button that was still held")
        }

        do {
            let mouse = SimulatedMXMaster4()
            let session = mouse.makeSession(settings: defaults)
            session.start()
            mouse.deliverAll(to: session)
            suite.expect(mouse.lastReportingFlags(for: 0x00C3) == 0x33,
                         "the gesture button is diverted with raw XY so a held drag reaches the app")
            var motion: [(Int64, Int, Int)] = []
            session.onMotion = { motion.append(($0, $1, $2)) }
            session.handle(report: mouse.notification(feature: 0x0D, [0xFF, 0xFB, 0x00, 0x03], function: 1))
            suite.expect(motion.isEmpty, "movement with nothing held is not a drag")
            session.handle(report: mouse.notification(feature: 0x0D, [0x00, 0xC3]))
            session.handle(report: mouse.notification(feature: 0x0D, [0xFF, 0xFB, 0x00, 0x03], function: 1))
            suite.expect(motion.count == 1 && motion[0] == (5, -5, 3),
                         "raw movement while the gesture button is held becomes a button 5 drag")
            session.release()
            suite.expect(mouse.lastReportingFlags(for: 0x00C3) == 0x22,
                         "release hands back both the button and its movement")
        }

        do {
            let mouse = SimulatedMXMaster4()
            mouse.thumbwheelDiverted = false
            var settings = defaults
            settings.thumbwheelInverted = true
            let session = mouse.makeSession(settings: settings)
            session.start()
            mouse.deliverAll(to: session)
            suite.expect(mouse.thumbwheelInverted && !mouse.thumbwheelDiverted,
                         "the thumb wheel can be reversed while it keeps scrolling natively")
            settings.thumbwheelInverted = false
            session.update(settings: settings)
            mouse.deliverAll(to: session)
            suite.expect(!mouse.thumbwheelInverted, "turning reverse off restores the direction")

            let untouched = SimulatedMXMaster4()
            untouched.thumbwheelDiverted = false
            let quiet = untouched.makeSession(settings: defaults)
            quiet.start()
            untouched.deliverAll(to: quiet)
            suite.expect(!untouched.sent.contains { $0[2] == 0x13 && $0[3] >> 4 == 2 },
                         "a thumb wheel already in the wanted state is not written")
        }

        do {
            let mouse = SimulatedMXMaster4()
            mouse.diverted = [0x00C4, 0x0053]
            let session = mouse.makeSession(settings: defaults)
            session.start()
            mouse.deliverAll(to: session)
            suite.expect(mouse.diverted == [0x00C3, 0x01A0],
                         "controls a previous driver left diverted are handed back unless wanted")
        }

        do {
            let mouse = SimulatedMXMaster4()
            let session = mouse.makeSession(settings: LogitechSessionSettings(
                divertedControls: [.gesture], dpi: 1_234,
                smartShift: .init(ratchet: true, autoDisengage: 11, torque: 100)))
            session.start()
            mouse.deliverAll(to: session)
            suite.expect(mouse.dpi == 1_250 && session.currentDPI == 1_250,
                         "a DPI preference snaps to the nearest value the sensor supports")
            suite.expect(mouse.smartShift == [0x02, 11, 100], "SmartShift preferences reach the mouse")

            session.update(settings: LogitechSessionSettings(divertedControls: [.gesture, .modeShift], dpi: 1_234,
                                                             smartShift: .init(ratchet: true, autoDisengage: 11, torque: 100)))
            mouse.deliverAll(to: session)
            suite.expect(mouse.diverted == [0x00C3, 0x00C4], "ticking a control diverts it without a new probe")
            let before = mouse.sent.count
            session.update(settings: session.settings)
            suite.expect(mouse.sent.count == before, "unchanged preferences send nothing")
        }

        do {
            let mouse = SimulatedMXMaster4()
            let session = mouse.makeSession(settings: defaults)
            session.start()
            mouse.deliverAll(to: session)
            for _ in 0..<4 {
                session.handle(report: mouse.foreignReporting(cid: 0x00C3))
                mouse.deliverAll(to: session)
                mouse.advance(by: 1)
            }
            suite.expect(session.state == .conflict && session.divertedControls.isEmpty,
                         "after three take-backs in ten seconds the session steps aside as a conflict")
        }

        do {
            let mouse = SimulatedMXMaster4()
            mouse.asleep = true
            let session = mouse.makeSession(settings: defaults)
            session.start()
            mouse.advance(by: 1.1)
            suite.expect(session.state == .probing && mouse.sent.count == 2, "an unanswered request is retried once")
            mouse.advance(by: 1.1)
            suite.expect(session.state == .disconnected, "a second timeout marks the mouse disconnected")
        }

        do {
            let mouse = SimulatedMXMaster4()
            let session = mouse.makeSession(settings: defaults)
            session.start()
            mouse.deliverAll(to: session)
            var posted: [LogitechButtonTransition] = []
            session.onTransitions = { posted += $0 }
            session.handle(report: mouse.notification(feature: 0x0D, [0x00, 0xC3]))
            session.handle(report: mouse.notification(feature: 0x0D, [0x00, 0xC3], device: 0x03))
            session.deviceRemoved()
            suite.expect(posted == [LogitechButtonTransition(button: 5, isDown: true), LogitechButtonTransition(button: 5, isDown: false)]
                            && session.state == .disconnected,
                         "reports for another slot are ignored, and removal releases the held button")
        }

        do {
            let mouse = SimulatedMXMaster4()
            mouse.hasReprogControls = false
            let session = mouse.makeSession(settings: defaults)
            session.start()
            mouse.deliverAll(to: session)
            suite.expect(session.state == .unsupported && session.battery?.percent == 100,
                         "a mouse without reprogrammable controls is unsupported but still reports battery")
        }
    }
}

/// Answers HID++ requests like the MX Master 4 captured on slot 2 of a Bolt
/// receiver. Replies are queued and delivered when the test asks, so the
/// session never re-enters itself.
private final class SimulatedMXMaster4: HIDPPTransporting {
    let longOnly = false
    var sent: [[UInt8]] = []
    var replies: [[UInt8]] = []
    var asleep = false
    var hasReprogControls = true
    var diverted: Set<UInt16> = []
    var thumbwheelDiverted = true
    var thumbwheelInverted = false
    var dpi = 1_000
    var smartShift: [UInt8] = [0x02, 0x0F, 0x64]
    private var clock: TimeInterval = 0
    private var timers: [(at: TimeInterval, block: () -> Void)] = []

    private var featureTable: [UInt16: UInt8] {
        var table: [UInt16: UInt8] = [0x0001: 0x01, 0x0005: 0x03, 0x1D4B: 0x04, 0x1004: 0x09,
                                      0x2111: 0x11, 0x2121: 0x12, 0x2150: 0x13, 0x2201: 0x14]
        if hasReprogControls { table[0x1B04] = 0x0D }
        return table
    }

    private let controls: [[UInt8]] = [
        [0x00, 0x50, 0x00, 0x38, 0x01, 0x00, 0x01, 0x00, 0x04],
        [0x00, 0x51, 0x00, 0x39, 0x01, 0x00, 0x01, 0x00, 0x04],
        [0x00, 0x52, 0x00, 0x3A, 0x31, 0x00, 0x02, 0x03, 0x05],
        [0x00, 0x53, 0x00, 0x3C, 0x31, 0x00, 0x02, 0x03, 0x05],
        [0x00, 0x56, 0x00, 0x3E, 0x31, 0x00, 0x02, 0x03, 0x05],
        [0x00, 0xC3, 0x00, 0x9C, 0x31, 0x00, 0x02, 0x03, 0x05],
        [0x00, 0xC4, 0x00, 0x9D, 0x31, 0x00, 0x02, 0x03, 0x05],
        [0x01, 0xA0, 0x01, 0x09, 0x31, 0x00, 0x02, 0x03, 0x05],
        [0x00, 0xD7, 0x00, 0xB4, 0xA0, 0x00, 0x03, 0x00, 0x03],
    ]

    func makeSession(settings: LogitechSessionSettings) -> LogitechDeviceSession {
        LogitechDeviceSession(transport: self, deviceIndex: 0x02, acceptsDirectAliases: false, settings: settings,
                              now: { [unowned self] in self.clock },
                              schedule: { [unowned self] delay, block in self.timers.append((self.clock + delay, block)) })
    }

    func advance(by seconds: TimeInterval) {
        clock += seconds
        while let next = timers.enumerated().filter({ $0.element.at <= clock }).min(by: { $0.element.at < $1.element.at }) {
            timers.remove(at: next.offset)
            next.element.block()
        }
    }

    func deliverAll(to session: LogitechDeviceSession) {
        var guardCount = 0
        while !replies.isEmpty, guardCount < 1_000 {
            session.handle(report: replies.removeFirst())
            guardCount += 1
        }
    }

    func notification(feature: UInt8, _ params: [UInt8], device: UInt8 = 0x02, function: UInt8 = 0) -> [UInt8] {
        long(device: device, feature: feature, functionSwid: function << 4, params)
    }

    /// The flags byte of the last setCidReporting sent for `cid`.
    func lastReportingFlags(for cid: UInt16) -> UInt8? {
        sent.last { $0.count > 6 && $0[2] == 0x0D && $0[3] >> 4 == 3 && UInt16($0[4]) << 8 | UInt16($0[5]) == cid }?[6]
    }

    func foreignReporting(cid: UInt16) -> [UInt8] {
        diverted.remove(cid)
        return long(device: 0x02, feature: 0x0D, functionSwid: 0x31, [UInt8(cid >> 8), UInt8(cid & 0xFF), 0x02])
    }

    private func long(device: UInt8, feature: UInt8, functionSwid: UInt8, _ params: [UInt8]) -> [UInt8] {
        let bytes = [0x11, device, feature, functionSwid] + params.prefix(16)
        return bytes + Array(repeating: 0, count: 20 - bytes.count)
    }

    func send(_ bytes: [UInt8]) -> Bool {
        sent.append(bytes)
        guard !asleep, let request = HIDPPFrame(report: bytes) else { return true }
        let p = request.parameters
        let fnSwid = request.function << 4 | request.softwareID
        func reply(_ params: [UInt8]) { replies.append(long(device: 0x02, feature: request.featureIndex, functionSwid: fnSwid, params)) }
        func refuse() { replies.append(long(device: 0x02, feature: 0xFF, functionSwid: request.featureIndex, [fnSwid, 0x02])) }

        switch (request.featureIndex, request.function) {
        case (0x00, 0): reply(featureTable[UInt16(p[0]) << 8 | UInt16(p[1])].map { [$0, 0x00, 0x01] } ?? [0, 0, 0])
        case (0x00, 1): reply([0x04, 0x05, p[2]])
        case (0x03, 0): reply([11])
        case (0x03, 1): reply(Array(Array("MX Master 4".utf8).dropFirst(Int(p[0]))))
        case (0x09, 1): reply([0x64, 0x08, 0x00])
        case (0x0D, 0) where hasReprogControls: reply([UInt8(controls.count)])
        case (0x0D, 1) where hasReprogControls: Int(p[0]) < controls.count ? reply(controls[Int(p[0])]) : refuse()
        case (0x0D, 2) where hasReprogControls:
            let cid = UInt16(p[0]) << 8 | UInt16(p[1])
            reply([p[0], p[1], diverted.contains(cid) ? 0x01 : 0x00])
        case (0x0D, 3) where hasReprogControls:
            let cid = UInt16(p[0]) << 8 | UInt16(p[1])
            if p[2] & 0x02 != 0 { if p[2] & 0x01 != 0 { diverted.insert(cid) } else { diverted.remove(cid) } }
            reply(Array(p.prefix(5)))
        case (0x11, 0): reply([0x01, 0x0A, 0x4B, 0x0E])
        case (0x11, 1): reply(smartShift)
        case (0x11, 2): smartShift = Array(p.prefix(3)); reply(Array(p.prefix(3)))
        case (0x12, 1): reply([0x00, 0x00])
        case (0x13, 1): reply([thumbwheelDiverted ? 0x01 : 0x00, thumbwheelInverted ? 0x01 : 0x00, 0x00])
        case (0x13, 2):
            thumbwheelDiverted = p[0] & 0x01 != 0
            thumbwheelInverted = p[1] & 0x01 != 0
            reply(Array(p.prefix(3)))
        case (0x14, 1): reply([0x00, 0x00, 0xC8, 0xE0, 0x32, 0x1F, 0x40, 0x00, 0x00])
        case (0x14, 2): reply([0x00, UInt8(dpi >> 8), UInt8(dpi & 0xFF), 0x03, 0xE8])
        case (0x14, 3): dpi = Int(p[1]) << 8 | Int(p[2]); reply(Array(p.prefix(3)))
        default: refuse()
        }
        return true
    }
}
