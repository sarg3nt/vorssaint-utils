// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Logitech HID++ framing, parsing, the per-device session and the feature's
/// wiring (issues #4451, #2510). The simulated mouse answers with the bytes an
/// MX Master 4 (HID++ 4.5) sent on slot 2 of a Bolt receiver: feature table,
/// control list, battery, DPI list, SmartShift and thumb wheel status, and the
/// Bolt arrival notice are captures. Error replies, the HID++ 1.0 refusal and
/// the longer device name follow the documented layout instead.
enum LogitechHIDPPTests {
    static func run(_ suite: TestSuite) {
        framing(suite)
        parsing(suite)
        controls(suite)
        sessionProbe(suite)
        sessionLifecycle(suite)
        sessionRobustness(suite)
        sessionSettings(suite)
        integration(suite)
    }

    // MARK: - Framing

    private static func framing(_ suite: TestSuite) {
        let battery = HIDPPFrame(deviceIndex: 0x02, featureIndex: 0x09, function: 1, softwareID: 0xB)
        suite.expect(battery.encoded(longOnly: false) == [0x10, 0x02, 0x09, 0x1B, 0, 0, 0],
                     "a parameterless request fits a short report")
        let ble = battery.encoded(longOnly: true)
        suite.expect(ble.count == 20 && ble[0] == 0x11 && Array(ble[1...3]) == [0x02, 0x09, 0x1B],
                     "a long-only Bluetooth interface promotes short requests to long")
        let divert = HIDPPFrame(deviceIndex: 0x02, featureIndex: 0x0D, function: 3, softwareID: 0xB,
                                parameters: [0x00, 0xC3, 0x23, 0x00, 0x00]).encoded(longOnly: false)
        suite.expect(divert.count == 20 && divert[0] == 0x11, "more than three parameters need a long report")
        let overlong = HIDPPFrame(deviceIndex: 2, featureIndex: 1, function: 0, softwareID: 8,
                                  parameters: Array(repeating: 7, count: 30)).encoded(longOnly: false)
        suite.expect(overlong.count == 20, "parameters past a long report's sixteen are cut, never overflow")

        let reply = HIDPPFrame(report: [0x11, 0x02, 0x09, 0x1B, 0x64, 0x08, 0x00] + Array(repeating: 0, count: 13))
        suite.expect(reply?.deviceIndex == 0x02 && reply?.featureIndex == 0x09 && reply?.function == 1
                        && reply?.softwareID == 0xB && reply?.parameters.count == 16,
                     "a long reply decodes device, feature, function, software ID and parameters")
        suite.expect(HIDPPFrame(report: [0x10, 2, 9, 0x1B, 1, 2, 3, 4, 5])?.parameters == [1, 2, 3],
                     "a short report longer than declared keeps only its three parameters")
        suite.expect(HIDPPFrame(report: []) == nil, "an empty report is rejected")
        suite.expect(HIDPPFrame(report: [0x10, 0x02, 0x09]) == nil, "a truncated short report is rejected")
        suite.expect(HIDPPFrame(report: [0x11, 0x02, 0x09, 0x1B, 0x64, 0x08, 0x00]) == nil,
                     "a truncated long report is rejected")
        suite.expect(HIDPPFrame(report: [0x12] + Array(repeating: 0, count: 63)) == nil,
                     "the very long report is not HID++ this app speaks")

        let error = HIDPPFrame(report: [0x11, 0x02, 0xFF, 0x0D, 0x3B, 0x05] + Array(repeating: 0, count: 14))!
        suite.expect(HIDPPError.parse(error) == HIDPPError(featureIndex: 0x0D, function: 3, softwareID: 0xB,
                                                           code: 5, isLegacy: false),
                     "a 2.0 error names the refused feature, function and software ID")
        let unreachable = HIDPPFrame(report: [0x10, 0x02, 0x8F, 0x00, 0x1B, 0x09, 0x00])!
        suite.expect(HIDPPError.parse(unreachable)?.isLegacy == true && HIDPPError.parse(unreachable)?.code == 9,
                     "a receiver's 1.0 error for an unreachable mouse is recognised as legacy")

        suite.expect(HIDPPRequest.receiverEnableNotifications() == [0x10, 0xFF, 0x80, 0x00, 0x00, 0x09, 0x00],
                     "enabling receiver notifications matches the write the Bolt receiver accepted")
        suite.expect(HIDPPRequest.receiverAnnounceDevices() == [0x10, 0xFF, 0x80, 0x02, 0x02, 0x00, 0x00],
                     "asking for device announcements matches the write the Bolt receiver accepted")
    }

    // MARK: - Parsing

