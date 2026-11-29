// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Carbon.HIToolbox
import Foundation

private func key(_ code: Int) -> UInt16 { UInt16(code) }

// MARK: - Model

enum KeyLayerModelTests {
    static func run(_ suite: TestSuite) {
        suite.run("key layers: storage") { storage(suite) }
        suite.run("key layers: sanitize") { sanitize(suite) }
        suite.run("key layers: layer actions") { layerActions(suite) }
    }

    static func sampleLayer() -> KeyLayer {
        KeyLayer(name: "Nav", colorIndex: 2,
                 trigger: LayerTrigger(keyCode: KeyLayerKeys.capsLock, scope: .builtIn),
                 mode: .holdDoubleTapToLock,
                 tapAction: .key(keyCode: key(kVK_Escape), modifiers: [], exact: false),
                 unsetKeyModifiers: [.control, .option],
                 mappings: [
                     LayerMapping(physicalKeyCode: key(kVK_ANSI_J), whenModifiers: nil,
                                  output: .key(keyCode: key(kVK_LeftArrow), modifiers: [], exact: false)),
                     LayerMapping(physicalKeyCode: key(kVK_ANSI_J), whenModifiers: [.option],
                                  output: .key(keyCode: key(kVK_Home), modifiers: [.command], exact: true)),
                     LayerMapping(physicalKeyCode: key(kVK_ANSI_Q), whenModifiers: nil, output: .blocked),
                 ])
    }

    private static func storage(_ suite: TestSuite) {
        let configuration = KeyLayerConfiguration(layers: [sampleLayer()], tapTermMilliseconds: 250,
                                                  hudMode: .never)
        let decoded = KeyLayerStorage.decode(KeyLayerStorage.encode(configuration))
        suite.expect(decoded == configuration, "round trip through json preserves every field")

        let unknownOutput = """
        {"version":1,"layers":[{"id":"\(UUID().uuidString)","name":"N","colorIndex":0,
        "mode":"hold","unsetKeyModifiers":[],"mappings":[
          {"key":38,"output":{"kind":"macro"}},
          {"key":40,"output":{"kind":"key","keyCode":125,"modifiers":[]}}]}]}
        """
        let partial = KeyLayerStorage.decode(unknownOutput)
        suite.expect(partial?.layers.first?.mappings.count == 1,
                     "unknown output decodes to a dropped mapping, not a failed load")
        suite.expect(KeyLayerStorage.decode("{nope") == nil, "corrupt json decodes to nil")
        suite.expect(KeyLayerStorage.decode("") == nil, "empty stored value decodes to nil")
        let defaults = UserDefaults(suiteName: "com.vorssaint.tests.keyLayers")!
        defaults.removeObject(forKey: DefaultsKey.keyLayersConfiguration)
        suite.expect(KeyLayerStorage.load(from: defaults) == KeyLayerConfiguration.makeDefault(),
                     "nothing stored loads the default configuration")
        let first = KeyLayerConfiguration.makeDefault()
        suite.expect(first.layers.count == 1 && first.layers[0].trigger?.keyCode == KeyLayerKeys.capsLock
                         && first.layers[0].trigger?.scope == .builtIn && first.layers[0].mode == .hold
                         && first.layers[0].tapAction == nil && first.layers[0].mappings.isEmpty,
                     "default is one empty hold layer on the built-in caps lock with no tap action")
        suite.expect(KeyLayerConfiguration.makeDefault() == KeyLayerConfiguration.makeDefault(),
                     "the default configuration is stable across launches")
    }

    private static func sanitize(_ suite: TestSuite) {
        var configuration = KeyLayerConfiguration(layers: [sampleLayer()], tapTermMilliseconds: 5)
        suite.expect(KeyLayerConfiguration.sanitized(configuration).tapTermMilliseconds == 120,
                     "sanitize clamps tap term up to 120")
        configuration.tapTermMilliseconds = 9_000
        suite.expect(KeyLayerConfiguration.sanitized(configuration).tapTermMilliseconds == 400,
                     "sanitize clamps tap term down to 400")

        var second = sampleLayer()
        second.trigger = LayerTrigger(keyCode: KeyLayerKeys.capsLock, scope: .all)
        var external = sampleLayer()
        external.trigger = LayerTrigger(keyCode: KeyLayerKeys.capsLock, scope: .external)
        let duplicated = KeyLayerConfiguration.sanitized(
            KeyLayerConfiguration(layers: [sampleLayer(), second, external]))
        suite.expect(duplicated.layers[1].trigger == nil,
                     "sanitize drops a second layer key that overlaps on the same keyboards")
        suite.expect(duplicated.layers[2].trigger != nil,
                     "built-in and external scopes of one key do not overlap")

        var badTrigger = sampleLayer()
        badTrigger.trigger = LayerTrigger(keyCode: key(kVK_F5), scope: .builtIn)
        suite.expect(KeyLayerConfiguration.sanitized(KeyLayerConfiguration(layers: [badTrigger]))
                         .layers[0].trigger == nil,
                     "a function key can never be a layer key")
        suite.expect(!KeyLayerKeys.canBeLayerKey(key(kVK_Space)) && !KeyLayerKeys.canBeLayerKey(key(kVK_ANSI_A)),
                     "typing keys are not layer keys yet")
        suite.expect(KeyLayerKeys.canBeLayerKey(key(kVK_RightCommand)) && KeyLayerKeys.canBeLayerKey(key(kVK_Escape)),
                     "right command and escape can be layer keys")

        var outputs = sampleLayer()
        outputs.mappings = [
            LayerMapping(physicalKeyCode: key(kVK_ANSI_K), whenModifiers: nil,
                         output: .key(keyCode: KeyLayerKeys.capsLock, modifiers: [], exact: false)),
            LayerMapping(physicalKeyCode: key(kVK_ANSI_L), whenModifiers: nil,
                         output: .key(keyCode: key(kVK_F1), modifiers: [], exact: false)),
            LayerMapping(physicalKeyCode: key(kVK_Shift), whenModifiers: nil, output: .blocked),
            LayerMapping(physicalKeyCode: key(kVK_ANSI_M), whenModifiers: nil,
                         output: .key(keyCode: key(kVK_DownArrow), modifiers: [], exact: false)),
        ]
        let cleaned = KeyLayerConfiguration.sanitized(KeyLayerConfiguration(layers: [outputs])).layers[0]
        suite.expect(cleaned.mappings.map(\.physicalKeyCode) == [key(kVK_ANSI_M)],
                     "sanitize drops layer-key outputs, function-key outputs and mapped modifiers")
    }

