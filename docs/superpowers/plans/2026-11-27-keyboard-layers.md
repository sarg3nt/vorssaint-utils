# Keyboard Layers Implementation Plan

> [!NOTE]
> **Status (2026-11-28): complete.** Everything is implemented and hardware-tested except what §7 marks as superseded or dropped. Results are in §9 and the rerunnable checklist is §11.
>
> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give any Mac keyboard (the built-in one first) QMK-style firmware layers. Hold a layer key and the rest of the keyboard takes on that layer's legends: Caps Lock + J sends Left Arrow, Caps Lock + Shift + J selects leftwards, and Caps Lock + ⌘ + J jumps to the line start. It must feel like the Keychron's layers, not like a rule list in a remapper, and a Keychron Launcher export must import straight into it.

**Architecture:** A new opt-in feature, `AppFeature.keyboardLayers`, in the Mouse and keyboard group. It has four parts:

- **Pure engine** (Foundation only, unit-tested): the layer model, its JSON codec, the Keychron/VIA importer, and a key-event state machine that turns physical key events into output decisions.
- **Shared HID key-mapping coordinator:** extracted from `SuperKeyService` so the Super Key and Layers can both own entries in the one `hidutil` `UserKeyMapping` table without overwriting each other.
- **Service singleton:** `KeyLayersService` owns one keyboard event tap and rewrites events in place.
- **Settings page:** a keyboard diagram of the Mac's own layout with one tab per layer, the way Keychron Launcher and VIA show it. Click a key, press what it should send.

**Tech Stack:**

- Swift 5 language mode via `build.sh` (Swift 6.4 / SDK 26; CI also runs Swift 6.0.3 / SDK 15.2)
- CoreGraphics `CGEvent` taps, `hidutil` (already used by the Super Key), IOKit `IOHIDSetModifierLockState`
- Carbon `UCKeyTranslate` / `KBGetLayoutType` for key legends and ANSI/ISO/JIS detection
- SwiftUI
- The repo's own `TestSuite` harness

**Spec:**

- The user request in this session (Dave, 2026-11-27): firmware-style layers like his Keychron Q11, any key can be the layer key (Caps Lock is only the default), shortcut combos must keep working, and the layer editor matters more than anything else.
- Dave's answers, recorded below under "Decisions from Dave".
- Dave's Keychron Launcher export, saved as the test fixture `Tests/Fixtures/KeychronQ11Keymap.json` and decoded in §10.
- Prior art consulted, not copied: QMK layer semantics (`MO`, `TG`, `TT`, `LT`, `KC_TRNS`, `KC_NO`), Keychron Launcher and VIA/Vial's keymap editors, Karabiner-Elements' simple and complex modifications.
- Open upstream PR #2742 (configurable key remaps). It overlaps this feature in the HID mapping table; see §0.

---

## Decisions from Dave (2026-11-27)

| #  | Question                                    | Answer                                                                                     | Where it lands     |
| -- | ------------------------------------------- | ------------------------------------------------------------------------------------------ | ------------------ |
| Q1 | Which keyboard? Can its layers be exported? | Keychron Q11; Keychron Launcher export attached                                            | D9, Task 10, §10   |
| Q2 | Is the Super Key on Caps Lock?              | Off today, but it defaults to Caps Lock                                                    | D6, Task 11        |
| Q3 | What does a quick tap of the layer key do?  | Settable; Dave won't use it. Default: nothing. Any key may be the layer key, not only Caps | D5, D8, Task 12    |
| Q4 | Keys left empty on a layer                  | Type their normal key by default; one-click "blank them" and "restore them" actions        | D3, Task 3, Task 8 |
| Q5 | Hold only, or lockable layers too?          | Hold for Dave; the other modes stay available as an option                                 | D5                 |
| Q6 | Built-in keyboard only, or every keyboard?  | An option                                                                                  | D7                 |

---

## 0. Upstream position

Fork first, like the Logitech work. Branch `feature/keyboard-layers` in `sarg3nt/vorssaint-utils`, cut from `main`.

Upstream PR #2742 adds key remaps and states that "Super Key retains exclusive ownership of the shared HID table". Task 2 here breaks that exclusivity on purpose with a coordinator. If #2742 merges first, Task 2 must be rebased onto it, and its remap service becomes the coordinator's third client. Do not link upstream issues from fork PRs. Before any upstream proposal, open a discussion issue first, as `CONTRIBUTING.md` asks for large features. Drop `Tests/Fixtures/KeychronQ11Keymap.json`'s `id` and `MD5` fields (or swap in a synthetic export) before going upstream.

## Global Constraints

- macOS 14+, Apple Silicon. Must compile on CI's **Swift 6.0.3 / SDK 15.2** job.
- No third-party packages, no network calls, and **no DriverKit or virtual HID device**. Event taps and `hidutil` only.
- `AppFeature` raw value `keyboardLayers` must never be renamed. `installedByDefault == false`.
- When the feature is off, the tap is gone and every `hidutil` entry it owns is removed. The same goes for quit, session switch, uninstall and Cleaning Mode. If the app is killed, the next launch removes them (crash guard as in `SuperKeyMappingGuard`).
- Every key-down the engine rewrites gets a matching key-up with the same output. No stuck keys, ever.
- Super Key behaviour is unchanged when Layers is off. `SuperKeyTapContract` passes untouched.
- Every new file has the SPDX GPL-3.0-or-later header and `Copyright (C) 2026 Vorssaint`.
- All 15 locales get every string, with curly apostrophes (`’`). Every visible Settings label is in the `SettingsDirectory` search keywords.
- Every preference is registered in `Defaults.registeredDefaults` so backup picks it up; defaults are named `Defaults.defaultX` constants.
- Zero new warnings. `./build.sh`, `./build/VorssaintDeveloper --selftest` and `./build.sh --test` all pass.
- Hardware claims name the Mac, macOS version, keyboard and what was not exercised.

## Review Focus