    private static func parsing(_ suite: TestSuite) {
        func frame(_ feature: UInt8, _ function: UInt8, _ params: [UInt8], swid: UInt8 = 0xB) -> HIDPPFrame {
            HIDPPFrame(deviceIndex: 2, featureIndex: feature, function: function, softwareID: swid, parameters: params)
        }

        suite.expect(HIDPPParse.unifiedBattery(frame(0x09, 1, [0x64, 0x08, 0x00])) == HIDPPBattery(percent: 100, charging: false),
                     "the captured MX Master 4 battery reads 100% and not charging")
        suite.expect([1, 2, 4].allSatisfy { HIDPPParse.unifiedBattery(frame(0x09, 1, [40, 4, $0]))?.charging == true },
                     "charging, almost full and slow charging all count as charging")
        suite.expect(HIDPPParse.unifiedBattery(frame(0x09, 1, [100, 8, 3]))?.charging == false,
                     "a completed charge is not charging")
        suite.expect(HIDPPParse.unifiedBattery(frame(0x09, 1, [0, 1, 0]))?.percent == 0, "an empty battery is still a reading")
        suite.expect(HIDPPParse.unifiedBattery(frame(0x09, 1, [0xC8, 0x08, 0x00])) == nil,
                     "an impossible percentage is not a battery reading")
        suite.expect(HIDPPParse.unifiedBattery(frame(0x09, 1, [0x64])) == nil, "a short battery reply is rejected")

        suite.expect(HIDPPParse.rootFeatureIndex(frame(0, 0, [0x0D, 0x00, 0x06])) == 0x0D
                        && HIDPPParse.rootFeatureIndex(frame(0, 0, [0x00, 0x00, 0x00])) == nil,
                     "root getFeature reports the index, with 0 meaning absent")

        suite.expect(HIDPPParse.controlInfo(frame(0x0D, 1, [0x00, 0xC3, 0x00, 0x9C, 0x31, 0x00, 0x02, 0x03, 0x05]))
                        == HIDPPControlInfo(cid: 0x00C3, flags: 0x31)
                        && HIDPPControlInfo(cid: 0x00C3, flags: 0x31).isDivertable,
                     "the captured gesture button is divertable")
        suite.expect(HIDPPParse.controlInfo(frame(0x0D, 1, [0x00, 0x50, 0x00, 0x38, 0x01, 0x00, 0x01, 0x00, 0x04]))?.isDivertable == false,
                     "the captured left click is never divertable")

        suite.expect(HIDPPParse.divertedButtons(frame(0x0D, 0, [0x00, 0xC3, 0x01, 0xA0, 0, 0, 0, 0], swid: 0)) == [0x00C3, 0x01A0],
                     "diverted-button events list every held control")
        suite.expect(HIDPPParse.divertedButtons(frame(0x0D, 0, Array(repeating: 0, count: 16), swid: 0)).isEmpty,
                     "an all-zero diverted-button event releases everything")
        suite.expect(HIDPPParse.divertedButtons(frame(0x0D, 0, [0x00], swid: 0)).isEmpty
                        && HIDPPParse.divertedButtons(frame(0x0D, 0, [], swid: 0)).isEmpty,
                     "a too-short diverted-button event reads as nothing held")

        suite.expect(HIDPPRequest.setReporting(index: 0x0D, cid: 0x00C3, divert: true).parameters == [0x00, 0xC3, 0x23, 0, 0],
                     "diverting writes 0x23: divert on, raw XY off, never persistent")
        suite.expect(HIDPPRequest.setReporting(index: 0x0D, cid: 0x00C3, divert: false).parameters == [0x00, 0xC3, 0x22, 0, 0],
                     "releasing writes 0x22: divert off, raw XY off, never persistent")

        let dpi = HIDPPParse.dpiRange(frame(0x14, 1, [0x00, 0x00, 0xC8, 0xE0, 0x32, 0x1F, 0x40, 0x00, 0x00]))
        suite.expect(dpi?.minimum == 200 && dpi?.maximum == 8000 && dpi?.values.count == 157,
                     "the captured MX Master 4 DPI list expands to 200…8000 in steps of 50")
        suite.expect(dpi?.nearest(to: 1010) == 1000 && dpi?.nearest(to: 99_999) == 8000,
                     "a DPI preference snaps to the nearest supported value")
        suite.expect(HIDPPDPIRange(values: [400, 800]).nearest(to: 600) == 400, "a DPI tie snaps to the lower value")
        suite.expect(HIDPPParse.dpiRange(frame(0x14, 1, [0x00, 0x01, 0x90, 0x03, 0x20, 0x06, 0x40]))?.values == [400, 800, 1600],
                     "a discrete DPI list stays as listed")
        suite.expect(HIDPPParse.dpiRange(frame(0x14, 1, [0x00, 0x00, 0x64, 0xE1, 0x2C, 0x03, 0xE8]))?.values.last == 1000,
                     "a step that does not divide the range still ends on its upper bound")
        suite.expect(HIDPPParse.dpiRange(frame(0x14, 1, [0x00, 0xE0, 0x32, 0x1F, 0x40])) == nil,
                     "a step marker without a lower bound is rejected")
        suite.expect(HIDPPParse.dpiRange(frame(0x14, 1, [0x00, 0x03, 0xE8, 0xE0, 0x32, 0x00, 0xC8])) == nil,
                     "a range whose top is below its bottom is rejected")
        suite.expect(HIDPPParse.dpiRange(frame(0x14, 1, [0x00, 0x00, 0xC8, 0xE0, 0x00, 0x1F, 0x40])) == nil,
                     "a zero step is rejected rather than looping")
        suite.expect(HIDPPParse.currentDPI(frame(0x14, 2, [0x00, 0x03, 0xE8, 0x03, 0xE8])) == 1000,
                     "the captured current DPI reads 1000")
        suite.expect(HIDPPRequest.setDPI(index: 0x14, dpi: -5).parameters == [0, 0, 0], "a negative DPI clamps instead of trapping")

        suite.expect(HIDPPParse.smartShift(frame(0x11, 1, [0x02, 0x0F, 0x64])) == HIDPPSmartShift(ratchet: true, autoDisengage: 15, torque: 100),
                     "the captured SmartShift status reads ratchet, 15 and 100")
        suite.expect(HIDPPParse.smartShiftTunableTorque(frame(0x11, 0, [0x01, 0x0A, 0x4B, 0x0E])) == true,
                     "the captured SmartShift capabilities allow tuning the force")
        suite.expect(HIDPPRequest.setSmartShift(index: 0x11, HIDPPSmartShift(ratchet: false, autoDisengage: 11, torque: 100)).parameters
                        == [0x01, 0x0B, 0x64],
                     "SmartShift writes mode, auto-disengage and torque")

        suite.expect(HIDPPParse.thumbwheelStatus(frame(0x13, 1, [0x01, 0x00]))! == (true, false),
                     "a thumb wheel left diverted by another driver is detected")

        let bolt = HIDPPParse.receiverConnection([0x10, 0x02, 0x41, 0x10, 0x02, 0x42, 0xB0])
        suite.expect(bolt?.slot == 2 && bolt?.online == true && bolt?.kind == 2,
                     "the captured Bolt arrival notice reads slot 2, online, a mouse")
        suite.expect(HIDPPParse.receiverConnection([0x10, 0x02, 0x41, 0x10, 0x42, 0x42, 0xB0])?.online == false,
                     "the offline bit is recognised")
        suite.expect(HIDPPParse.receiverConnection([0x10, 0x07, 0x41, 0x10, 0x02, 0x42, 0xB0]) == nil,
                     "a slot a Bolt receiver cannot have is rejected")
    }