    private static func layerActions(_ suite: TestSuite) {
        let all = [key(kVK_ANSI_J), key(kVK_ANSI_Q), key(kVK_ANSI_A), key(kVK_Shift),
                   KeyLayerKeys.capsLock]
        let blanked = sampleLayer().blankingUnsetKeys(allKeyCodes: all)
        suite.expect(blanked.primaryMapping(for: key(kVK_ANSI_A))?.output == .blocked,
                     "blank unset keys blanks a normal key")
        suite.expect(blanked.primaryMapping(for: key(kVK_Shift)) == nil
                         && blanked.primaryMapping(for: KeyLayerKeys.capsLock) == nil,
                     "blank unset keys never blanks modifiers or the layer key")
        suite.expect(blanked.primaryMapping(for: key(kVK_ANSI_J))?.output
                         == .key(keyCode: key(kVK_LeftArrow), modifiers: [], exact: false),
                     "blank unset keys leaves assigned keys alone")
        let restored = blanked.restoringNormalKeys()
        suite.expect(!restored.mappings.contains { $0.output == .blocked },
                     "restore normal keys removes every blank")
        suite.expect(restored.mappings.count == 2, "restore normal keys keeps assigned keys")
        let cleared = sampleLayer().cleared()
        suite.expect(cleared.mappings.isEmpty && cleared.name == "Nav" && cleared.trigger != nil
                         && cleared.mode == .holdDoubleTapToLock,
                     "a cleared layer keeps its name, key and mode")
        var edited = sampleLayer()
        edited.setOutput(nil, for: key(kVK_ANSI_J))
        suite.expect(edited.primaryMapping(for: key(kVK_ANSI_J)) == nil
                         && edited.mappings.contains { $0.whenModifiers == [.option] },
                     "making a key normal keeps its modifier-conditioned mapping")
    }
}

// MARK: - Engine

enum KeyLayerEngineTests {
    static let nav = UUID(uuidString: "00000000-0000-4000-8000-0000000000A1")!
    static let num = UUID(uuidString: "00000000-0000-4000-8000-0000000000A2")!
    static let j = key(kVK_ANSI_J), l = key(kVK_ANSI_L), u = key(kVK_ANSI_U), q = key(kVK_ANSI_Q)
    static let left = key(kVK_LeftArrow), right = key(kVK_RightArrow)
    static let ms: UInt64 = 1_000_000

    static func navLayer(mode: LayerMode = .hold, tap: LayerOutput? = nil,
                         unset: GlobalShortcutModifiers = []) -> KeyLayer {
        KeyLayer(id: nav, name: "Nav", trigger: LayerTrigger(keyCode: KeyLayerKeys.capsLock, scope: .builtIn),
                 mode: mode, tapAction: tap, unsetKeyModifiers: unset, mappings: [
                     LayerMapping(physicalKeyCode: j, whenModifiers: nil,
                                  output: .key(keyCode: left, modifiers: [], exact: false)),
                     LayerMapping(physicalKeyCode: l, whenModifiers: nil,
                                  output: .key(keyCode: right, modifiers: [], exact: false)),
                     LayerMapping(physicalKeyCode: u, whenModifiers: nil,
                                  output: .key(keyCode: left, modifiers: [.command, .option], exact: false)),
                     LayerMapping(physicalKeyCode: key(kVK_ANSI_O), whenModifiers: nil,
                                  output: .key(keyCode: key(kVK_End), modifiers: [.command], exact: true)),
                     LayerMapping(physicalKeyCode: j, whenModifiers: [.option],
                                  output: .key(keyCode: key(kVK_Home), modifiers: [], exact: true)),
                     LayerMapping(physicalKeyCode: q, whenModifiers: nil, output: .blocked),
                 ])
    }

    static func engine(_ layers: [KeyLayer]) -> KeyLayerEngine {
        KeyLayerEngine(configuration: KeyLayerConfiguration(layers: layers))
    }