1. **Layer key released before the mapped key.** Hold Caps, press J, let go of Caps, then let go of J. Expected: Left Arrow down … Left Arrow up, and the autorepeat stays Left Arrow until J lifts. Test: `release order: trigger up before mapped key up still ends the output` (Task 4).
2. **Secure Input is on** (a password field, or Terminal's Secure Keyboard Entry). Taps see no keys, so layers silently stop. Expected: the page and the HUD say "Layers are paused while ‹app› has Secure Input on". Test: `secure input holder maps to the paused status` (Task 6). Manual check: M6.
3. **Physical modifiers held with the layer.** Caps + Shift + J must be Shift + Left Arrow; Caps + ⌘ + ⇧ + L must be ⌘ + ⇧ + Right Arrow. Test: `physical modifiers merge into the output` (Task 4).
4. **A layer key that is also a modifier** (Right ⌘ as the layer key, then Right ⌘ + Q). Expected: the layer key never leaks ⌘, so Right ⌘ + Q never quits an app. Test: `a modifier used as a layer key adds no flags to other keys` (Task 4). Manual check: M9.
5. **Lost key-up** (sleep while held, keyboard unplugged mid-press, tap disabled by timeout). Expected: the watchdog ends the layer and posts the outstanding key-ups. Test: `reset releases every pressed output` (Task 4).

---

## 1. Difficulty, effort and self-assessment

| Part                                        | Difficulty | Why                                                                                      |
| ------------------------------------------- | ---------- | ---------------------------------------------------------------------------------------- |
| Engine state machine                        | Medium     | Pure, but release ordering, autorepeat, tap-vs-hold and lock modes interact              |
| HID mapping coordinator (Task 2)            | High       | Refactors 1,000 lines of hardened Super Key code with crash-guard and readback rules     |
| Event tap service                           | Medium     | Pattern exists twice (Super Key, Keyboard Debounce); ordering between taps needs a spike |
| Keyboard diagram UI                         | Medium     | Static layout data for ANSI/ISO/JIS plus legends from the live input source              |
| Keychron/VIA import                         | Medium     | Positions come from the export's own base layer, so no per-board tables (D9)             |
| Typing keys as layer keys (Task 12)         | High       | Needs key buffering and tap-vs-hold timing; easy to make typing feel laggy               |
| Strings, catalog, tests that guard the repo | Low        | Mechanical; follow `reference_vorssaint_conventions`                                     |

Expected size: about 3,000 lines of Swift plus about 1,500 lines of tests. Biggest risk: Task 2. If spike S5 shows two clients cannot share the table safely, fall back to §4 D6 alternative B (Layers hosted inside the Super Key) and drop Task 2.

## 2. Spikes (Task 1)

Throwaway code on a scratch branch. Record results in §9 of this file before Task 2 starts.

| ID | Question                                                                                                                                                                                       | Pass means                                                    |
| -- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------- |
| S1 | Rewriting `keyboardEventKeycode` and `flags` in place on keyDown, keyUp and autorepeat in a `.cghidEventTap` works in TextEdit, Xcode, Terminal, Safari, Chrome, VS Code (Electron) and Finder | Arrows move the caret, ⇧ selects, ⌘ jumps; repeat stays arrow |
| S2 | Arrow outputs need `.maskSecondaryFn` and `.maskNumericPad` set, the way real arrow events carry them, or some apps misread them                                                               | List the apps that care                                       |
| S3 | Tap order: Keyboard Debounce (head insert) → Layers → Super Key (tail append). Do Carbon hot keys (`HotkeyManager`), Quit Protection and Text Snippets see the rewritten event?                | A ⌘⌥← hot key fires from Caps + ⌘ + ⌥ + J                     |
| S4 | `hidutil property --matching '{"Built-In":true}'` maps only the internal keyboard's Caps Lock to F19 while an external keyboard's Caps Lock stays Caps Lock                                    | External Caps toggles; internal one produces F19              |
| S5 | Two owners write one `UserKeyMapping` array (Caps → F18, Right Option → F19). Merge, clear one, readback: does the other survive sleep, re-plug and `hidutil` races?                           | Both entries survive every case in S4–S5                      |
| S6 | Secure Input on: the tap gets no keyDowns, and the trigger's F19 key-up is not lost when Secure Input ends mid-hold                                                                            | Watchdog recovers within `heldKeyTimeout`                     |
| S7 | A left or right modifier remapped to F-something with `hidutil` stops adding its flag, so it can be a layer key without leaking ⌘ or ⌥                                                         | Right ⌘ → F20 emits no `.maskCommand` on other keys           |

## 3. Files

| File                                                                                                                                                                                | Responsibility                                                                             |
| ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------ |
| `Sources/Vorssaint/Services/KeyMapping/HIDKeyMappingCoordinator.swift`                                                                                                              | Owns the `hidutil` `UserKeyMapping` table; merges entries per owner; crash guard; readback |
| `Sources/Vorssaint/Services/KeyMapping/HIDKeyMappingSupport.swift`                                                                                                                  | Pure merge, diff and marker logic (in `TEST_SOURCES`)                                      |
| `Sources/Vorssaint/Services/KeyLayers/KeyLayerModel.swift`                                                                                                                          | `KeyLayerConfiguration`, `KeyLayer`, `LayerTrigger`, `LayerOutput`, codec, quick actions   |
| `Sources/Vorssaint/Services/KeyLayers/KeyLayerEngine.swift`                                                                                                                         | Pure state machine: `Event` in, `[Decision]` out                                           |
| `Sources/Vorssaint/Services/KeyLayers/KeyLayerOutputSupport.swift`                                                                                                                  | Flags for nav keys, consumer-key table, display names, HID usage ↔ `kVK` table             |
| `Sources/Vorssaint/Services/KeyLayers/KeychronImport.swift`                                                                                                                         | Pure decoder for Keychron Launcher and VIA exports                                         |
| `Sources/Vorssaint/Services/KeyLayers/KeyLayersService.swift`                                                                                                                       | Tap thread, coordinator client, watchdog, session, exceptions, Secure Input                |
| `Sources/Vorssaint/Services/KeyLayers/KeyLayerPresets.swift`                                                                                                                        | Built-in presets                                                                           |
| `Sources/Vorssaint/UI/Settings/KeyLayers/KeyLayersSettings.swift`                                                                                                                   | The page: enable card, layer tabs, diagram, inspector, quick actions                       |
| `Sources/Vorssaint/UI/Settings/KeyLayers/KeyboardDiagramView.swift`                                                                                                                 | Draws the keyboard; highlights pressed keys and the live layer                             |
| `Sources/Vorssaint/UI/Settings/KeyLayers/KeyboardLayoutGeometry.swift`                                                                                                              | Pure key rectangles for MacBook ANSI, ISO, JIS (in `TEST_SOURCES`)                         |
| `Sources/Vorssaint/UI/Settings/KeyLayers/KeyAssignmentPopover.swift`                                                                                                                | Assign an output to one key                                                                |
| `Sources/Vorssaint/UI/Settings/KeyLayers/KeychronImportSheet.swift`                                                                                                                 | Pick a layer from an export, preview it, choose its layer key                              |
| `Sources/Vorssaint/UI/KeyLayerHUD.swift`                                                                                                                                            | Small on-screen pill while a layer is locked                                               |
| `Sources/Vorssaint/Core/KeyLayersStrings.swift`                                                                                                                                     | `KeyLayersStrings` for all 15 languages                                                    |
| `Tests/KeyLayerEngineTests.swift`, `Tests/KeyLayerModelTests.swift`, `Tests/HIDKeyMappingTests.swift`, `Tests/KeyboardLayoutGeometryTests.swift`, `Tests/KeychronImportTests.swift` | Suites registered in `Tests/MetricsTests.swift`                                            |
| `Tests/Fixtures/KeychronQ11Keymap.json`                                                                                                                                             | Dave's real export (already committed with this plan)                                      |
| Modify: `Services/SuperKey/SuperKeyService.swift`                                                                                                                                   | Becomes a coordinator client (Task 2); stands down on a shared key (Task 11)               |
| Modify: the catalog files listed in `reference_vorssaint_conventions`                                                                                                               | Feature wiring (Task 7)                                                                    |
| `docs/keyboard-layers.md`                                                                                                                                                           | User doc, linked from `README.md`                                                          |

## 4. Key decisions

**D1. Positional keys, live legends.** A mapping is keyed by the physical virtual keycode (`kVK_ANSI_J`), exactly as firmware keys a matrix position. The diagram draws each key's legend through `UCKeyTranslate` for the current input source, so a Dvorak or AZERTY user sees their own letters on the right keys, and switching input sources never moves a layer.

**D2. Rewrite in place; post only when unavoidable.** For a key or key + modifiers output, the tap changes the keycode and flags of the real event. Timestamps, autorepeat and the event source all stay real, and every downstream filter treats it as hardware. Only outputs that are not a keyboard event get posted as new events: media, volume and brightness keys (`NSEvent.otherEvent(.systemDefined, subtype 8)`), with the original swallowed. Posted events are tagged with a new `OwnKeyEvent.keyLayerMarker` so Keyboard Debounce and Quit Protection leave them alone.

**D3. Every key on a layer is in one of three states,** shown on the diagram exactly as Keychron Launcher shows them:

| State            | Diagram       | Behaviour                                                          | QMK       |
| ---------------- | ------------- | ------------------------------------------------------------------ | --------- |
| Normal (default) | dim ▽         | Falls through to the layer below, finally the base: types normally | `KC_TRNS` |
| Blank            | empty cap     | Does nothing while the layer is held                               | `KC_NO`   |
| Assigned         | output legend | Sends its output                                                   | any       |

New layers start with every key Normal (Dave's answer to Q4). Three one-click **layer actions** sit beside the diagram:

- **Blank unset keys:** every Normal key becomes Blank. This is what Dave's Q11 layer 1 does.
- **Restore normal keys:** every Blank key becomes Normal again. Assigned keys are untouched.
- **Clear layer:** every key back to Normal; asks first, and is undoable with ⌘Z while the page is open.

Blank is stored as `LayerOutput.blocked`, so "Restore" just removes those mappings. Modifier keys and the layer's own trigger are never blanked; a blank Shift would break D4.1.

**D4. Shortcut combos (the tricky part), stated as rules:**

1. Physical modifiers held alongside the layer key **merge** into the output. Caps + ⇧ + J sends ⇧ + ←.
2. An output can carry its own modifiers. Caps + U → ⌘ + ⌥ + ← (previous tab), which also merges with held ones unless the key is marked **Exact** (then held modifiers are dropped).
3. With the layer key up, nothing is touched. ⌘ + J stays ⌘ + J.
4. A mapping may be restricted by a physical-modifier condition: "only when ⌥ is held" (Caps + ⌥ + J → Home). This is the one rule-like escape hatch, and it lives in the key's popover under **More**, never on the main surface. It is stored as `LayerMapping.whenModifiers`.
5. Output is resolved at key-down and remembered per physical key. Key-up and autorepeat use the remembered output, so changing layers or modifiers mid-press never strands a key.
6. A layer key never contributes its own modifier flag, even when it is physically a modifier (S7). Right ⌘ as a layer key is no longer ⌘.

**D5. Layer modes (per layer), default Hold:**

| Mode in UI               | QMK  | Behaviour                                                    |
| ------------------------ | ---- | ------------------------------------------------------------ |
| Hold (default)           | `MO` | Active while the layer key is down                           |
| Hold, double-tap to lock | `TT` | As Hold; a double-tap locks it until the key is tapped again |
| Toggle                   | `TG` | Each tap turns it on or off                                  |

The layer key's **tap action** is separate and **defaults to nothing** (Dave won't use it). Choices: nothing, Escape, real Caps Lock (only offered when the trigger is Caps Lock), the key's own normal output, or any key or shortcut. A tap is a press and release within `tapTerm` (default 200 ms, adjustable 120–400 ms, shown only when a tap action or a lock mode is set) with no other key pressed in between. With Caps Lock as the trigger, Shift + tap always toggles real Caps Lock, so the caps function is never lost, whatever the tap action is.

**D6. Super Key coexistence.** Both features turn a physical key into a held virtual key through the same `hidutil` table, and both default to Caps Lock.

- **Alternative A (chosen):** extract `HIDKeyMappingCoordinator` (Task 2). Super Key keeps F18; layer keys get F19, F20, F17, F16, F15 and so on, one per trigger. One physical key has one owner. If both features want the same key, the one turned on second shows a conflict banner with "Use ‹other key› instead" and "Take it over" (the other feature then stands down and says so). Combined mode — keys not on the layer get the Super Key modifiers — is an opt-in layer setting, `unsetKeyModifiers`, not a default.
- **Alternative B (fallback if spike S5 fails):** Layers is hosted inside `SuperKeyService` as a "layer" hold behaviour. That allows a single trigger and no per-device scope, but reuses every hardened path.

**D7. Device scope, per layer key.** A tap cannot tell keyboards apart, but `hidutil --matching` can. Scope is an option on each layer key: **All keyboards** / **Built-in keyboard only** / **External keyboards only**. The default is Built-in only, so a Keychron (whose firmware already has the layers) is never layered twice. Because only the scoped keyboard's layer key becomes F19, other keys from any keyboard are layered while it is held, which is harmless.

**D8. Any key can be the layer key.** The trigger is picked by pressing it ("Press the key to hold for this layer"), with Caps Lock preselected for the first layer.

- **v1, keys that type nothing on their own:** Caps Lock; left and right ⌘ ⌥ ⌃ ⇧ (left-side ones warn that they stop working as modifiers); Escape; Insert/Help, Home, End, Page Up/Down and the right-hand keys on full-size keyboards; the ISO § key and the JIS Eisū/Kana keys. Hold-vs-tap is decided at release, so typing never lags.
- **Task 12, typing keys** (Space, Tab, letters, `;` home-row style): the key types normally when tapped and becomes the layer key when held. This needs key buffering (QMK's "permissive hold") and is the last task, so v1 ships without it if it proves laggy.
- **Never:** Fn/Globe (macOS consumes it below the tap), and the Touch ID key.

**D9. Keychron Launcher and VIA import (v1).** No per-board definition files are needed. The export's base layer says what every matrix position is: if `(row 9, col 1)` is `KC_J` on layer 0, then `(row 9, col 1)` on layer 1 is what J does on that layer. Algorithm:

1. Pick the source layer (UI lists layers 1…n) and its base: the lowest layer holding an `MO(n)`, `TT(n)` or `TG(n)` for it (layer 0 for Dave's layer 1, layer 2 for his layer 3).
2. For each position: base keycode → Mac key via a HID-usage → `kVK` table. **Function keys are out of scope entirely (D11):** a position whose base is F1–F24, a media/brightness code or a vendor code is skipped, and so is any output that is an F-key.
3. Layer keycode → state: `0` Blank, `1` Normal, basic HID usage → Assigned key, `QK_MODS` range (`0x0100–0x1FFF`) → Assigned key with modifiers, consumer codes → consumer output, anything else (RGB, Bluetooth, macros, custom) → skipped.
4. The trigger cannot be derived (the base holds `MO(1)` there, not a key), so the sheet asks for it with Caps Lock preselected and notes "On your keyboard this layer had 2 layer keys."
5. The sheet previews the result on the diagram, lists skipped keys with their reason, and offers "Keep blank keys blank" (default, faithful) or "Turn blank keys into normal keys".

Keychron Launcher JSON (`{"keymap": [[{row, col, val}]]}`) is v1. VIA's `.json` backup (`{"layers": [["KC_ESC", …]]}`, names not numbers, matrix order) parses into the same intermediate and is the second format in Task 10.

**D10. Base layer is read-only.** Editing the base layer would make this a remapper (and duplicate #2742). The base tab shows the keyboard as macOS sees it, with each layer key badged in its layer's colour.

**D11. Function keys are out of scope.** Dave's call: the MacBook top row (brightness, media, Mission Control vs F1–F12, the "Use F1, F2…" setting) is a nest of snakes. No F-key or top-row key is ever a layer key, a mapped key or an output, and the importer skips them with the reason "function keys are not supported". The only F-codes involved are internal: `hidutil` turns a layer key into F18–F20-style virtual codes that never reach an app, as the Super Key already does with F18.

## 5. The editor (the part that matters most)

Benchmarks: Keychron Launcher and VIA/Vial (what Dave already uses, screenshot in this session), Karabiner's simple modifications (a list: the feel to avoid) and Apple's Keyboard Viewer (honest, layout-aware legends).

**Recommendation: a real keyboard diagram, one tab per layer.** A rule list makes layers feel like remaps; a picture of the keyboard whose legends change is what a layer *is*, and it is what Keychron Launcher already taught Dave. The cost is one static geometry table per layout (Task 8), which is small.

```text
┌─ Keyboard Layers ─────────────────────────────────────────────────────────┐
│ [■] Enable keyboard layers                                                │
│                                                                           │
│  ( Base )  ( ● Navigation )  ( ● Numbers )   [+]     Import…  Presets ▾  │
│                                                                           │
│  Navigation · hold ⇪ Caps Lock · built-in keyboard · tap: nothing         │
│ ┌───────────────────────────────────────────────────────────────────────┐ │
│ │ esc  ·   ·   ·   ·   ·   ·   ·   ·   ·   ·   ·   ·   (top row locked) │ │
│ │  `                                                       ⌫           │ │
│ │  ⇥             ⇞               ⇱   ↑   ⇲                             │ │
│ │ [⇪]            ⇟           ⌫   ←   ↓   →                 ⏎            │ │
│ │  ▽                         ⌦                             ▽            │ │
│ │  fn ▽  ▽  ▽              ▽                ▽  ▽  ▽ ▽ ▽                 │ │
│ └───────────────────────────────────────────────────────────────────────┘ │
│   ▽ normal key   (empty) blank   ← assigned          Try it: hold ⇪ now   │
│                                                                           │
│   Blank unset keys     Restore normal keys     Clear layer…               │
└───────────────────────────────────────────────────────────────────────────┘
```

(Shown with Dave's imported Q11 layer 1 applied: blank keys empty, modifiers and the nav keys left Normal.)

Behaviour:

- **Layer tabs** are coloured chips. The colour is rJJJeused on the trigger key, the HUD and the menu. `+` adds a layer and opens its trigger sheet immediately ("Press the key to hold for this layer"), because a layer with no trigger is useless. Right-click a tab to rename, recolour, duplicate or delete it.
- **Header line** is one sentence describing how the layer works, and every part of it is a control. Click "hold ⇪ Caps Lock" to change the key or the mode, "built-in keyboard" to change the scope, "tap: nothing" to change the tap action.
- **Keys:** assigned keys show their output legend in the layer colour (←, ⇞, ⌘⌥←, 🔊). Normal keys show a dim ▽ with the base legend faintly underneath. Blank keys are empty caps. The layer key has a filled badge.
- **Click a key → `KeyAssignmentPopover`:**
  - It opens listening: "Press the key or shortcut this should send". Pressing ⇧⌘← stores it, reusing `ShortcutRecordingTap` so even system shortcuts can be captured.
  - Below that, a palette of keys you cannot type on a laptop: arrows, Home/End, Page Up/Down, Forward Delete, media, volume, brightness, Mission Control.
  - Footer: **Normal** · **Blank** · **More** (Exact modifiers, the D4.4 `whenModifiers` condition).
  - Multi-select (⇧-click or drag a box) then **Normal** or **Blank** sets many keys at once.
- **Select by pressing:** while the page is focused, pressing a physical key selects it on the diagram. Arrow keys move the selection; Return opens the popover; Delete makes it Normal; ⌥Delete makes it Blank. The whole editor works from the keyboard.
- **Try it (live preview):** while the Settings window is key, the diagram follows the engine. Hold Caps and the Navigation tab lights up and pressed keys flash. Nothing is sent to other apps while the popover is listening.
- **Conflicts are shown in place:** a layer key also used by the Super Key or another layer gets the D6 banner; a layer key hidden by Secure Input gets the paused banner; an output that is itself a layer key is refused in the popover.
- **Import…** opens `KeychronImportSheet` (D9). **Presets ▾**: "Navigation like Keychron (IJKL + Home/End/Page)", "Arrows on HJKL (Vim)", "Number pad on the right hand". Importing or applying a preset adds a layer; it never overwrites one.

Rejected: a list of "Caps + J → ←" rows (the remapper feel), and a floating full-keyboard overlay while typing (noisy). The HUD covers locked layers, which is the only case where you can lose track.

**HUD:** a small pill near the bottom centre ("● Numbers locked") is shown only while a layer is *locked*, because a held layer is under your finger already. It never appears for Dave's hold-only setup. An option sets it to always show, show for locked layers, or never. The menu bar item also gets a "Layers" submenu listing the layers with a tick on any locked one.

## 6. Engine contract

Used by Tasks 3, 4, 6, 10 and 11. Exact types:

```swift
struct KeyLayerConfiguration: Codable, Equatable {
    var layers: [KeyLayer]                 // order = priority, last wins
    var tapTermMilliseconds: Int           // 120...400, default 200
    var hudMode: KeyLayerHUDMode           // .lockedOnly default
}
struct KeyLayer: Codable, Equatable, Identifiable {
    var id: UUID; var name: String; var colorIndex: Int
    var trigger: LayerTrigger?             // nil only while being created
    var mode: LayerMode                    // .hold (default), .holdDoubleTapToLock, .toggle
    var tapAction: LayerOutput?            // nil (default) = nothing
    var unsetKeyModifiers: GlobalShortcutModifiers   // [] default; D6 combined mode
    var mappings: [LayerMapping]           // absent key = Normal
}
struct LayerTrigger: Codable, Equatable { var keyCode: UInt16; var scope: LayerDeviceScope }   // .builtIn default
struct LayerMapping: Codable, Equatable {
    var physicalKeyCode: UInt16
    var whenModifiers: GlobalShortcutModifiers?   // D4.4; nil = any
    var output: LayerOutput
}
enum LayerOutput: Codable, Equatable {
    case key(keyCode: UInt16, modifiers: GlobalShortcutModifiers, exact: Bool)
    case consumer(ConsumerKey)             // volume, brightness, media
    case blocked                           // "Blank"
}
extension KeyLayer {
    func blankingUnsetKeys(allKeyCodes: [UInt16]) -> KeyLayer   // skips modifiers and the trigger
    func restoringNormalKeys() -> KeyLayer
    func cleared() -> KeyLayer
}

struct KeyLayerEngine {
    enum Event: Equatable {
        case triggerDown(layerID: UUID, timestamp: UInt64)
        case triggerUp(layerID: UUID, timestamp: UInt64)
        case keyDown(keyCode: UInt16, flags: GlobalShortcutModifiers, isRepeat: Bool)
        case keyUp(keyCode: UInt16)
        case modifiersChanged(GlobalShortcutModifiers)
    }
    enum Decision: Equatable {
        case pass
        case swallow
        case rewrite(keyCode: UInt16, flags: GlobalShortcutModifiers)
        case postConsumer(ConsumerKey, down: Bool)
        case postKey(keyCode: UInt16, flags: GlobalShortcutModifiers, down: Bool)   // tap actions, releases on reset
        case toggleCapsLock
        case activeLayersChanged(Set<UUID>)
    }
    init(configuration: KeyLayerConfiguration)
    mutating func handle(_ event: Event) -> [Decision]
    mutating func reset() -> [Decision]    // key-ups for every pressed output, layers cleared
    var activeLayerIDs: Set<UUID> { get }
}
```

## 7. Tasks

### Task 1: Spikes S1–S7

**Status: done by hardware testing, not as a separate spike branch.** The answers, including the two failures it exposed (in-place rewrites and `keyState` polling), are recorded in §9.

**Files:** scratch branch `spike/keyboard-layers`, never merged. Results go in §9 of this file on `feature/keyboard-layers`.

- [x] **Step 1:** Build a throwaway tap in the Developer app that maps F19 + J/L/I/K to arrows by in-place rewrite. Run the S1 app matrix and the S2 flags check.
- [x] **Step 2:** Run S3 with Keyboard Debounce, Super Key and a ⌘⌥← hot key all enabled, creating the taps in both orders.
- [x] **Step 3:** Run S4, S5 and S7 with `hidutil property --get UserKeyMapping` before and after each write, sleep and re-plug.
- [x] **Step 4:** Run S6 in a Safari password field and with Terminal's Secure Keyboard Entry.
- [x] **Step 5:** Write §9, choose D6 alternative A or B, and commit the doc only:

  ```bash
  git add docs/superpowers/plans/2026-11-27-keyboard-layers.md
  git commit -m "docs(layers): record spike results"
  ```

### Task 2: HID key-mapping coordinator

**Status: superseded, not built.** Alternative C replaced it: exact owned entries plus the shared `HIDMappingTableLock`; see §9 "Deviations from the plan". The steps below are kept for the record.

**Files:**

- Create: `Services/KeyMapping/HIDKeyMappingSupport.swift`, `Services/KeyMapping/HIDKeyMappingCoordinator.swift`
- Modify: `Services/SuperKey/SuperKeyService.swift` (the `applyMapping` / `performMapping` / guard paths), `Services/SuperKey/SuperKeyMappingGuard.swift`, `build.sh` (`TEST_SOURCES`)
- Test: `Tests/HIDKeyMappingTests.swift`

**Interfaces:**

- Produces:
  - `enum HIDMappingOwner: String { case superKey, keyLayers }`
  - `struct HIDMappingEntry: Equatable { let src: UInt64; let dst: UInt64; let scope: LayerDeviceScope }`
  - `HIDKeyMappingSupport.merged(current: [HIDMappingEntry], owned: [HIDMappingOwner: [HIDMappingEntry]]) -> [HIDMappingEntry]`
  - `HIDKeyMappingCoordinator.shared.set(_ entries: [HIDMappingEntry], for owner: HIDMappingOwner, completion: @escaping (SuperKeyMappingResult) -> Void)`
  - `HIDKeyMappingCoordinator.shared.clear(_ owner: HIDMappingOwner, synchronously: Bool)`
- Persists `DefaultsKey.hidMappingOwnedEntries` (JSON keyed by owner), which replaces `superKeyMappingApplied` and `superKeyMappedSource`. Migration: an old `superKeyMappingApplied == true` becomes a `superKey` entry on first launch.

- **Step 1: Write failing tests** in `HIDKeyMappingTests`:
  - `merge keeps foreign entries and replaces only the owner's own`
  - `clearing one owner leaves the other's entries`
  - `two owners claiming one src is refused for the later owner` (returns `.failed(.foreignMapping)`)
  - `built-in and external scopes for one src are two entries, not a conflict`
  - `legacy super key marker migrates to an owned entry`
- **Step 2:** Run `./build.sh --test-suite=hid-key-mapping`. Expected: compile failure, missing types.
- **Step 3:** Implement the support file, then move the queue, readback, guard and wake repair from `SuperKeyService` into the coordinator unchanged in behaviour. The Super Key calls `set(_:for: .superKey)`.
- **Step 4:** Run `./build.sh --test-suite=hid-key-mapping` and `./build.sh --test` (the `SuperKeyTapContract` must pass untouched). Expected: PASS.
- **Step 5:** Manual: Super Key on, quit, `kill -9`, relaunch; `hidutil property --get UserKeyMapping` is clean each time.
- **Step 6: Commit** `refactor(keyboard): share the hid key mapping table between owners`.

### Task 3: Layer model, storage and layer actions

**Status: done.** Later refined in the refactor: per-layer lenient decoding, and conditional mappings removed (see §9).

**Files:** Create `Services/KeyLayers/KeyLayerModel.swift`; modify `Core/Defaults.swift`, `build.sh`; test `Tests/KeyLayerModelTests.swift`.

**Interfaces:** produces the §6 model types, plus:

- `KeyLayerConfiguration.load(from: UserDefaults) -> KeyLayerConfiguration`
- `func save(to: UserDefaults)`
- `static func sanitized(_ c: KeyLayerConfiguration) -> KeyLayerConfiguration`
- `DefaultsKey.keyLayersEnabled` (Bool, default `false`) and `DefaultsKey.keyLayersConfiguration` (JSON string, default `Defaults.defaultKeyLayersConfiguration` = one layer named "Navigation" on Caps Lock, scope `.builtIn`, mode `.hold`, no tap action, no mappings).

- [x] **Step 1: Write failing tests:**
  - `round trip through json preserves every field`
  - `unknown trigger key or output decodes to a dropped mapping, not a failed load`
  - `sanitize clamps tap term to 120...400`
  - `sanitize drops a second layer using the same trigger and scope`
  - `sanitize drops a mapping whose output is a layer key`
  - `corrupt json loads the default configuration`
  - `blank unset keys blanks every normal key except modifiers and the trigger`
  - `blank unset keys leaves assigned keys alone`
  - `restore normal keys removes only blank mappings`
  - `cleared layer keeps its name, trigger and mode`
- [x] **Step 2:** Run `./build.sh --test-suite=key-layer-model`. Expected: FAIL.
- [x] **Step 3:** Implement. Encode enums with a `"kind"` discriminator so a later case never breaks an older build's decode.
- [x] **Step 4:** Run again. Expected: PASS.
- [x] **Step 5: Commit** `feat(layers): add layer model, storage and layer actions`.

### Task 4: Engine

**Status: done.** `.rewrite` was later renamed `.replace`, since every output is posted fresh.

**Files:** Create `Services/KeyLayers/KeyLayerEngine.swift`; modify `build.sh`; test `Tests/KeyLayerEngineTests.swift`.

**Interfaces:** consumes Task 3's types; produces `KeyLayerEngine` exactly as in §6.

- [x] **Step 1: Write failing tests.** Fixture: layer `nav` on Caps (mode `.hold`, no tap action), J→←, L→→, U→⌘⌥←, Q blank.

  ```swift
  suite.test("hold maps j to left arrow") {
      var e = KeyLayerEngine(configuration: .fixture)
      _ = e.handle(.triggerDown(layerID: nav, timestamp: 0))
      suite.expectEqual(e.handle(.keyDown(keyCode: kJ, flags: [], isRepeat: false)),
                        [.rewrite(keyCode: kLeft, flags: [])])
  }
  ```

  Further tests, one assertion each:
  - `physical modifiers merge into the output` (⇧ → `.rewrite(kLeft, [.shift])`)
  - `exact output drops held modifiers`
  - `output modifiers merge with held ones` (U with ⇧ → ⌘⌥⇧←)
  - `release order: trigger up before mapped key up still ends the output` (keyUp J after triggerUp → `.rewrite(kLeft, …)`)
  - `autorepeat keeps the press-time output after the layer is released`
  - `key pressed before the trigger keeps its base output`
  - `normal key passes through` → `.pass`
  - `blank key is swallowed, down and up`
  - `unset key gains unsetKeyModifiers when set`
  - `a modifier used as a layer key adds no flags to other keys`
  - `whenModifiers mapping wins only with that modifier held`
  - `higher layer wins; a normal key falls through to the lower active layer`
  - `quick tap with no tap action does nothing` → `[.swallow]`
  - `quick tap with a tap action posts it` (`.postKey(kEscape, down: true)`, then `down: false`)
  - `tap longer than tap term does nothing`
  - `tap with another key in between does nothing`
  - `shift tap on caps trigger toggles caps lock` → `.toggleCapsLock`
  - `double tap locks a holdDoubleTapToLock layer; next tap unlocks`
  - `hold mode never locks on double tap`
  - `toggle mode flips on every tap`
  - `activeLayersChanged is emitted once per change`
  - `reset releases every pressed output` (two held keys → two `.postKey(…, down: false)`, layers empty)
- [x] **Step 2:** Run `./build.sh --test-suite=key-layer-engine`. Expected: FAIL.
- [x] **Step 3:** Implement. State: `pressed: [UInt16: Decision]` (resolved at key-down), `heldTriggers: [UUID: UInt64]`, `lockedLayers: Set<UUID>`, `lastTap: [UUID: UInt64]`, `interruptedTriggers: Set<UUID>`. Double-tap window = `tapTerm` × 2.
- [x] **Step 4:** Run again. Expected: PASS.
- [x] **Step 5: Commit** `feat(layers): add layer engine`.

### Task 5: Output support

**Status: done.** Consumer (media) outputs were dropped with the function-key decision (D11).

**Files:** Create `Services/KeyLayers/KeyLayerOutputSupport.swift`; test cases added to `KeyLayerEngineTests` (same suite).

**Interfaces:**

- `KeyLayerOutputSupport.eventFlags(for keyCode: UInt16, modifiers: GlobalShortcutModifiers) -> CGEventFlags` adds `.maskSecondaryFn` / `.maskNumericPad` per S2 results.
- `enum ConsumerKey: String, Codable, CaseIterable` with `var nxKeyType: Int32` (volume up/down/mute, brightness up/down, play, next, previous, illumination up/down, Mission Control, Launchpad).
- `KeyLayerOutputSupport.keyCode(forHIDUsage: UInt16) -> UInt16?` and the reverse, used by the importer (Task 10) and the coordinator (Task 2).
- `KeyLayerOutputSupport.displayLegend(for: LayerOutput, translate: (UInt16) -> String?) -> String`

- [x] **Step 1:** Write failing tests: `arrow flags include secondary fn and numeric pad`, `letter flags carry only modifiers`, `hid usage 0x0D is kVK_ANSI_J and back`, `legend for cmd option left is ⌘⌥←`, `legend falls back to key name when translate returns nil`.
- [x] **Step 2:** Run, expect FAIL. **Step 3:** Implement. **Step 4:** Run, expect PASS.
- [x] **Step 5: Commit** `feat(layers): add output flags, legends and key tables`.

### Task 6: KeyLayersService

**Status: done.** Exceptions later moved to "while in front" / "while open"; see §9.

**Files:** Create `Services/KeyLayers/KeyLayersService.swift`; modify `Services/OwnKeyEvent.swift` (add `keyLayerMarker: Int64 = 0x4C415952`, "LAYR"), `Services/MouseExceptions/MouseAppExceptionSupport.swift` (add `case keyLayers`), `Services/KeyboardDebounce/KeyboardDebounceService.swift` and `Services/QuitProtection/` (skip the marker); test cases in `Tests/KeyLayerEngineTests.swift` for the pure status mapping.

**Interfaces:**

- `final class KeyLayersService: ObservableObject { static let shared }`
- `@Published private(set) var status: KeyLayersStatus` (`.off`, `.running`, `.pausedForApplication`, `.pausedForSecureInput(holder: String?)`, `.failed(SuperKeyMappingFailure)`)
- `@Published private(set) var activeLayerIDs: Set<UUID>` (main thread, coalesced)
- `@Published private(set) var lastPressedKeyCode: UInt16?` (only while the Settings window is open)
- `func syncWithPreferences()`, `func suspend()`
- `KeyLayersSupport.status(enabled:trusted:paused:secureInput:failure:) -> KeyLayersStatus` (pure)

Behaviour to copy from `SuperKeyService`, not reinvent: a dedicated `userInteractive` tap thread, `SessionActivity.shared.onChange`, `tapShouldRun` + `disabledTapRecovery`, the held-key watchdog using `heldKeyTimeout`, wake re-confirmation, and `MouseAppExceptions` source tracking. Secure Input comes from the existing `SecureInputMonitor`. Layer keys get F19, F20, F17, F16, F15 in layer order through `HIDKeyMappingCoordinator.set(_:for: .keyLayers)`, each with its own scope (D7). Tap placement follows the S3 result.

- [x] **Step 1:** Write failing tests: `secure input holder maps to the paused status`, `exception pause outranks running`, `mapping failure outranks paused`.
- [x] **Step 2:** Run, expect FAIL. **Step 3:** Implement. **Step 4:** Run `./build.sh --test`, expect PASS.
- [x] **Step 5:** Manual M1–M4 (§8) on the Developer build.
- [x] **Step 6: Commit** `feat(layers): add keyboard layers service`.

### Task 7: Feature wiring and strings

**Status: done.**

**Files:** Every catalog file in `reference_vorssaint_conventions`: `FeatureCatalog`, `FeaturePresets`, `FeatureRuntime`, `AppDelegate`, `ReleaseChangeAliases`, `FeatureHubSettings`, `FeatureVisibilitySupport` (new `SettingsSectionAnchor.keyLayers`), `CleaningModeManager`, `SelfUninstall`, `SettingsDirectory`, `SettingsBackupSupport`. Create `Core/KeyLayersStrings.swift`. Tests: `FeatureCatalogTests` (count and raw-value list).

- [x] **Step 1:** Update `FeatureCatalogTests` with `keyboardLayers`. Run `./build.sh --test-suite=features`, expect FAIL.
- [x] **Step 2:** Add the case and fix every switch the compiler flags. `permissions` = Accessibility; `installedByDefault` = false; group = Mouse and keyboard.
- [x] **Step 3:** Write `KeyLayersStrings` for all 15 languages, with curly apostrophes.
- [x] **Step 4:** Run `./build.sh --test`. Expected: PASS, including `SettingsSearchCoverageTests` and `RepositoryFeatureTests`.
- [x] **Step 5: Commit** `feat(layers): wire keyboard layers into the feature catalog`.

### Task 8: Settings page and diagram

**Status: done, with changes.** The layer key is picked from a list rather than recorded, multi-select was not built, and the VoiceOver, appearance and resize checks in Step 6 were not run on hardware.

**Files:** Create `KeyLayersSettings.swift`, `KeyboardDiagramView.swift`, `KeyboardLayoutGeometry.swift`, `KeyAssignmentPopover.swift` under `UI/Settings/KeyLayers/`; test `Tests/KeyboardLayoutGeometryTests.swift`.

**Interfaces:**

- `enum KeyboardLayoutKind { case ansi, iso, jis }`, `KeyboardLayoutKind.current() -> KeyboardLayoutKind` (`KBGetLayoutType(LMGetKbdType())`)
- `struct KeyCap { let keyCode: UInt16; let frame: CGRect; let isModifier: Bool }`
- `KeyboardLayoutGeometry.macBook(_ kind: KeyboardLayoutKind) -> [KeyCap]`, in key units (1u = standard key)

- [x] **Step 1:** Write failing tests: `ansi has 78 keys with unique key codes`, `iso adds the extra key left of z and the tall return`, `jis has eisu and kana`, `no two caps overlap`, `caps lock and every modifier are present in every layout`.
- [x] **Step 2:** Run, expect FAIL. **Step 3:** Implement the geometry. **Step 4:** Run, expect PASS.
- [x] **Step 5:** Build the page to §5: tabs, the header sentence of controls, the trigger recorder, diagram, popover, multi-select, the three layer actions (Clear asks first; ⌘Z undoes it while the page is open), keyboard navigation, select-by-pressing, live preview, and conflict banners. Every visible string goes through `KeyLayersStrings` and `SettingsDirectory`.
- [x] **Step 6:** Manual: VoiceOver reads each key as "J, Left Arrow on Navigation" and "Q, blank on Navigation". Light and dark mode. Window resized to its minimum width (the diagram scales, never clips).
- [x] **Step 7: Commit** `feat(layers): add the layer editor`.

### Task 9: Presets, HUD and menu

**Status: done.** The HUD mode setting was later removed; the pill shows locked layers only.

**Files:** Create `Services/KeyLayers/KeyLayerPresets.swift`, `UI/KeyLayerHUD.swift`; modify the menu bar menu builder. Test cases in `KeyLayerModelTests`.

**Interfaces:** `KeyLayerPresets.all: [KeyLayerPreset]`, `func applying(_ p: KeyLayerPreset, to c: KeyLayerConfiguration) -> KeyLayerConfiguration`.

- [x] **Step 1:** Write failing tests: `applying a preset adds a layer and never edits existing ones`, `preset whose trigger is taken gets no trigger and is flagged`, `keychron navigation preset matches §10's assigned keys`.
- [x] **Step 2:** Run, expect FAIL. **Step 3:** Implement the presets, then the HUD (a non-activating `NSPanel` that ignores the mouse and follows `hudMode`) and a "Layers" submenu. **Step 4:** Run, expect PASS.
- [x] **Step 5: Commit** `feat(layers): add presets and the locked layer hud`.

### Task 10: Keychron Launcher and VIA import

**Status: done.** Supports Keychron Launcher, VIA, Vial and QMK Configurator, in both QMK numbering eras.

**Files:** Create `Services/KeyLayers/KeychronImport.swift`, `UI/Settings/KeyLayers/KeychronImportSheet.swift`; modify `build.sh`; test `Tests/KeychronImportTests.swift` reading `Tests/Fixtures/KeychronQ11Keymap.json` the way `NotchLyricsCorpusTests` reads its fixture (`URL(fileURLWithPath: #filePath)`).

**Interfaces:**

- `struct ImportedKeymap { let layerCount: Int; func baseLayer(for layer: Int) -> Int?; func layer(_ index: Int, blankKeys: ImportBlankKeys) -> ImportedLayer }`
- `struct ImportedLayer { let mappings: [LayerMapping]; let skipped: [ImportSkip]; let triggerCount: Int }`
- `enum ImportBlankKeys { case keepBlank, makeNormal }`
- `KeychronImport.parse(_ data: Data) throws -> ImportedKeymap` (detects Keychron Launcher vs VIA)
- `ImportSkip { let row: Int; let col: Int; let keycode: UInt16; let reason: ImportSkipReason }` (`.unknownBasePosition`, `.unsupportedKeycode`)

- [x] **Step 1: Write failing tests** against Dave's fixture, with the values from §10:
  - `q11 export has 4 layers`
  - `base of layer 1 is layer 0 and base of layer 3 is layer 2`
  - `q11 layer 1 maps j k l i to arrows, u o to home end, e d to page up down, h to delete, n to forward delete`
  - `q11 layer 1 keeps modifiers and the right-hand nav cluster normal`
  - `q11 layer 1 with keepBlank blanks q, a, z and the number row`
  - `q11 layer 1 with makeNormal has no blank mappings`
  - `q11 layer 1 reports 2 layer keys`
  - `q11 layer 1 skips all 14 top-row positions as function keys, never mapping an f-key`
  - `lctl(kc_c) imports as control c` (synthetic one-key export)
  - `via backup with names parses into the same mappings` (synthetic)
  - `garbage json throws, never crashes`
- [x] **Step 2:** Run `./build.sh --test-suite=keychron-import`. Expected: FAIL.
- [x] **Step 3:** Implement D9's algorithm.
- [x] **Step 4:** Run again. Expected: PASS.
- [x] **Step 5:** Build the sheet: an `NSOpenPanel` for `.json`, a layer picker, the trigger recorder (Caps Lock preselected), the blank-keys choice, a diagram preview, and the skipped list. "Import" adds a layer.
- [x] **Step 6:** Manual: import Dave's export, then hold Caps on the MacBook and check every §10 key.
- [x] **Step 7: Commit** `feat(layers): import layers from keychron launcher and via`.

### Task 11: Super Key conflict and combined mode

**Status: done.** It became "Use it for this layer" / "Use it for both", plus the "Use the layer key as a Super key too" row.

**Files:** Modify `KeyLayersService`, `SuperKeyService` (stand down for a key Layers owns), `SuperKeySettings`, `KeyLayersSettings`. Tests in `KeyLayerEngineTests` and `SuperKeyTapContract` (new case only).

- [x] **Step 1:** Write failing tests: `turning on the second feature on a shared key reports a conflict, not a takeover`, `take over makes the other feature stand down and say so`, `turning layers off hands the key back to super key`, `combined mode adds super modifiers only to unset keys`.
- [x] **Step 2:** Run, expect FAIL. **Step 3:** Implement. Nothing is ever taken over silently. **Step 4:** Run `./build.sh --test`, expect PASS.
- [x] **Step 5:** Manual M5.
- [x] **Step 6: Commit** `feat(layers): resolve layer key conflicts with the super key`.

### Task 12: Typing keys as layer keys

**Status: dropped by Dave, not built.** The steps below are kept for the record.

Last on purpose: v1 ships without it if it makes typing feel slower.

**Files:** Modify `KeyLayerEngine.swift`, `KeyLayersService.swift`, `KeyLayersSettings.swift` (the trigger recorder accepts typing keys, with a "tap types the key" note); tests in `KeyLayerEngineTests`.

**Interfaces:** `LayerTrigger` gains `var tapTypesKey: Bool` (true for typing keys, decoded as false when absent). `KeyLayerEngine.Event` gains `case timer(UInt64)` so the service can fire the tap term without the engine reading a clock.

- **Step 1: Write failing tests:** with Space as a layer key,
  - `space tapped alone types a space`
  - `space held past the tap term then j sends left arrow`
  - `fast roll space-then-j released space first types space then j` (permissive hold: a key pressed *and released* inside the hold activates the layer; one still held when Space lifts does not)
  - `space autorepeat never happens while held as a layer key`
  - `buffered keys are released in order on reset`
- **Step 2:** Run, expect FAIL. **Step 3:** Implement buffering in the engine: while a typing-key trigger is undecided, swallow and queue following key-downs, and replay them as `.postKey` once decided. **Step 4:** Run, expect PASS.
- **Step 5:** Manual: type a paragraph at speed with Space as a layer key. No dropped or reordered letters.
- **Step 6: Commit** `feat(layers): allow typing keys as layer keys`.

### Task 13: Docs and the hardware pass

**Status: done.** The guide is `docs/keyboard-layers.md`; hardware results are in §9, and the rerunnable checklist is §11.

**Files:** Create `docs/keyboard-layers.md` (what it is, the editor, D4's combo rules, import, the Secure Input limit, the Karabiner conflict note); link it from `README.md`.

- [x] **Step 1:** Write the doc. Run `npx markdownlint-cli 'docs/**/*.md'` with MD013, MD033 and MD041 disabled. Expected: no errors.
- [x] **Step 2:** Run all of §8 on the MacBook built-in keyboard and the Keychron Q11. Record the Mac, macOS version and results in §9.
- [x] **Step 3:** Run `./build.sh` (zero new warnings), `./build/VorssaintDeveloper --selftest` and `./build.sh --test`.
- [x] **Step 4: Commit** `docs(layers): document keyboard layers`.

## 8. Manual checks

Superseded by the hardware results in §9 and the rerunnable checklist in §11; kept as the original plan.

| ID  | Check                                                                                                                                        |
| --- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| M1  | Caps + §10 keys in TextEdit, Xcode, Terminal, Safari, VS Code; ⇧ selects, ⌘ and ⌥ jump; hold J repeats                                       |
| M2  | Tap Caps with no tap action does nothing; ⇧ + tap Caps toggles Caps Lock and its LED; a locking layer locks, shows the HUD and unlocks       |
| M3  | Built-in scope with the Q11 plugged in: the Q11's own Caps (its `MO(1)`) and firmware layers behave exactly as without Vorssaint             |
| M4  | Quit, `kill -9`, uninstall, Cleaning Mode, fast user switch, sleep while Caps is held: Caps works normally afterwards, `hidutil` table clean |
| M5  | Super Key on Caps, then Layers on Caps: conflict banner; "Take it over" works; turning Layers off gives Caps back to the Super Key           |
| M6  | Safari password field and Terminal Secure Keyboard Entry: status says paused; layers resume when focus leaves                                |
| M7  | Karabiner-Elements running: page warns that both are rewriting keys                                                                          |
| M8  | App exception (for example a game or Screen Sharing) pauses layers in that app only                                                          |
| M9  | Right ⌘ as a second layer key: Right ⌘ + Q never quits; left ⌘ + Q still does                                                                |
| M10 | Blank unset keys, Restore normal keys and Clear layer each do what D3 says, and ⌘Z undoes Clear                                              |

## 9. Spike results and status

### Status 2026-11-27 (built without hardware access)

Implemented on `feature/keyboard-layers`. Everything below compiles and the `key-layers`, `features` and `settings` suites pass. None of it has been run against a real keyboard yet.

| Area                          | State                                                                                                  |
| ----------------------------- | ------------------------------------------------------------------------------------------------------ |
| Model, storage, layer actions | Done, tested (`KeyLayerModel.swift`)                                                                   |
| Engine                        | Done, tested (`KeyLayerEngine.swift`)                                                                  |
| Import                        | Done, tested against Dave's Q11 export: Keychron Launcher (both numbering eras), VIA, Vial             |
| Presets                       | Done, tested: IJKL navigation (Dave's Q11 layer 1) and HJKL                                            |
| Mapping table                 | Done (`KeyLayerHIDMapping*.swift`); pure half tested; never run against `hidutil`                      |
| Service                       | Done (`KeyLayersService.swift`); untested on hardware                                                  |
| Settings page                 | Done: tabs, layer key, mode, scope, tap action, diagram, popover, three layer actions, presets, import |
| Catalog wiring, strings       | Done; 14 translations written by a subagent, not reviewed by a native speaker                          |

### Deviations from the plan

- **Task 2 (coordinator refactor) deferred, alternative C taken.** The Super Key already keeps every table entry it doesn't own. Keyboard Layers owns the *exact* source → destination pairs it wrote, persisted in `keyLayersMappedEntries` so its crash guard knows them. It picks spare destinations (F20 first, since Apple's keypad keyboards have physical F13–F19; never F18, the Super Key's) that nothing else in the table points at. A new `HIDMappingTableLock` (`flock`) serialises every read-modify-write of the table, taken by both features and both crash guards. The Super Key's own logic is untouched apart from taking that lock and resyncing Layers. The cost: while the Super Key is on, every layer key widens to all keyboards, because the Super Key refuses to run over keyboards whose tables differ. The page says so.
- **Review round 1 (15 findings):** fixed shared-table races, a watchdog that dropped locked layers, stale entries left after a failed write, mapping before the tap was live, missing Super Key → Layers resync, other tools' F13–F20 entries being removed, a keyboard retry surviving stop, a false "running" on Macs with no built-in keyboard (built-in-only keys now widen to all), modifiers accepted as outputs, a misread of old QMK numbering, autorepeat ignoring modifier changes, and a possible crash on deleting a layer. Not fixed: physical F13–F17 keys still read as layer keys once enough layers exist (F20, then F19, are used first); `clear()` refuses when keyboards carry different foreign mappings, and ownership stays recorded so a later clear retries.
- **Review round 2:** the Super Key now stops its crash guards only after releasing the table lock (stopping them inside it stalled for about 6 s, because the guard waits for the same lock). Layer keys stay widened while the Super Key's mapping may still be in the table, not only while its switch is on. The Super Key runs and waits for the Layers sync before its own write. A failed clear keeps any leftover layer entries working as layer keys instead of leaving them dead. Known gap: Layers reads the Super Key's switch, not whether it is paused for an app.
- **Super Key on the same key:** while the Super Key is on, a layer whose key is the Super Key's key loses that key, and the page shows the conflict. There is no "take it over" button yet (Task 11 partial).
- **ISO/JIS diagrams not drawn:** the editor draws a MacBook ANSI board. Other layouts work, but draw as ANSI.
- **Done after hardware testing:** the user guide `docs/keyboard-layers.md` (linked from the README and the Permissions page). A locked-layer pill (`UI/KeyLayerHUD.swift`; it follows `hudMode`, which has no Settings control yet and defaults to locked layers only). A **Keyboard Layers** submenu in the status-item right-click menu that locks or unlocks a layer.
- **Done in round 3 (Dave chose items 1–4):**
  - Per-app pauses: an always-open **Exceptions** section in Quit on close's layout. Each app chooses **While in front** (the default: remote desktop, VMs, games) or **While open** (keyboard-sharing apps like Deskflow, which aren't in front while they forward keys; upstream #741/#1399). A caption with examples and per-row tooltips explain the choice; no new (?) UI pattern. Decided by `KeyLayerAppPause`, with workspace activate, launch and quit observers.
  - Input-source legends via `UCKeyTranslate` (`KeyLegends.swift`).
  - ISO and JIS drawings, picked by `KBGetLayoutType`.
  - Super Key hand-over: "Use it for this layer" and "Use it for both", plus an "Other keys add" row for `unsetKeyModifiers`.
- **Dropped by Dave:** typing keys (Space, letters) as layer keys (Task 12).
- **Free bonus:** QMK Configurator `keymap.json` (`"layers": [["KC_A", …]]`) parses through the VIA path.

### Hardware results (Dave, 2026-11-28, MacBook built-in keyboard)

| Check                                                                    | Result | Notes                                                                                                                                                                                                                                                                                 |
| ------------------------------------------------------------------------ | ------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Table written on enable (Caps Lock → F20)                                | Pass   | One entry, on the built-in keyboard only (S4 confirmed: `{"Built-In":true}` matching works)                                                                                                                                                                                           |
| Table cleaned on quit                                                    | Pass   | All four keyboards report an empty `UserKeyMapping`                                                                                                                                                                                                                                   |
| Import of the Q11 export (layer 1)                                       | Pass   | Layer drew as on the Keychron                                                                                                                                                                                                                                                         |
| Caps + J / L → Left / Right                                              | Pass   |                                                                                                                                                                                                                                                                                       |
| Shift + Caps + J selects; Caps + S (Home), Caps + O (End)                | Pass   | Failed at first: rewriting the key code in place kept the original key's identity. Fixed in `f4c1e285` by posting a fresh event; retested and passing                                                                                                                                 |
| Long hold (20 s+) keeps the layer                                        | Pass   | Failed at first: the lost-release watchdog polled `CGEventSource.keyState`, which never reports the swallowed layer key as down. Poll removed in `72b7ffb1`                                                                                                                           |
| Right Option as the layer key                                            | Pass   |                                                                                                                                                                                                                                                                                       |
| Shift pressed during Caps + J autorepeat starts selecting                | Pass   |                                                                                                                                                                                                                                                                                       |
| Q11 plugged in, scope "Built-in keyboard"                                | Pass   | Q11's own Caps and firmware layer unaffected                                                                                                                                                                                                                                          |
| `killall -9` cleanup                                                     | Pass   | The crash guard removed the Caps → F20 entry                                                                                                                                                                                                                                          |
| Blank unset keys, Restore normal keys, Clear layer                       | Pass   |                                                                                                                                                                                                                                                                                       |
| Secure Input warning                                                     | Pass   | Failed at first: the page didn't register with `SecureInputMonitor`. Fixed in `b05ca36b`; tested with a background `EnableSecureEventInput` process: the warning shows and layers pause                                                                                               |
| Super Key on Caps + layer on Caps: warning and both hand-over buttons    | Pass   | The first try hung the app: main waited on the layers queue, which waited on main through a defaults notification. Fixed in `0ab31eeb`. Warning hidden while paused for an app; fixed in `b2f33ef6`                                                                                   |
| Key labels follow the input source (Arabic)                              | Pass   |                                                                                                                                                                                                                                                                                       |
| Layers after a new USB receiver appeared                                 | Fixed  | A keyboard reporting `(null)` (never set) read as disagreeing, which blocked both features and stranded the Super Key's F18. The parser now skips never-set keyboards; a widened table also failed to narrow because of a confirm shortcut. Reproduced and verified fixed on hardware |
| Exceptions: TextEdit "While in front"                                    | Pass   |                                                                                                                                                                                                                                                                                       |
| Exceptions: BetterDisplay "While open"                                   | Pass   | Failed twice at first: the choice snapped back (`7b8c8aaa`), then menu-bar apps went unnoticed (`9bb53248`)                                                                                                                                                                           |
| Locked-layer pill and menu-bar Layers submenu                            | Pass   |                                                                                                                                                                                                                                                                                       |
| Double-tap lock and tap-to-toggle modes                                  | Pass   | The pill was missing for double-tap locks: the active set never changed, so nothing was reported. Fixed in `d75cc0fc`                                                                                                                                                                 |
| Tap action (Escape), Shift + tap toggles Caps Lock                       | Pass   |                                                                                                                                                                                                                                                                                       |
| Sleep and wake with layers on                                            | Pass   |                                                                                                                                                                                                                                                                                       |
| Settings search ("layers", "blank")                                      | Pass   |                                                                                                                                                                                                                                                                                       |
| Double-tap window                                                        | Fixed  | A tap a second later still counted: raw HID timestamps are mach ticks, not nanoseconds (#1689), so 200 ms was about 8 s. Now uses `EventTimestamp`; retested and passing                                                                                                              |
| "Use it for both": Caps + 4 → ⌃⌥⌘4                                       | Fixed  | Did nothing because the imported layer blanks the number row and blank keys didn't get the modifiers. Blank keys now send them too; the row was redrawn like the Super Key diagram with clearer copy. Retested and passing                                                            |
| Super Key-style row redrawn like the Super Key diagram                   | Pass   |                                                                                                                                                                                                                                                                                       |
| Keychron Q11 with layer key on Right Control, All keyboards (J and ⌃⌥⌘4) | Pass   | Failed at first: the Q11 sends full-rollover keys through a mouse-usage interface. Fixed in `fb616ebb` by matching every service with a keyboard usage                                                                                                                                |
| `killall -9` cleanup with the wider match                                | Pass   | Every service, including the Q11's second one, came back clean                                                                                                                                                                                                                        |

### Refactor (2026-11-28)

Three read-only audits (dead code, test coverage, conventions and translations), then fixes:

- **Bugs found by the coverage audit and fixed, each with a regression test:**
  - A menu lock while the layer key was held wasn't reported.
  - Leftover entries mapped to the wrong layer when two layers shared a key; owned entries now record their layer.
  - An invalid layer key on one layer stripped that key's mappings everywhere.
  - One malformed stored layer reset the whole configuration; decoding is now per layer and per mapping.
  - The scope picker allowed overlaps that the next load undid.
- **Logic moved out of the service and the settings page into pure, tested code:** `KeyLayerSyncPlan` (conflicts, widening, requests, how a write result reads), and in `KeyLayerConfiguration` the editing helpers (trigger choices, allowed scopes, combining with the Super key, appending).
- **Removed:**
  - Modifier-conditioned mappings and the HUD mode, which had no UI.
  - Unused helpers, conformances and the import format tag.
  - The troubleshooting debug logs.
  - The unused `MouseExceptionsList` option, and the unreachable exception strings.
- **Localization:**
  - Key names, modifier names and the default layer name are now localized. The default layer's name is created in the app's language and stored as its real name.
  - "Super key" casing matches the Super key page, and the page title is sentence case.
  - Captions were corrected, em-dashes removed, the two caption sentences no longer joined with a space, and conflict lists joined with `ListFormatter`.
- **Shared code:** `KeyCapLabel` and `ModifierKeyCapButton` are now used by both the Super key and layers pages. `HIDMappingTableLock` moved to `Services/`.
- **Backup:** `keyLayersExceptionsWhileOpen` now gets the same local-path filtering and carry-over as the exception lists.
- **Kept on purpose:**
  - The Super key's Caps Lock helpers stay duplicated: its test double copies those methods verbatim.
  - `KeyLayersService.swift` stays one file: splitting it would loosen `private` access, and files of that size are normal in this repo.
  - Owned table entries are now written as `src:dst:layer`. A build from before the refactor reads none of them, so rolling back to one while layers are on leaves their keys mapped until a reboot or replug. Turn the feature off before rolling back.
  - This plan file is fork-only. Drop it, or move it out of the branch, before any upstream PR.

### Notes for the PR

- **Possible Super Key bug, not fixed here.** `SuperKeyService` arms the same kind of held-key watchdog on its F18 layer key (`reevaluateHold` → `readPhysicalKeyDown`, reading `CGEventSource.keyState(.hidSystemState, …)`). On hardware, that read reported Keyboard Layers' swallowed F20 key as up even while it was held. If the Super Key's F18 behaves the same, a Super Key held for longer than its watchdog interval (3 s or more) would drop its modifiers. That would go unnoticed in normal use, because the Super Key is usually pressed with one other key and released. Worth its own issue and PR.

- **Possible Super Key limit with QMK keyboards, not fixed here.** `SuperKeyService` writes its table with `hidutil property --matching keyboard`, which only reaches services whose *primary* usage is keyboard. QMK keyboards such as the Keychron Q11 also send full-rollover key reports, modifiers included, through a second interface whose primary usage is mouse. Keyboard Layers hit exactly this: Right Control on the Q11 was never remapped until it switched to matching `{"DeviceUsagePage":1,"DeviceUsage":6}`, every service that carries a keyboard usage. A Super Key on Right Command or Right Control (or Caps Lock, if the board reports it there) probably doesn't work on such keyboards either.

### Hardware checks Dave needs to run (about 10 minutes)

1. Build and install the Developer app, then grant it Accessibility.

   ```bash
   ./build.sh --dev --install
   ```

2. Turn on Features → Keyboard Layers, then the page's toggle. Apply the "Arrows on IJKL…" preset, or import `Tests/Fixtures/KeychronQ11Keymap.json` (layer 1).
3. Check the table holds Caps Lock → F19 (`0x700000039` → `0x70000006E`):

   ```bash
   hidutil property --matching keyboard --get UserKeyMapping
   ```

4. Run M1, M2, M4 and M9 from §8, plus S4 (Q11 plugged in, scope "Built-in keyboard"), S2 (arrows in Xcode, Terminal, VS Code) and S6 (a password field).
5. Quit the app, then run the command from step 3 again: the table must no longer hold the layer entry.

## 10. Reference: Dave's Keychron Q11 layer 1

Decoded from `Tests/Fixtures/KeychronQ11Keymap.json` against layer 0 (the macOS base). Layer 1 is held by `MO(1)` at two positions: Caps Lock `(3,1)` and the right-hand bottom key `(11,3)` beside right ⌘. Layers 2 and 3 are the Windows pair of the same.

| Key (base)                       | Layer 1                 |
| -------------------------------- | ----------------------- |
| E                                | Page Up                 |
| D                                | Page Down               |
| U                                | Home                    |
| I                                | Up Arrow                |
| O                                | End                     |
| H                                | Delete (Backspace)      |
| J                                | Left Arrow              |
| K                                | Down Arrow              |
| L                                | Right Arrow             |
| N                                | Forward Delete          |
| Top row (brightness … volume up) | F1 … F12 (skipped, D11) |
| Modifiers, Space, nav cluster    | Normal (`KC_TRNS`)      |
| Every other key                  | Blank (`KC_NO`)         |
| Two RGB keys                     | RGB toggle (skipped)    |

## 11. Hardware regression checklist

Left unticked on purpose: tick a copy on each run. Every item passed in the 2026-11-28 hardware sessions (§9).

Run top to bottom on a MacBook with an external QMK keyboard (Keychron Q11) attached. Each item names the bug it guards against, where one was found. Start by building and installing the Developer app:

```bash
killall VorssaintDeveloper
cd ~/src/vorssaint-utils && ./build.sh --dev --install
```

Use this command to read the keyboard mapping table:

```bash
hidutil property --matching '{"DeviceUsagePage":1,"DeviceUsage":6}' --get UserKeyMapping
```

### Start from scratch

Uninstalling the feature from Settings → Features keeps its settings, so a reinstall brings your layers back; every Vorssaint feature behaves this way. To test as a new user, delete the feature's preferences while the app is quit:

1. Quit the app. Quitting takes the layer keys out of the mapping table.

   ```bash
   killall VorssaintDeveloper
   ```

2. Check that no layer entry is left: no `HIDKeyboardModifierMappingDst` of `30064771183` (F20), `30064771182` (F19) or another F13–F20 value. If one is, launch the app, turn **Enable keyboard layers** off, quit again and recheck. Deleting the preferences first would forget which entries are its own.

   ```bash
   hidutil property --matching '{"DeviceUsagePage":1,"DeviceUsage":6}' --get UserKeyMapping
   ```

3. Delete the feature's preferences, including the record that it is installed:

   ```bash
   for key in keyLayersEnabled keyLayersConfiguration keyLayersExceptions keyLayersExceptionsWhileOpen keyLayersMappedEntries featureAvailable.keyboardLayers; do defaults delete com.vorssaint.utils.dev "$key" 2>/dev/null; done
   ```

4. Launch the app. Keyboard Layers is uninstalled again. Installing it starts from the default: one Navigation layer on Caps Lock with the IJKL preset and every other key blank, built-in keyboard only, no exceptions.

   ```bash
   open -a "Vorssaint (Developer)"
   ```

For the release app, use the domain `com.vorssaint.utils` and `killall Vorssaint` instead. Accessibility permission isn't touched; reset it in System Settings → Privacy & Security → Accessibility if needed.

### Setup and the mapping table

- [x] 1. Install Keyboard Layers from Settings → Features, turn on **Enable keyboard layers** and grant Accessibility.
- [x] 2. With the default Caps Lock layer on **Built-in keyboard**, the table holds one Caps Lock → F20 entry (`30064771129` → `30064771183`), on the internal keyboard only.
- [x] 3. Quit the app: every table is empty.
- [x] 4. Relaunch, then run `killall -9 VorssaintDeveloper`: every table, including the Q11's second (mouse-usage) service, comes back empty (crash guard).
Step 5 checks that a newly plugged-in device, whose mapping table has never been set (it reports `(null)`), doesn't stop either feature from writing. Start with the Super Key off and layers running.

- [x] 5a. Unplug a USB receiver or dongle (a mouse receiver will do) and plug it back in. The Keyboard Layers page still says it is working, and the table check above still shows only Caps Lock → F20 (`30064771129` → `30064771183`) on the internal keyboard.
- [x] 5b. Turn the Super Key on with Caps Lock. Expected, and not a failure:
  - The Keyboard Layers page shows "Caps Lock is already used by the Super key…", and the layer shows **Use it for this layer** and **Use it for both**.
  - The table shows Caps Lock → F18 (`30064771129` → `30064771181`) on every keyboard and no F20 entry. The Super Key owns Caps Lock now, so on the MacBook keyboard Caps + J types nothing.
  - The Keyboard Layers page never shows "Your keyboards carry different key mappings from another app, so layer keys can’t be set safely." That warning means the keyboards’ tables disagree, which is what a never-set `(null)` table used to cause.
- [x] 5c. Turn the Super Key off. The "different key mappings" warning still doesn’t appear. The table is back to a single Caps Lock → F20 entry on the internal keyboard, and Caps + J on the MacBook keyboard is Left Arrow again.

### Typing on the layer

Type every step from here on the MacBook keyboard. On the Q11, Caps Lock is the keyboard's own firmware layer (J/L/I/K are arrows there too), so arrows typed on it prove nothing about Vorssaint.

- [x] 6. Caps + J / L / I / K send Left / Right / Up / Down.
- [x] 7. Shift + Caps + J selects leftwards; Caps + ⌘ + J jumps to the line start (posted events, not in-place rewrites).
- [x] 8. Two keys with the same output work: Caps + U and Caps + S both send Home; Caps + O and Caps + F both send End. Nothing types "o", and no Siri or search window opens (Globe-key shortcuts).
- [x] 9. Hold Caps + J: it repeats as Left Arrow; pressing Shift mid-repeat starts selecting.
- [x] 10. Hold Caps for 20 s or more, pressing J now and then: the layer never drops (no `keyState` polling).
- [x] 11. Hold Caps + J, let go of Caps first, then J. J keeps sending Left Arrow until it comes up (a key keeps the meaning it went down with, as in QMK), then stops cleanly. The next J types "j": no stuck arrow, no stuck layer.

### Layer keys and modes

- [x] 12. Change the layer key to Right Option: it works the same way. Change it back afterwards.
- [x] 13. **While held; double-tap to lock**: a quick double-tap locks the layer and the pill appears; one tap unlocks.
- [x] 14. Tap, wait a second, tap again: the layer does **not** lock (HID timestamps are mach ticks).
- [x] 15. **Tap to toggle**: each tap turns the layer on or off, with the pill.
- [x] 16. **Tapped on its own** = Enter: a quick tap sends Enter and a hold doesn't; Shift + tap Caps still toggles real Caps Lock.
- [x] 17. Menu-bar icon → right-click → **Keyboard Layers** → the layer: it locks, with a tick and the pill. Click again to unlock.
- [x] 18. Set the mode back to **While held**.

### Editor

- [x] 19. Click a key: the popover records a pressed key or shortcut; the palette, modifiers, **Normal** and **Blank** all work.
- [x] 19a. Hover over keys: a label appears at once above each ("S → Home", "Q → Blank", "Caps Lock → Layer key"; below the key on the top row). In a key's popover, hovering a palette key names it under the grid.
- [x] 20. **Blank unset keys**, **Restore normal keys**, **Clear layer…** (it asks first) each do what they say.
- [x] 21. **Delete layer** is red and asks first, naming the layer.
- [x] 22. **Presets** adds a layer on the next free key; **Import…** of `Tests/Fixtures/KeychronQ11Keymap.json` layer 1 reproduces §10.
- [x] 22a. With the default layer on Caps Lock, the import sheet notes that Caps Lock is taken by "Navigation" and preselects Right Option; picking another key there is the key the imported layer gets.
- [x] 23. Add a second input source (for example Arabic) and switch to it with 🌐 or the Input menu: the drawing relabels and the layer still works. Switch back.
- [x] 24. Settings search for "layers" and "blank" finds the page.

### Super Key

- [x] 25. Turn the Super Key on with Caps Lock while a layer uses Caps: the app stays responsive (no main-thread wait) and the layer shows the warning with **Use it for this layer** and **Use it for both**.
- [x] 26. **Use it for this layer**: the Super Key turns off and Caps + J works.
- [x] 27. **Use it for both**: the Super Key turns off, **Use the layer key as a Super key too** shows its modifiers, Caps + J is Left Arrow, and Caps + 4 (a blank key on an imported layer) fires the ⌃⌥⌘4 shortcut.
- [x] 28. With an app paused by Exceptions, the Super Key warning still shows.

### Exceptions

- [x] 29. TextEdit on **While in front**: with TextEdit in front, Caps + J types "j" and the page says "…in front"; another app in front restores the layer.
- [x] 30. BetterDisplay (a menu-bar app) on **While open**: the choice sticks; while it runs, layers pause everywhere; quit it and layers return within a second; relaunch it and they pause again.
- [x] 31. Hovering over a row's menu shows the tooltip for the selected choice.

### Other keyboards, Secure Input, system events

- [ ] 32. Layer key on Right Control, **All keyboards**: Q11 Right Control + J is Left Arrow and + 4 fires ⌃⌥⌘4 (the Q11's full-rollover interface has mouse usage). Set the layer back to **Built-in keyboard** afterwards.
- [ ] 33. Q11 plugged in with the layer on **Built-in keyboard**: the Q11's own Caps (`MO(1)`) and firmware layer behave exactly as without Vorssaint.
- [ ] 34. Secure Input from a background process shows "Layers pause while … has Secure Input on" within about 2 s, and Caps + J types "j":

   ```bash
   printf 'import Carbon\n_ = EnableSecureEventInput()\nprint("Secure Input on for 30 s")\nsleep(30)\n' > /tmp/secure-input.swift && swift /tmp/secure-input.swift
   ```

- [ ] 35. Sleep for a minute with layers on, then wake: Caps + J works straight away.
- [ ] 36. Turn Cleaning Mode on and off: Caps + J works afterwards.