    // MARK: - Controls and policies

    private static func controls(_ suite: TestSuite) {
        suite.expect(LogitechControl.allCases.allSatisfy {
            MouseButtonShortcutSupport.buttonRange.contains($0.buttonNumber)
                && $0.buttonNumber != MouseButtonShortcutSupport.backButtonNumber
                && $0.buttonNumber != MouseButtonShortcutSupport.forwardButtonNumber
        } && Set(LogitechControl.allCases.map(\.buttonNumber)).count == LogitechControl.allCases.count,
                     "every diverted control gets its own bindable button, clear of Back and Forward")
        suite.expect(LogitechControl.decode(["00C3", "nonsense", "FFFF"]) == [.gesture], "unknown stored controls are ignored")

        suite.expect(LogitechControlSupport.transitions(from: [], to: [0x00C3]) == [LogitechButtonTransition(button: 5, isDown: true)],
                     "a press becomes one down")
        suite.expect(LogitechControlSupport.transitions(from: [0x00C3], to: [0x00C4])
                        == [LogitechButtonTransition(button: 5, isDown: false), LogitechButtonTransition(button: 6, isDown: true)],
                     "releases come before presses")
        suite.expect(LogitechControlSupport.transitions(from: [], to: [0x0052]).isEmpty, "controls without a mapping produce nothing")
        suite.expect(LogitechControlSupport.releaseAll([0x00C3, 0x01A0]).map(\.isDown) == [false, false],
                     "a disconnect releases every held control")

        let infos = [HIDPPControlInfo(cid: 0x00C3, flags: 0x31), HIDPPControlInfo(cid: 0x00C4, flags: 0x01)]
        suite.expect(LogitechControlSupport.controlsToDivert(available: infos, enabled: [.gesture, .modeShift, .hapticPanel]) == [.gesture],
                     "only controls the mouse has and lets host software divert are diverted")

        var limiter = RedivertLimiter()
        suite.expect((0..<4).map { limiter.allow(at: TimeInterval($0) * 3) } == [true, true, true, false],
                     "re-diverting stops after three foreign changes in ten seconds")
        suite.expect(limiter.allow(at: 10), "a take-back exactly ten seconds old no longer counts")

        suite.expect(LogitechControlSupport.accessState(forOpenResult: 0) == .ok
                        && LogitechControlSupport.accessState(forOpenResult: Int32(bitPattern: 0xE00002E2)) == .notPermitted
                        && LogitechControlSupport.accessState(forOpenResult: Int32(bitPattern: 0xE00002C5)) == .seizedByOtherApp
                        && LogitechControlSupport.accessState(forOpenResult: Int32(bitPattern: 0xE00002BC)) == .failed,
                     "open failures map to a state the settings card can explain")
        suite.expect(LogitechControlSupport.cardAccessState(openDevices: 1, failures: [.seizedByOtherApp]) == .ok,
                     "one mouse that cannot be opened does not lock the card while another works")
        suite.expect(LogitechControlSupport.cardAccessState(openDevices: 0, failures: [.failed, .notPermitted]) == .notPermitted,
                     "with nothing open, the most actionable refusal is shown")
        suite.expect(LogitechControlSupport.cardAccessState(openDevices: 0, failures: []) == .ok,
                     "no device at all is not an access problem")

        suite.expect(LogitechControlSupport.conflictingAppName(runningBundleIDs: ["com.apple.finder", "com.naotanhaocan.BetterMouse"])
                        == "BetterMouse",
                     "a running BetterMouse is named as the conflict")
        suite.expect(LogitechControlSupport.conflictingAppName(runningBundleIDs: ["com.apple.finder"]) == nil,
                     "ordinary apps are no conflict")

        suite.expect(LogitechControlSupport.receiverAction(online: true, kind: 2, hasSession: false) == .create,
                     "a new mouse on the receiver is probed")
        suite.expect(LogitechControlSupport.receiverAction(online: true, kind: 1, hasSession: false) == .ignore,
                     "a keyboard on the same receiver is left alone")
        suite.expect(LogitechControlSupport.receiverAction(online: true, kind: 2, hasSession: true) == .rearm,
                     "a known mouse coming back is re-armed")
        suite.expect(LogitechControlSupport.receiverAction(online: false, kind: 2, hasSession: true) == .remove,
                     "a known mouse going away is removed")
        suite.expect(LogitechControlSupport.receiverAction(online: false, kind: 2, hasSession: false) == .ignore,
                     "an unknown slot going away needs nothing")

        let delays = (-1..<8).map(LogitechControlSupport.probeRetryDelay(attempt:))
        suite.expect(delays.first! >= 1 && zip(delays, delays.dropFirst()).allSatisfy { $0 <= $1 } && delays.last == 30,
                     "a stalled Bluetooth mouse is re-probed quickly at first, never faster later, then every 30 seconds")

        suite.expect(LogitechControlSupport.clamped(0, to: LogitechControlSupport.autoDisengageRange) == 1
                        && LogitechControlSupport.clamped(51, to: LogitechControlSupport.autoDisengageRange) == 50
                        && LogitechControlSupport.clamped(-5, to: LogitechControlSupport.torqueRange) == 1
                        && LogitechControlSupport.clamped(101, to: LogitechControlSupport.torqueRange) == 100,
                     "written values never become 0, which the mouse reads as unchanged")

        let stored: [String: Any] = [
            DefaultsKey.logitechMouseControls: ["00C3", "01A0"], DefaultsKey.logitechMouseDPIEnabled: true,
            DefaultsKey.logitechMouseDPI: 1_600, DefaultsKey.logitechMouseWheelEnabled: false,
            DefaultsKey.logitechMouseThumbwheelInverted: true,
        ]
        func settings(trusted: Bool) -> LogitechSessionSettings {
            LogitechControlSupport.settings(accessibilityTrusted: trusted,
                                            stringsFor: { stored[$0] as? [String] },
                                            boolFor: { stored[$0] as? Bool ?? false },
                                            intFor: { stored[$0] as? Int ?? 0 })
        }
        suite.expect(settings(trusted: true).divertedControls == [.gesture, .hapticPanel],
                     "stored controls are diverted when Accessibility is granted")
        suite.expect(settings(trusted: false).divertedControls.isEmpty,
                     "without Accessibility nothing is diverted, so no control goes dead")
        suite.expect(settings(trusted: true).dpi == 1_600 && settings(trusted: true).smartShift == nil
                        && settings(trusted: true).reverseThumbwheel,
                     "only switched-on settings reach the mouse")

        var held = LogitechHeldButtons()
        held.apply(LogitechButtonTransition(button: 7, isDown: true))
        held.apply(LogitechButtonTransition(button: 5, isDown: true))
        suite.expect(held.dragButton == 5, "a drag belongs to the lowest held button")
        held.apply(LogitechButtonTransition(button: 5, isDown: true))
        held.apply(LogitechButtonTransition(button: 5, isDown: false))
        suite.expect(held.dragButton == 5, "two mice holding one button keep it down until both let go")
        held.apply(LogitechButtonTransition(button: 5, isDown: false))
        held.apply(LogitechButtonTransition(button: 7, isDown: false))
        suite.expect(held.isEmpty, "every button released leaves nothing held")
    }