    static func run(_ suite: TestSuite) {
        suite.run("key layers: engine mapping") { mapping(suite) }
        suite.run("key layers: engine release order") { releaseOrder(suite) }
        suite.run("key layers: engine taps and locks") { taps(suite) }
        suite.run("key layers: engine stacking and reset") { stacking(suite) }
    }

    private static func down(_ e: inout KeyLayerEngine, _ code: UInt16,
                             _ flags: GlobalShortcutModifiers = [], repeat isRepeat: Bool = false) -> KeyLayerEngine.Decision {
        e.handle(.keyDown(keyCode: code, flags: flags, isRepeat: isRepeat))[0]
    }

    private static func mapping(_ suite: TestSuite) {
        var e = engine([navLayer()])
        suite.expect(down(&e, j) == .pass, "with the layer key up nothing is touched")
        _ = e.handle(.keyUp(keyCode: j))
        let activated = e.handle(.triggerDown(layerID: nav, flags: [], timestamp: 0))
        suite.expect(activated == [.swallow, .activeLayersChanged([nav])],
                     "the layer key is swallowed and turns the layer on")
        suite.expect(down(&e, j) == .rewrite(keyCode: left, flags: []), "hold maps j to left arrow")
        suite.expect(e.handle(.keyUp(keyCode: j)) == [.rewrite(keyCode: left, flags: [])],
                     "the release follows the press")
        suite.expect(down(&e, l, [.shift]) == .rewrite(keyCode: right, flags: [.shift]),
                     "physical modifiers merge into the output")
        _ = e.handle(.keyUp(keyCode: l))
        suite.expect(down(&e, u, [.shift]) == .rewrite(keyCode: left, flags: [.shift, .command, .option]),
                     "output modifiers merge with held ones")
        _ = e.handle(.keyUp(keyCode: u))
        suite.expect(down(&e, key(kVK_ANSI_O), [.shift]) == .rewrite(keyCode: key(kVK_End), flags: [.command]),
                     "exact output drops held modifiers")
        _ = e.handle(.keyUp(keyCode: key(kVK_ANSI_O)))
        suite.expect(down(&e, j, [.option]) == .rewrite(keyCode: key(kVK_Home), flags: []),
                     "a modifier-conditioned mapping wins with that modifier held")
        _ = e.handle(.keyUp(keyCode: j))
        suite.expect(down(&e, key(kVK_ANSI_T)) == .pass, "normal key passes through")
        _ = e.handle(.keyUp(keyCode: key(kVK_ANSI_T)))
        suite.expect(down(&e, q) == .swallow, "blank key is swallowed on the way down")
        suite.expect(e.handle(.keyUp(keyCode: q)) == [.swallow], "and on the way up")

        var hyper = engine([navLayer(unset: [.control, .option])])
        _ = hyper.handle(.triggerDown(layerID: nav, flags: [], timestamp: 0))
        suite.expect(down(&hyper, key(kVK_ANSI_T)) == .rewrite(keyCode: key(kVK_ANSI_T), flags: [.control, .option]),
                     "unset key gains unsetKeyModifiers when set")
        suite.expect(down(&hyper, j) == .rewrite(keyCode: left, flags: []),
                     "mapped keys ignore unsetKeyModifiers")
        suite.expect(down(&hyper, q) == .rewrite(keyCode: q, flags: [.control, .option]),
                     "a blank key on a layer with unsetKeyModifiers sends them too")
    }

    private static func releaseOrder(_ suite: TestSuite) {
        var e = engine([navLayer()])
        _ = e.handle(.triggerDown(layerID: nav, flags: [], timestamp: 0))
        _ = down(&e, j)
        _ = e.handle(.triggerUp(layerID: nav, timestamp: 900 * ms))
        suite.expect(down(&e, j, repeat: true) == .rewrite(keyCode: left, flags: []),
                     "autorepeat keeps the press-time output after the layer is released")
        suite.expect(down(&e, j, [.shift], repeat: true) == .rewrite(keyCode: left, flags: [.shift]),
                     "a modifier pressed during autorepeat joins the repeats")
        suite.expect(e.handle(.keyUp(keyCode: j)) == [.rewrite(keyCode: left, flags: [.shift])],
                     "release order: trigger up before mapped key up still ends the output")

        var lost = engine([navLayer()])
        _ = lost.handle(.triggerDown(layerID: nav, flags: [], timestamp: 0))
        _ = lost.handle(.triggerDown(layerID: nav, flags: [], timestamp: 5_000 * ms))
        suite.expect(lost.activeLayerIDs == [nav], "a second layer-key down after a lost release keeps the layer")
        _ = lost.handle(.triggerUp(layerID: nav, timestamp: 6_000 * ms))
        suite.expect(lost.activeLayerIDs.isEmpty, "and its release ends the hold, healing the lost one")

        var early = engine([navLayer()])
        _ = down(&early, j)
        _ = early.handle(.triggerDown(layerID: nav, flags: [], timestamp: 0))
        suite.expect(down(&early, j, repeat: true) == .pass,
                     "key pressed before the trigger keeps its base output")
        suite.expect(early.handle(.keyUp(keyCode: j)) == [.pass], "and releases as itself")
        suite.expect(early.handle(.keyUp(keyCode: key(kVK_ANSI_Z))) == [.pass],
                     "a release the engine never saw passes")
    }