    // MARK: - Session: probe

    private static let gestureAndPanel = LogitechSessionSettings(divertedControls: [.gesture, .hapticPanel], dpi: nil, smartShift: nil)

    private static func sessionProbe(_ suite: TestSuite) {
        let mouse = SimulatedMXMaster4()
        let session = mouse.makeSession(settings: gestureAndPanel)
        session.start()
        mouse.deliverAll(to: session)
        suite.expect(session.state == .ready, "probing a Bolt MX Master 4 ends ready")
        suite.expect(session.name == "MX Master 4", "the probe reads the mouse's name")
        suite.expect(session.battery == HIDPPBattery(percent: 100, charging: false), "the probe reads the battery")
        suite.expect(mouse.diverted == [0x00C3, 0x01A0], "the chosen controls are diverted and mode-shift is not")
        suite.expect(mouse.lastReportingFlags(for: 0x00C3) == 0x23, "the pointer keeps moving while a diverted button is held")
        suite.expect(!mouse.thumbwheelDiverted, "a thumb wheel BetterMouse left diverted scrolls natively again")
        suite.expect(!mouse.sent.contains { $0.count > 6 && $0[2] == 0x0D && $0[3] >> 4 == 3 && $0[6] & 0x04 != 0 },
                     "no request ever sets persistent diversion")
        suite.expect(mouse.sent.allSatisfy { LogitechDeviceSession.softwareIDs.contains($0[3] & 0x0F) },
                     "every request carries a software ID from this app's range")

        let stale = SimulatedMXMaster4()
        stale.diverted = [0x00C4, 0x0053, 0x00C3]
        stale.hiResMode = 0x01
        let reclaimer = stale.makeSession(settings: gestureAndPanel)
        reclaimer.start()
        stale.deliverAll(to: reclaimer)
        suite.expect(stale.diverted == [0x00C3, 0x01A0], "controls a previous driver left diverted are handed back unless wanted")
        suite.expect(stale.lastReportingFlags(for: 0x00C3) != 0x22, "a wanted control left diverted is not bounced off first")
        suite.expect(stale.hiResMode == 0, "a main wheel left diverted by another driver scrolls natively again")

        let longName = SimulatedMXMaster4()
        longName.name = "MX Master 4 for Business"
        let reader = longName.makeSession(settings: gestureAndPanel)
        reader.start()
        longName.deliverAll(to: reader)
        suite.expect(reader.name == "MX Master 4 for Business", "a name longer than one reply is read in chunks")

        let bare = SimulatedMXMaster4()
        bare.hasReprogControls = false
        bare.thumbwheelDiverted = false
        let unsupported = bare.makeSession(settings: LogitechSessionSettings(divertedControls: [], reverseThumbwheel: true))
        unsupported.start()
        bare.deliverAll(to: unsupported)
        suite.expect(unsupported.state == .unsupported && unsupported.battery?.percent == 100,
                     "a mouse without reprogrammable controls is unsupported but still reports battery")
        suite.expect(bare.thumbwheelInverted, "the thumb wheel can be reversed on a mouse without reprogrammable controls")
    }

    // MARK: - Session: lifecycle