    private static func taps(_ suite: TestSuite) {
        let escape = LayerOutput.key(keyCode: key(kVK_Escape), modifiers: [], exact: false)
        var plain = engine([navLayer()])
        _ = plain.handle(.triggerDown(layerID: nav, flags: [], timestamp: 0))
        suite.expect(plain.handle(.triggerUp(layerID: nav, timestamp: 50 * ms))
                         == [.swallow, .activeLayersChanged([])],
                     "quick tap with no tap action does nothing")

        var e = engine([navLayer(tap: escape)])
        _ = e.handle(.triggerDown(layerID: nav, flags: [], timestamp: 0))
        suite.expect(e.handle(.triggerUp(layerID: nav, timestamp: 50 * ms)) == [
            .swallow,
            .postKey(keyCode: key(kVK_Escape), flags: [], down: true),
            .postKey(keyCode: key(kVK_Escape), flags: [], down: false),
            .activeLayersChanged([]),
        ], "quick tap with a tap action posts it")
        _ = e.handle(.triggerDown(layerID: nav, flags: [], timestamp: 1_000 * ms))
        suite.expect(e.handle(.triggerUp(layerID: nav, timestamp: 1_300 * ms)).count == 2,
                     "tap longer than tap term does nothing")
        _ = e.handle(.triggerDown(layerID: nav, flags: [], timestamp: 2_000 * ms))
        _ = down(&e, j)
        _ = e.handle(.keyUp(keyCode: j))
        suite.expect(e.handle(.triggerUp(layerID: nav, timestamp: 2_050 * ms)).count == 2,
                     "tap with another key in between does nothing")
        _ = e.handle(.triggerDown(layerID: nav, flags: [.shift], timestamp: 3_000 * ms))
        suite.expect(e.handle(.triggerUp(layerID: nav, timestamp: 3_050 * ms)).contains(.toggleCapsLock),
                     "shift tap on caps trigger toggles caps lock")

        var lock = engine([navLayer(mode: .holdDoubleTapToLock)])
        _ = lock.handle(.triggerDown(layerID: nav, flags: [], timestamp: 0))
        _ = lock.handle(.triggerUp(layerID: nav, timestamp: 50 * ms))
        _ = lock.handle(.triggerDown(layerID: nav, flags: [], timestamp: 150 * ms))
        _ = lock.handle(.triggerUp(layerID: nav, timestamp: 200 * ms))
        suite.expect(lock.activeLayerIDs == [nav], "double tap locks a holdDoubleTapToLock layer")
        suite.expect(lock.lockedLayerIDs == [nav], "and reports it as locked")
        var lockReport = engine([navLayer(mode: .holdDoubleTapToLock)])
        _ = lockReport.handle(.triggerDown(layerID: nav, flags: [], timestamp: 0))
        _ = lockReport.handle(.triggerUp(layerID: nav, timestamp: 50 * ms))
        _ = lockReport.handle(.triggerDown(layerID: nav, flags: [], timestamp: 150 * ms))
        suite.expect(lockReport.handle(.triggerUp(layerID: nav, timestamp: 200 * ms)).contains(.activeLayersChanged([nav])),
                     "locking by double tap is reported even though the layer never went off")
        suite.expect(down(&lock, j) == .rewrite(keyCode: left, flags: []), "a locked layer maps keys")
        _ = lock.handle(.keyUp(keyCode: j))
        _ = lock.handle(.triggerDown(layerID: nav, flags: [], timestamp: 5_000 * ms))
        suite.expect(lock.activeLayerIDs.isEmpty, "next press unlocks")
        _ = lock.handle(.triggerUp(layerID: nav, timestamp: 5_050 * ms))
        suite.expect(lock.activeLayerIDs.isEmpty, "and the unlocking press never locks again")

        var hold = engine([navLayer()])
        for start: UInt64 in [0, 150] {
            _ = hold.handle(.triggerDown(layerID: nav, flags: [], timestamp: start * ms))
            _ = hold.handle(.triggerUp(layerID: nav, timestamp: (start + 50) * ms))
        }
        suite.expect(hold.activeLayerIDs.isEmpty, "hold mode never locks on double tap")

        var menu = engine([navLayer()])
        suite.expect(menu.toggleLock(nav) == [.activeLayersChanged([nav])] && menu.lockedLayerIDs == [nav],
                     "the menu can lock a hold layer")
        suite.expect(down(&menu, j) == .rewrite(keyCode: left, flags: []), "a menu-locked layer maps keys")
        _ = menu.handle(.keyUp(keyCode: j))
        suite.expect(menu.toggleLock(nav) == [.activeLayersChanged([])], "and unlock it")
        suite.expect(menu.toggleLock(UUID()).isEmpty, "an unknown layer is ignored")

        var toggle = engine([navLayer(mode: .toggle)])
        _ = toggle.handle(.triggerDown(layerID: nav, flags: [], timestamp: 0))
        _ = toggle.handle(.triggerUp(layerID: nav, timestamp: 50 * ms))
        suite.expect(toggle.activeLayerIDs == [nav], "toggle mode turns on with a tap")
        _ = toggle.handle(.triggerDown(layerID: nav, flags: [], timestamp: 1_000 * ms))
        suite.expect(toggle.activeLayerIDs.isEmpty, "and off with the next")
    }