    private static func sessionLifecycle(_ suite: TestSuite) {
        let mouse = SimulatedMXMaster4()
        let session = mouse.makeSession(settings: gestureAndPanel)
        var posted: [LogitechButtonTransition] = []
        session.onTransitions = { posted += $0 }
        session.start()
        mouse.deliverAll(to: session)

        session.handle(report: mouse.notification(feature: 0x0D, [0x00, 0xC3]))
        session.handle(report: mouse.notification(feature: 0x0D, []))
        suite.expect(posted == [.init(button: 5, isDown: true), .init(button: 5, isDown: false)],
                     "gesture button events become button 5 down and up")
        posted = []
        session.handle(report: mouse.notification(feature: 0x0D, [0x00, 0xC4]))
        suite.expect(posted.isEmpty, "events for controls this app did not divert are ignored")
        session.handle(report: mouse.notification(feature: 0x0D, [0x00, 0xC3], device: 0x03))
        suite.expect(posted.isEmpty, "reports for another receiver slot are ignored")

        session.handle(report: mouse.notification(feature: 0x09, [0x27, 0x04, 0x01]))
        suite.expect(session.battery == HIDPPBattery(percent: 39, charging: true), "an unsolicited battery event updates the reading")

        // The mouse slept: firmware forgot every diversion and broadcast it twice.
        mouse.diverted = []
        let pingsBefore = mouse.requests(feature: 0x00, function: 1)
        session.handle(report: mouse.notification(feature: 0x04, [0x01, 0x01, 0x00]))
        mouse.advance(by: 0.1)
        session.handle(report: mouse.notification(feature: 0x04, [0x01, 0x01, 0x00]))
        mouse.advance(by: 0.1)
        suite.expect(mouse.diverted.isEmpty, "re-arming waits for the link to settle")
        mouse.advance(by: 0.2)
        mouse.deliverAll(to: session)
        suite.expect(mouse.requests(feature: 0x00, function: 1) == pingsBefore + 1, "two broadcasts close together re-arm once")
        suite.expect(session.state == .ready && mouse.diverted == [0x00C3, 0x01A0], "a wireless-status broadcast re-arms the diversions")
        suite.expect(mouse.requests(feature: 0x00, function: 0) == 8, "a re-arm does not look the features up again")

        posted = []
        session.handle(report: mouse.notification(feature: 0x0D, [0x00, 0xC3]))
        session.start()
        suite.expect(posted == [.init(button: 5, isDown: true), .init(button: 5, isDown: false)],
                     "restarting a live session releases a held button first")
        mouse.deliverAll(to: session)

        session.handle(report: mouse.notification(feature: 0x0D, [0x01, 0xA0]))
        posted = []
        session.release()
        suite.expect(mouse.diverted.isEmpty, "release hands every diverted control back")
        suite.expect(posted == [.init(button: 7, isDown: false)], "release lifts a button that was still held")
        let sentAfterRelease = mouse.sent.count
        session.handle(report: mouse.notification(feature: 0x04, [0x01, 0x01, 0x00]))
        session.release()
        mouse.advance(by: 0.5)
        suite.expect(mouse.sent.count == sentAfterRelease, "release cancels a pending re-arm")

        let removed = SimulatedMXMaster4()
        let leaving = removed.makeSession(settings: gestureAndPanel)
        var lifted: [LogitechButtonTransition] = []
        leaving.onTransitions = { lifted += $0 }
        leaving.start()
        removed.deliverAll(to: leaving)
        leaving.handle(report: removed.notification(feature: 0x0D, [0x00, 0xC3]))
        leaving.handle(report: removed.notification(feature: 0x04, [0x01, 0x01, 0x00]))
        let sentBeforeRemoval = removed.sent.count
        leaving.deviceRemoved()
        removed.advance(by: 0.5)
        suite.expect(lifted.last == .init(button: 5, isDown: false) && leaving.state == .disconnected,
                     "removal releases the held button")
        suite.expect(removed.sent.count == sentBeforeRemoval, "a removed mouse is not re-armed")
    }

    // MARK: - Session: robustness

    private static func sessionRobustness(_ suite: TestSuite) {
        do {
            let mouse = SimulatedMXMaster4()
            mouse.respond = false
            let session = mouse.makeSession(settings: gestureAndPanel)
            session.start()
            mouse.advance(by: 1.1)
            suite.expect(session.state == .probing && mouse.sent.count == 2 && mouse.sent[0][4...] == mouse.sent[1][4...],
                         "an unanswered request is sent once more")
            mouse.advance(by: 1.1)
            suite.expect(session.state == .disconnected, "a second timeout marks the mouse disconnected")
        }

        do {
            // The first feature lookup's reply is slow: it arrives after the
            // retry went out, and the retry's own reply follows it. Every
            // lookup shares feature 0, function 0, so only the software ID can
            // keep the second copy from answering the next lookup.
            let mouse = SimulatedMXMaster4()
            let session = mouse.makeSession(settings: gestureAndPanel)
            session.start()
            mouse.holdReplies = true
            mouse.deliver(1, to: session)
            mouse.advance(by: 1.1)
            mouse.holdReplies = false
            mouse.deliverAll(to: session)
            suite.expect(mouse.diverted == [0x00C3, 0x01A0] && session.state == .ready,
                         "a duplicate reply after a retry never answers the next request")
            suite.expect(mouse.requests(feature: 0x0D, function: 3) == 2,
                         "with every feature looked up correctly, only the reprogrammable controls get diversion writes")
        }

        do {
            let mouse = SimulatedMXMaster4()
            let session = mouse.makeSession(settings: gestureAndPanel)
            mouse.holdReplies = true
            session.start()
            let ping = mouse.sent[0]
            let foreignError = [0x11, 0x02, 0xFF, 0x00, 0x11, 0x05] + Array(repeating: UInt8(0), count: 14)
            session.handle(report: foreignError)
            session.handle(report: mouse.notification(feature: 0x00, [0x04, 0x05, 0x5A], function: 1))
            mouse.advance(by: 1.1)
            suite.expect(mouse.sent.count == 2 && mouse.sent[1][4...] == ping[4...],
                         "an error or notification meant for someone else does not settle our request")
        }

        do {
            let mouse = SimulatedMXMaster4()
            mouse.legacyRefusals = true
            let session = mouse.makeSession(settings: gestureAndPanel)
            session.start()
            mouse.deliverAll(to: session)
            suite.expect(session.state == .disconnected, "a receiver's refusal for an unreachable mouse reads as asleep")

            let direct = SimulatedMXMaster4()
            direct.legacyRefusals = true
            let old = direct.makeSession(settings: gestureAndPanel, directAtFF: true)
            old.start()
            direct.deliverAll(to: old)
            suite.expect(old.state == .unsupported, "a device that only speaks HID++ 1.0 is unsupported, not retried as asleep")
        }

        do {
            let mouse = SimulatedMXMaster4()
            let session = mouse.makeSession(settings: gestureAndPanel)
            session.start()
            mouse.deliverAll(to: session)
            session.handle(report: mouse.foreignReporting(cid: 0x00C3))
            mouse.deliverAll(to: session)
            suite.expect(mouse.diverted.contains(0x00C3) && session.state == .ready,
                         "one foreign change to a control is taken back")
            for _ in 0..<3 {
                mouse.advance(by: 1)
                session.handle(report: mouse.foreignReporting(cid: 0x00C3))
                mouse.deliverAll(to: session)
            }
            suite.expect(session.state == .conflict && session.divertedControls.isEmpty,
                         "after three take-backs in ten seconds the session steps aside")
            suite.expect(!mouse.diverted.contains(0x01A0),
                         "stepping aside hands back every uncontested control, so none is left dead")
            session.update(settings: gestureAndPanel)
            mouse.deliverAll(to: session)
            suite.expect(session.state == .ready && mouse.diverted == [0x00C3, 0x01A0],
                         "a later preference sync gives a conflicted mouse a fresh start")
        }
    }