    private static func stacking(_ suite: TestSuite) {
        let numLayer = KeyLayer(id: num, name: "Num",
                                trigger: LayerTrigger(keyCode: key(kVK_RightOption), scope: .all),
                                mappings: [LayerMapping(physicalKeyCode: j, whenModifiers: nil,
                                                        output: .key(keyCode: key(kVK_ANSI_Keypad4),
                                                                     modifiers: [], exact: false))])
        var e = engine([navLayer(), numLayer])
        _ = e.handle(.triggerDown(layerID: nav, flags: [], timestamp: 0))
        let both = e.handle(.triggerDown(layerID: num, flags: [], timestamp: 1))
        suite.expect(both.last == .activeLayersChanged([nav, num]), "activeLayersChanged reports the new set")
        suite.expect(down(&e, j) == .rewrite(keyCode: key(kVK_ANSI_Keypad4), flags: []), "higher layer wins")
        suite.expect(down(&e, l) == .rewrite(keyCode: right, flags: []),
                     "a normal key falls through to the lower active layer")
        suite.expect(e.handle(.keyDown(keyCode: key(kVK_ANSI_T), flags: [], isRepeat: false)).count == 1,
                     "activeLayersChanged is not emitted without a change")
        let released = e.reset()
        suite.expect(released.contains(.postKey(keyCode: key(kVK_ANSI_Keypad4), flags: [], down: false))
                         && released.contains(.postKey(keyCode: right, flags: [], down: false)),
                     "reset releases every pressed output")
        suite.expect(released.last == .activeLayersChanged([]) && e.activeLayerIDs.isEmpty,
                     "reset turns every layer off")
        suite.expect(e.handle(.keyUp(keyCode: j)) == [.pass], "a release after reset passes")
    }
}

// MARK: - Import

enum KeymapImportTests {
    static func run(_ suite: TestSuite) {
        suite.run("key layers: keychron q11 import") { keychron(suite) }
        suite.run("key layers: via and vial import") { viaVial(suite) }
        suite.run("key layers: qmk keycodes") { keycodes(suite) }
    }

    private static func keychron(_ suite: TestSuite) {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/KeychronQ11Keymap.json")
        guard let data = try? Data(contentsOf: url),
              let keymap = try? KeymapImport.parse(data) else {
            suite.expect(false, "the q11 fixture parses")
            return
        }
        suite.expect(keymap.format == .keychronLauncher, "q11 export is read as keychron launcher")
        suite.expect(keymap.layers.count == 4, "q11 export has 4 layers")
        suite.expect(keymap.baseLayer(for: 1) == 0 && keymap.baseLayer(for: 3) == 2,
                     "base of layer 1 is layer 0 and base of layer 3 is layer 2")

        let layer = keymap.layer(1, keepBlankKeys: true)
        let assigned = Dictionary(uniqueKeysWithValues: layer.mappings.compactMap { mapping -> (UInt16, UInt16)? in
            guard case .key(let output, let modifiers, _) = mapping.output, modifiers.isEmpty else { return nil }
            return (mapping.physicalKeyCode, output)
        })
        let expected: [Int: Int] = [
            kVK_ANSI_E: kVK_PageUp, kVK_ANSI_D: kVK_PageDown, kVK_ANSI_U: kVK_Home,
            kVK_ANSI_I: kVK_UpArrow, kVK_ANSI_O: kVK_End, kVK_ANSI_H: kVK_Delete,
            kVK_ANSI_J: kVK_LeftArrow, kVK_ANSI_K: kVK_DownArrow, kVK_ANSI_L: kVK_RightArrow,
            kVK_ANSI_N: kVK_ForwardDelete,
        ]
        suite.expect(assigned == Dictionary(uniqueKeysWithValues: expected.map { (key($0), key($1)) }),
                     "q11 layer 1 maps e d u i o h j k l n exactly as on the keyboard: \(assigned)")
        let blank = Set(layer.mappings.filter { $0.output == .blocked }.map(\.physicalKeyCode))
        suite.expect([kVK_ANSI_Q, kVK_ANSI_A, kVK_ANSI_Z, kVK_ANSI_1, kVK_ANSI_Grave].allSatisfy { blank.contains(key($0)) },
                     "q11 layer 1 with keepBlank blanks q, a, z and the number row")
        let touched = Set(layer.mappings.map(\.physicalKeyCode))
        suite.expect(![kVK_Shift, kVK_Control, kVK_Space, kVK_PageUp, kVK_Home, kVK_LeftArrow, kVK_Return]
                        .contains { touched.contains(key($0)) },
                     "q11 layer 1 keeps modifiers, space and the nav cluster normal")
        suite.expect(Set(layer.mappings.map(\.physicalKeyCode)).count == layer.mappings.count,
                     "each physical key is imported once")
        suite.expect(layer.layerKeyCount == 2, "q11 layer 1 reports 2 layer keys")
        let functionSkips = layer.skipped.filter { $0.reason == .functionKey }.count
        suite.expect(functionSkips == 12 && layer.skipped.count == 14,
                     "q11 layer 1 skips the top row as function keys and two vendor keys: \(layer.skipped)")
        suite.expect(!layer.mappings.contains { mapping in
            if case .key(let output, _, _) = mapping.output { return !KeyLayerKeys.canBeOutput(output) }
            return false
        }, "no function key is ever an output")

        let normal = keymap.layer(1, keepBlankKeys: false)
        suite.expect(!normal.mappings.contains { $0.output == .blocked } && normal.mappings.count == 10,
                     "q11 layer 1 with makeNormal has only the ten assigned keys")
    }

    private static func viaVial(_ suite: TestSuite) {
        let via = """
        {"name":"Test","vendorProductId":1,"macros":[],
         "layers":[["KC_ESC","KC_J","MO(1)","KC_A","KC_SPC",""],
                   ["KC_TRNS","KC_LEFT","KC_TRNS","LCTL(KC_C)","KC_NO","KC_TRNS"]]}
        """
        let viaLayer = (try? KeymapImport.parse(Data(via.utf8)))?.layer(1, keepBlankKeys: true)
        suite.expect(viaLayer?.mappings == [
            LayerMapping(physicalKeyCode: key(kVK_ANSI_J), whenModifiers: nil,
                         output: .key(keyCode: key(kVK_LeftArrow), modifiers: [], exact: false)),
            LayerMapping(physicalKeyCode: key(kVK_ANSI_A), whenModifiers: nil,
                         output: .key(keyCode: key(kVK_ANSI_C), modifiers: [.control], exact: false)),
            LayerMapping(physicalKeyCode: key(kVK_Space), whenModifiers: nil, output: .blocked),
        ], "via backup with names parses into the same mappings")
        suite.expect(viaLayer?.layerKeyCount == 1, "via layer key is counted")

        let vial = """
        {"version":1,"uid":1,"vial_protocol":6,"via_protocol":9,
         "layout":[[["KC_J",-1,"LT1(KC_SPACE)"],["KC_K","KC_LSFT","KC_H"]],
                   [["KC_LEFT",-1,"KC_TRNS"],["LSFT(KC_DOWN)","KC_NO","KC_F5"]]]}
        """
        let vialLayer = (try? KeymapImport.parse(Data(vial.utf8)))?.layer(1, keepBlankKeys: true)
        suite.expect(vialLayer?.mappings.first?.output
                         == .key(keyCode: key(kVK_LeftArrow), modifiers: [], exact: false),
                     "vial layout maps j to left")
        suite.expect(vialLayer?.mappings.contains {
            $0.physicalKeyCode == key(kVK_ANSI_K)
                && $0.output == .key(keyCode: key(kVK_DownArrow), modifiers: [.shift], exact: false)
        } == true, "vial mod-wrapped keys keep their modifier")
        suite.expect(vialLayer?.mappings.contains { $0.physicalKeyCode == key(kVK_Shift) } == false,
                     "a blank on a modifier is not imported")
        suite.expect(vialLayer?.skipped == [KeymapImport.Skip(position: 5, reason: .functionKey)],
                     "vial function keys are skipped")
        suite.expect(vialLayer?.layerKeyCount == 1, "vial LT1 counts as a layer key")

        for garbage in ["{", "[]", "{\"layers\":[[\"KC_A\"]]}", "{\"name\":1}"] {
            suite.expect((try? KeymapImport.parse(Data(garbage.utf8))) == nil,
                         "garbage json throws, never crashes: \(garbage)")
        }
    }

    private static func keycodes(_ suite: TestSuite) {
        suite.expect(KeymapImport.decode(value: 0x5221, newNumbering: true) == .layerKey(layer: 1), "MO(1) new")
        suite.expect(KeymapImport.decode(value: 0x5101, newNumbering: false) == .layerKey(layer: 1), "MO(1) old")
        suite.expect(KeymapImport.decode(value: 0x52C2, newNumbering: true) == .layerKey(layer: 2), "TT(2) new")
        suite.expect(KeymapImport.decode(value: 0x4120, newNumbering: true) == .layerKey(layer: 1), "LT(1, KC_A)")
        suite.expect(KeymapImport.decode(value: 0x0106, newNumbering: true)
                         == .key(usage: 0x06, modifiers: [.control]), "LCTL(KC_C)")
        suite.expect(KeymapImport.decode(value: 0x0A06, newNumbering: true)
                         == .key(usage: 0x06, modifiers: [.shift, .command]), "LSG(KC_C)")
        suite.expect(KeymapImport.decode(value: 0xA8, newNumbering: true) == .functionKey,
                     "QMK media codes are not HID usages")
        suite.expect(KeymapImport.decode(value: 0x3A, newNumbering: true) == .functionKey, "F1")
        suite.expect(KeymapImport.usesNewNumbering([0x5221, 4]), "new numbering detected")
        suite.expect(!KeymapImport.usesNewNumbering([0x5101, 4]), "old numbering detected")
        suite.expect(KeymapImport.usesNewNumbering([4, 5]), "no layer keys defaults to new numbering")
        suite.expect(!KeymapImport.usesNewNumbering([0x5200, 0x5101]),
                     "old DF(0) next to old MO(1) still reads as old numbering")
        suite.expect(!KeyLayerKeys.canBeOutput(key(kVK_Control)), "a modifier is never an output")
        suite.expect(KeymapImport.decode(name: "MT(MOD_LCTL | MOD_LSFT,KC_A)", newNumbering: true) == .unsupported,
                     "mod-tap is not imported")
        suite.expect(KeymapImport.decode(name: "_______", newNumbering: true) == .transparent, "_______")
        suite.expect(KeymapImport.decode(name: "XXXXXXX", newNumbering: true) == .none, "XXXXXXX")
        suite.expect(KeymapImport.decode(name: "0x5221", newNumbering: true) == .layerKey(layer: 1), "hex fallback")
    }
}