    // MARK: - Session: settings

    private static func sessionSettings(_ suite: TestSuite) {
        do {
            let mouse = SimulatedMXMaster4()
            var settings = LogitechSessionSettings(divertedControls: [.gesture], dpi: 1_234,
                                                   smartShift: .init(ratchet: true, autoDisengage: 11, torque: 100))
            let session = mouse.makeSession(settings: settings)
            var posted: [LogitechButtonTransition] = []
            session.onTransitions = { posted += $0 }
            session.start()
            mouse.deliverAll(to: session)
            suite.expect(mouse.dpi == 1_250, "a DPI preference reaches the mouse snapped to a supported value")
            suite.expect(mouse.smartShift == [0x02, 11, 100], "SmartShift preferences reach the mouse")

            settings.divertedControls = [.gesture, .modeShift]
            session.update(settings: settings)
            mouse.deliverAll(to: session)
            suite.expect(mouse.diverted == [0x00C3, 0x00C4], "ticking a control diverts it without a new probe")

            session.handle(report: mouse.notification(feature: 0x0D, [0x00, 0xC3]))
            posted = []
            settings.divertedControls = [.modeShift]
            session.update(settings: settings)
            mouse.deliverAll(to: session)
            suite.expect(posted == [.init(button: 5, isDown: false)] && mouse.diverted == [0x00C4],
                         "unticking a held control releases it and hands it back")
            posted = []
            session.handle(report: mouse.notification(feature: 0x0D, [0x00, 0xC3]))
            suite.expect(posted.isEmpty, "an unticked control posts nothing afterwards")

            let before = mouse.sent.count
            session.update(settings: settings)
            suite.expect(mouse.sent.count == before, "unchanged preferences send nothing")

            settings.dpi = nil
            settings.smartShift = nil
            session.update(settings: settings)
            mouse.deliverAll(to: session)
            suite.expect(mouse.dpi == 1_000 && mouse.smartShift == [0x02, 0x0F, 0x64],
                         "switching DPI and the wheel off puts back the mouse's own values")
        }

        do {
            let mouse = SimulatedMXMaster4()
            mouse.thumbwheelDiverted = false
            let session = mouse.makeSession(settings: LogitechSessionSettings(divertedControls: [.hapticPanel], dpi: 1_600,
                                                                              smartShift: .init(ratchet: false, autoDisengage: 5, torque: 30),
                                                                              reverseThumbwheel: true))
            session.start()
            mouse.deliverAll(to: session)
            suite.expect(mouse.thumbwheelInverted && !mouse.thumbwheelDiverted,
                         "the thumb wheel is reversed while it keeps scrolling natively")
            session.release()
            suite.expect(mouse.dpi == 1_000 && mouse.smartShift == [0x02, 0x0F, 0x64] && !mouse.thumbwheelInverted,
                         "release restores DPI, SmartShift and the thumb wheel direction the mouse had")
        }

        do {
            let mouse = SimulatedMXMaster4()
            mouse.thumbwheelDiverted = false
            let session = mouse.makeSession(settings: gestureAndPanel)
            session.start()
            mouse.deliverAll(to: session)
            suite.expect(mouse.requests(feature: 0x13, function: 2) == 0, "a thumb wheel already as wanted is not written")
            suite.expect(mouse.requests(feature: 0x14, function: 3) == 0 && mouse.requests(feature: 0x11, function: 2) == 0,
                         "DPI and SmartShift are left alone until their switches are on")
        }

        do {
            let mouse = SimulatedMXMaster4()
            mouse.tunableTorque = false
            let session = mouse.makeSession(settings: LogitechSessionSettings(divertedControls: [], dpi: nil,
                                                                              smartShift: .init(ratchet: true, autoDisengage: 20, torque: 90)))
            session.start()
            mouse.deliverAll(to: session)
            suite.expect(mouse.smartShift == [0x02, 20, 0x64], "a mouse whose force cannot be tuned is sent 0, keeping its own force")
        }

        do {
            // A setting changed halfway through the probe is applied once ready.
            let mouse = SimulatedMXMaster4()
            let session = mouse.makeSession(settings: gestureAndPanel)
            session.start()
            mouse.deliver(5, to: session)
            var settings = gestureAndPanel
            settings.dpi = 1_600
            session.update(settings: settings)
            mouse.deliverAll(to: session)
            suite.expect(mouse.dpi == 1_600 && mouse.requests(feature: 0x14, function: 3) == 1,
                         "a preference changed during the probe is written once the mouse is ready")
        }
    }