// MARK: - Mapping table, presets and geometry

enum KeyLayerSupportTests {
    static func run(_ suite: TestSuite) {
        suite.run("key layers: hid mapping table") { mapping(suite) }
        suite.run("key layers: presets") { presets(suite) }
        suite.run("key layers: keyboard geometry") { geometry(suite) }
        suite.run("key layers: app pauses") { appPauses(suite) }
    }

    private static func report(_ tables: [[SuperKeyMapping]]) -> String {
        tables.enumerated().map { index, table in
            let entries = table.map {
                "{HIDKeyboardModifierMappingDst=\($0.destination);HIDKeyboardModifierMappingSrc=\($0.source);}"
            }.joined(separator: ",")
            return "0x10000\(index) UserKeyMapping (\(entries))"
        }.joined(separator: "\n")
    }

    private static func mapping(_ suite: TestSuite) {
        var two = KeyLayerConfiguration.makeDefault()
        two.layers.append(KeyLayer(name: "Num", trigger: LayerTrigger(keyCode: key(kVK_RightOption), scope: .all)))
        let requests = KeyLayerHIDMappingSupport.requests(for: two, widenScopes: false)
        suite.expect(requests.map(\.source) == [0x700000039, 0x7000000E6] && requests.map(\.scope) == [.builtIn, .all],
                     "requests follow layer order with each layer key's scope")
        suite.expect(KeyLayerHIDMappingSupport.requests(for: two, widenScopes: true).allSatisfy { $0.scope == .all },
                     "while the super key is on every scope widens to all keyboards")

        let superKey = SuperKeyMapping(source: 0x7000000E7, destination: SuperKeySupport.triggerUsage)
        let pushToTalk = SuperKeyMapping(source: 0x7000000E2, destination: 0x70000006F) // something else's F20
        let assigned = KeyLayerHIDMappingSupport.assign(requests, foreign: [superKey, pushToTalk])
        suite.expect(assigned.map(\.entry.destination) == [0x70000006E, 0x70000006C],
                     "destinations skip F18 and any destination another mapping already uses")
        suite.expect(KeyLayerHIDMappingSupport.assign(requests, foreign: []).first?.entry.destination == 0x70000006F,
                     "F20 is taken first: no Apple keyboard has it")
        suite.expect(!KeyLayerHIDMappingSupport.destinations.contains { $0.usage == SuperKeySupport.triggerUsage },
                     "the super key's F18 is never a layer destination")

        let ours = SuperKeyMapping(source: 0x700000039, destination: 0x70000006F)
        suite.expect(KeyLayerHIDMappingSupport.foreignMappings(in: report([[superKey, ours], [superKey]]), owned: [ours])
                         == .consistent([superKey]),
                     "keyboards that differ only by our scoped entries read as consistent")
        suite.expect(KeyLayerHIDMappingSupport.foreignMappings(in: report([[pushToTalk]]), owned: [ours])
                         == .consistent([pushToTalk]),
                     "an entry to a layer destination we never wrote is someone else's")
        suite.expect(KeyLayerHIDMappingSupport.foreignMappings(in: report([[superKey], []]), owned: []) == .inconsistent,
                     "keyboards with different foreign entries are refused")
        suite.expect(KeyLayerHIDMappingSupport.foreignMappings(in: "", owned: []) == .noKeyboard, "no keyboard yet")
        let neverSet = report([[superKey]]) + "\n0x200000 UserKeyMapping   (null)"
        suite.expect(KeyLayerHIDMappingSupport.foreignMappings(in: neverSet, owned: []) == .consistent([superKey]),
                     "a keyboard reporting (null) has never been set and does not block a write")
        suite.expect(SuperKeySupport.mappingTables("0x1 UserKeyMapping   (null)", property: "UserKeyMapping") == [[]],
                     "when every keyboard is never-set it still counts as one empty table")

        let capsSuperKey = SuperKeyMapping(source: 0x700000039, destination: SuperKeySupport.triggerUsage)
        suite.expect(KeyLayerHIDMappingSupport.conflictingSources(requests, foreign: [capsSuperKey]) == [0x700000039],
                     "a layer key the super key already maps is a conflict")

        let entries = assigned.map(\.entry)
        let tables = KeyLayerHIDMappingSupport.tables(foreign: [superKey], entries: entries)
        suite.expect(tables.all == [superKey, entries[1].mapping]
                         && tables.builtIn == [superKey, entries[1].mapping, entries[0].mapping],
                     "built-in entries only reach the built-in table; foreign entries stay everywhere")
        suite.expect(KeyLayerHIDMappingSupport.reportConfirms(report([tables.builtIn, tables.all]), tables: tables),
                     "a built-in and an external keyboard with their tables confirm")
        suite.expect(!KeyLayerHIDMappingSupport.reportConfirms(report([tables.all]), tables: tables),
                     "with no keyboard holding the built-in table it does not confirm")
        suite.expect(!KeyLayerHIDMappingSupport.reportConfirms(report([[superKey]]), tables: tables),
                     "a keyboard missing our entries does not confirm")
        suite.expect(KeyLayerHIDMappingSupport.widenedBuiltIn(entries).allSatisfy { $0.scope == .all },
                     "a Mac without a built-in keyboard widens built-in layer keys to all")
        let owned = [ours, superKey]
        suite.expect(KeyLayerHIDMappingSupport.decodeOwned(KeyLayerHIDMappingSupport.encodeOwned(owned)) == owned,
                     "owned entries round trip through defaults")
    }

    private static func appPauses(_ suite: TestSuite) {
        let list = ["com.microsoft.rdc.macos", "org.deskflow.deskflow"]
        let open: Set = ["org.deskflow.deskflow"]
        suite.expect(KeyLayerAppPause.reason(exceptions: list, whileOpen: open, frontmost: ["com.microsoft.rdc.macos"],
                                             running: [["com.microsoft.rdc.macos"]]) == .inFront,
                     "a remote desktop app in front pauses layers")
        suite.expect(KeyLayerAppPause.reason(exceptions: list, whileOpen: open, frontmost: ["com.apple.Safari"],
                                             running: [["com.microsoft.rdc.macos"], ["com.apple.Safari"]]) == nil,
                     "the same app in the background does not")
        suite.expect(KeyLayerAppPause.reason(exceptions: list, whileOpen: open, frontmost: ["com.apple.Safari"],
                                             running: [["org.deskflow.deskflow"], ["com.apple.Safari"]]) == .open,
                     "a keyboard-sharing app set to while open pauses from the background")
        suite.expect(KeyLayerAppPause.reason(exceptions: [], whileOpen: open, frontmost: ["org.deskflow.deskflow"],
                                             running: [["org.deskflow.deskflow"]]) == nil,
                     "a while-open mark for an app no longer listed does nothing")
    }

    private static func presets(_ suite: TestSuite) {
        let base = KeyLayerConfiguration.makeDefault()
        let added = KeyLayerPreset.navigationIJKL.applying(to: base, name: "Nav")
        suite.expect(added.layers.count == 2 && added.layers[0] == base.layers[0],
                     "applying a preset adds a layer and never edits existing ones")
        suite.expect(added.layers[1].trigger?.keyCode == key(kVK_RightOption),
                     "a preset takes the first free layer key")
        let layer = added.layers[1]
        suite.expect(layer.primaryMapping(for: key(kVK_ANSI_J))?.output
                         == .key(keyCode: key(kVK_LeftArrow), modifiers: [], exact: false)
                         && layer.mappings.count == 10,
                     "ijkl preset maps the ten keys of the keychron navigation layer")
        var full = base
        for keyCode in KeyLayerPresets.preferredTriggers.dropFirst() {
            full.layers.append(KeyLayer(name: "x", trigger: LayerTrigger(keyCode: keyCode, scope: .builtIn)))
        }
        suite.expect(KeyLayerPreset.arrowsHJKL.applying(to: full, name: "Vim").layers.last?.trigger == nil,
                     "preset whose layer keys are all taken gets no key")
    }

    private static func geometry(_ suite: TestSuite) {
        for kind in [KeyboardLayoutKind.ansi, .iso, .jis] { layout(suite, kind) }
        let iso = Set(KeyboardLayoutGeometry.macBook(.iso).map(\.keyCode))
        let jis = Set(KeyboardLayoutGeometry.macBook(.jis).map(\.keyCode))
        suite.expect(iso.contains(key(kVK_ISO_Section)) && iso.contains(key(kVK_ANSI_Grave)),
                     "iso draws the section key and the key left of z")
        suite.expect([kVK_JIS_Yen, kVK_JIS_Underscore, kVK_JIS_Eisu, kVK_JIS_Kana].allSatisfy { jis.contains(key($0)) },
                     "jis draws yen, underscore, eisu and kana")
    }

    private static func layout(_ suite: TestSuite, _ kind: KeyboardLayoutKind) {
        let caps = KeyboardLayoutGeometry.macBook(kind)
        suite.expect(Set(caps.map(\.keyCode)).count == caps.count, "\(kind): every key appears once")
        var overlaps = false
        for (i, a) in caps.enumerated() {
            for b in caps[(i + 1)...] where a.frame.insetBy(dx: 0.01, dy: 0.01).intersects(b.frame) { overlaps = true }
        }
        suite.expect(!overlaps, "\(kind): no two keys overlap")
        suite.expect(caps.allSatisfy { $0.frame.maxX <= KeyboardLayoutGeometry.width + 0.001
                                       && $0.frame.maxY <= KeyboardLayoutGeometry.height + 0.001 },
                     "\(kind): every key fits the board")
        let expected = kind == .jis ? [KeyLayerKeys.capsLock, key(kVK_RightCommand)]  // JIS has no right Option
            : [KeyLayerKeys.capsLock, key(kVK_RightOption), key(kVK_RightCommand)]
        suite.expect(expected
                         .allSatisfy { keyCode in caps.contains { $0.keyCode == keyCode } },
                     "\(kind): the layer keys a MacBook has are drawn")
        suite.expect(!caps.contains { [kVK_F1, kVK_F5, kVK_F12].contains(Int($0.keyCode)) },
                     "\(kind): the function row is not drawn")
    }
}