    // MARK: - Catalog, strings and battery

    private static func integration(_ suite: TestSuite) {
        let feature = AppFeature.logitechMouse
        suite.expect(feature.group == .mouseKeyboard, "Logitech mice sits in Mouse and keyboard")
        suite.expect(!feature.installedByDefault, "Logitech mice is opt-in")
        suite.expect(feature.permissions == [.accessibility], "re-posting buttons is the only permission it uses")
        suite.expect(feature.enabledKeys == [DefaultsKey.logitechMouseEnabled], "one switch turns the feature on and off")
        suite.expect(feature.settingsDestination.sectionAnchor == .logitechMouse, "the hub opens its own Mouse card")
        suite.expect(Defaults.registeredDefaults[DefaultsKey.logitechMouseControls] as? [String] == ["01A0"],
                     "only the haptic panel is taken by default: the gesture button is native on recent MX mice")
        suite.expect(Defaults.registeredDefaults[DefaultsKey.logitechMouseDPIEnabled] as? Bool == false
                        && Defaults.registeredDefaults[DefaultsKey.logitechMouseWheelEnabled] as? Bool == false
                        && Defaults.registeredDefaults[DefaultsKey.logitechMouseThumbwheelInverted] as? Bool == false,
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
                       strings.ratchetLabel, strings.disengageLabel, strings.torqueLabel, strings.thumbwheelInvert,
                       strings.gestureHint, strings.fallbackName]
            suite.expect(all.allSatisfy { !$0.isEmpty }, "\(language) has every Logitech mouse string")
            suite.expect(strings.conflictFormat.components(separatedBy: "%@").count
                            == english.conflictFormat.components(separatedBy: "%@").count
                            && strings.bindFootnoteFormat.components(separatedBy: "%@").count == 2,
                         "\(language) keeps the Logitech placeholders")
        }

        let staleBluetooth = PeripheralBatteryDevice(id: "bt:mx", name: "mx master 4", percent: 70, kind: .mouse)
        let receiver = PeripheralBatteryDevice(id: "logitech-hidpp:1:2", name: "MX Master 4", percent: 100, kind: .mouse)
        let secondMouse = PeripheralBatteryDevice(id: "logitech-hidpp:2:255", name: "MX Master 4", percent: 55, kind: .mouse)
        let keyboard = PeripheralBatteryDevice(id: "bt:kb", name: "MX Keys", percent: 50, kind: .keyboard)
        let merged = PeripheralBatterySampler.uniqueDevices(from: [staleBluetooth, keyboard, receiver], preferring: [receiver])
        suite.expect(Set(merged.map(\.id)) == [receiver.id, keyboard.id],
                     "the receiver's HID++ reading replaces a stale Bluetooth copy of the same mouse, whatever its case")
        suite.expect(merged == PeripheralBatterySupport.sorted(merged), "the merged list keeps the usual order")
        suite.expect(PeripheralBatterySampler.uniqueDevices(from: [receiver, secondMouse], preferring: [receiver, secondMouse]).count == 2,
                     "two Logitech mice of the same model stay two entries")
        suite.expect(PeripheralBatterySampler.uniqueDevices(from: [staleBluetooth, keyboard]).count == 2,
                     "without a Logitech reading the list is unchanged")
        suite.expect(LogitechBatterySnapshot.device(name: "MX Master 4", battery: nil, key: "x") == nil,
                     "a mouse without a battery reading is not listed")
        suite.expect(LogitechBatterySnapshot.device(name: "MX Master 4", battery: HIDPPBattery(percent: 40, charging: false),
                                                    key: "1:2") == PeripheralBatteryDevice(id: "logitech-hidpp:1:2", name: "MX Master 4",
                                                                                           percent: 40, kind: .mouse),
                     "a reading joins the list as a mouse keyed by interface and slot")
    }
}

/// Answers HID++ requests like the MX Master 4 captured on slot 2 of a Bolt
/// receiver, echoing each request's software ID. Replies are queued and
/// delivered when the test asks, so the session never re-enters itself.
private final class SimulatedMXMaster4: HIDPPTransporting {
    var longOnly = false
    var sent: [[UInt8]] = []
    var replies: [[UInt8]] = []
    /// Asleep: requests go nowhere.
    var respond = true
    /// Replies are produced but kept back until this goes false.
    var holdReplies = false
    /// Answers every request with a HID++ 1.0 error: an unreachable mouse
    /// behind a receiver, or a device that predates HID++ 2.0.
    var legacyRefusals = false
    var hasReprogControls = true
    var tunableTorque = true
    var name = "MX Master 4"
    var diverted: Set<UInt16> = []
    var thumbwheelDiverted = true
    var thumbwheelInverted = false
    var hiResMode: UInt8 = 0
    var dpi = 1_000
    var smartShift: [UInt8] = [0x02, 0x0F, 0x64]
    private var heldBack: [[UInt8]] = []
    private var clock: TimeInterval = 0
    private var timers: [(at: TimeInterval, block: () -> Void)] = []

    private var featureTable: [UInt16: UInt8] {
        var table: [UInt16: UInt8] = [0x0005: 0x03, 0x1D4B: 0x04, 0x1004: 0x09,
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

    func makeSession(settings: LogitechSessionSettings, directAtFF: Bool = false) -> LogitechDeviceSession {
        LogitechDeviceSession(transport: self, deviceIndex: directAtFF ? 0xFF : 0x02, acceptsDirectAliases: directAtFF,
                              settings: settings,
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

    func deliver(_ count: Int, to session: LogitechDeviceSession) {
        if !holdReplies { replies = heldBack + replies; heldBack = [] }
        for _ in 0..<count where !replies.isEmpty { session.handle(report: replies.removeFirst()) }
    }

    func deliverAll(to session: LogitechDeviceSession) {
        var guardCount = 0
        if !holdReplies { replies = heldBack + replies; heldBack = [] }
        while !replies.isEmpty, guardCount < 1_000 {
            session.handle(report: replies.removeFirst())
            guardCount += 1
        }
    }

    /// How many requests went to a feature index and function.
    func requests(feature: UInt8, function: UInt8) -> Int {
        sent.filter { $0[2] == feature && $0[3] >> 4 == function }.count
    }

    /// The flags byte of the last setCidReporting sent for `cid`.
    func lastReportingFlags(for cid: UInt16) -> UInt8? {
        sent.last { $0.count > 6 && $0[2] == 0x0D && $0[3] >> 4 == 3 && UInt16($0[4]) << 8 | UInt16($0[5]) == cid }?[6]
    }

    func notification(feature: UInt8, _ params: [UInt8], device: UInt8 = 0x02, function: UInt8 = 0) -> [UInt8] {
        long(device: device, feature: feature, functionSwid: function << 4, params)
    }

    /// Another host program (software ID 3) taking a control back.
    func foreignReporting(cid: UInt16) -> [UInt8] {
        diverted.remove(cid)
        return long(device: 0x02, feature: 0x0D, functionSwid: 0x33, [UInt8(cid >> 8), UInt8(cid & 0xFF), 0x22])
    }

    private func long(device: UInt8, feature: UInt8, functionSwid: UInt8, _ params: [UInt8]) -> [UInt8] {
        let bytes = [0x11, device, feature, functionSwid] + params.prefix(16)
        return bytes + Array(repeating: 0, count: 20 - bytes.count)
    }

    func send(_ bytes: [UInt8]) -> Bool {
        sent.append(bytes)
        guard respond, let request = HIDPPFrame(report: bytes) else { return true }
        let p = request.parameters
        let fnSwid = request.function << 4 | request.softwareID
        let device = request.deviceIndex
        func queue(_ frame: [UInt8]) {
            if holdReplies { heldBack.append(frame) } else { replies.append(frame) }
        }
        func reply(_ params: [UInt8]) {
            queue(long(device: device, feature: request.featureIndex, functionSwid: fnSwid, params))
        }
        if legacyRefusals {
            queue([0x10, device, 0x8F, request.featureIndex, fnSwid, 0x09, 0x00])
            return true
        }
        switch (request.featureIndex, request.function) {
        case (0x00, 0): reply(featureTable[UInt16(p[0]) << 8 | UInt16(p[1])].map { [$0, 0x00, 0x01] } ?? [0, 0, 0])
        case (0x00, 1): reply([0x04, 0x05, p[2]])
        case (0x03, 0): reply([UInt8(name.utf8.count)])
        case (0x03, 1): reply(Array(Array(name.utf8).dropFirst(Int(p[0])).prefix(16)))
        case (0x09, 1): reply([0x64, 0x08, 0x00])
        case (0x0D, 0) where hasReprogControls: reply([UInt8(controls.count)])
        case (0x0D, 1) where hasReprogControls: reply(Int(p[0]) < controls.count ? controls[Int(p[0])] : [])
        case (0x0D, 2) where hasReprogControls:
            reply([p[0], p[1], diverted.contains(UInt16(p[0]) << 8 | UInt16(p[1])) ? 0x01 : 0x00])
        case (0x0D, 3) where hasReprogControls:
            let cid = UInt16(p[0]) << 8 | UInt16(p[1])
            if p[2] & 0x02 != 0 { if p[2] & 0x01 != 0 { diverted.insert(cid) } else { diverted.remove(cid) } }
            reply(Array(p.prefix(5)))
        case (0x11, 0): reply([tunableTorque ? 0x01 : 0x00, 0x0A, 0x4B, 0x0E])
        case (0x11, 1): reply(smartShift)
        case (0x11, 2):
            // Zero leaves a field unchanged, as on the mouse.
            smartShift = zip(smartShift, p.prefix(3)).map { $1 == 0 ? $0 : $1 }
            reply(Array(p.prefix(3)))
        case (0x12, 1): reply([hiResMode, 0x00])
        case (0x12, 2): hiResMode = p[0]; reply([p[0]])
        case (0x13, 1): reply([thumbwheelDiverted ? 0x01 : 0x00, thumbwheelInverted ? 0x01 : 0x00, 0x00])
        case (0x13, 2):
            thumbwheelDiverted = p[0] & 0x01 != 0
            thumbwheelInverted = p[1] & 0x01 != 0
            reply(Array(p.prefix(3)))
        case (0x14, 1): reply([0x00, 0x00, 0xC8, 0xE0, 0x32, 0x1F, 0x40, 0x00, 0x00])
        case (0x14, 2): reply([0x00, UInt8(dpi >> 8), UInt8(dpi & 0xFF), 0x03, 0xE8])
        case (0x14, 3): dpi = Int(p[1]) << 8 | Int(p[2]); reply(Array(p.prefix(3)))
        default:
            queue(long(device: device, feature: 0xFF, functionSwid: request.featureIndex, [fnSwid, 0x02]))
        }
        return true
    }
}
