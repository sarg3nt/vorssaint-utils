# Logitech HID++ Mouse Support Implementation Plan

> [!NOTE]
> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let Vorssaint drive a Logitech MX Master 4 (Bolt receiver or Bluetooth LE) without BetterMouse or Logi Options+. The hidden controls (gesture button, wheel mode button, Haptic Sense Panel) become ordinary extra mouse buttons that the existing **Mouse button shortcuts**, **Side buttons** and button-drag gestures already understand. The mouse's DPI and SmartShift ratchet can be set from Vorssaint, and its battery joins the existing **Peripheral battery** list.

**Architecture:** A new opt-in feature, `AppFeature.logitechMouse`, in the Mouse and keyboard group. It has three layers:

- **Pure layer** (Foundation only, unit-tested): HID++ 2.0 framing, parsing and a per-device session state machine.
- **Transport adapter:** wraps an `IOHIDDevice`.
- **Service singleton:** owns one `IOHIDManager` and re-arms diversions on reconnect or wake. It re-posts diverted controls as `otherMouseDown`/`otherMouseUp` with fixed button numbers and publishes battery readings to `PeripheralBatterySampler`.

**Tech Stack:**

- Swift 5 language mode via `build.sh` (Swift 6.4 / SDK 26; CI also runs Swift 6.0.3 / SDK 15.2)
- IOKit HID through the existing `HIDEventSystem` shim
- CoreGraphics `CGEvent`
- SwiftUI
- The repo's own `TestSuite` harness

**Spec:**

- The user request in this session
- Upstream [#4451](https://github.com/vorssaint/vorssaint-utils/issues/4451) (gesture button via HID++)
- Upstream [#2510](https://github.com/vorssaint/vorssaint-utils/issues/2510) (Bolt battery)
- Upstream [#2547](https://github.com/vorssaint/vorssaint-utils/issues/2547)
- The closed [#575](https://github.com/vorssaint/vorssaint-utils/issues/575), [#391](https://github.com/vorssaint/vorssaint-utils/issues/391) and [#1058](https://github.com/vorssaint/vorssaint-utils/issues/1058) record the maintainers' objections

> [!NOTE]
> This file was first written into the old upstream clone. It was lost when that directory was replaced by the fork clone and was restored on 2026-11-27, updated with implementation status.

---

## 0. Upstream position

The Vorssaint maintainers have closed this idea as "not planned" three times: #391 (thumb button), #575 (ModeShift) and #1058 (Lift DPI button). Their objections:

1. It adds a new, permanent, vendor-specific device subsystem ("no device-level HID code anywhere today").
2. The restore path: diverted controls must be handed back on quit, crash, sleep, unplug and re-pair.
3. Contention with Logi Options+.
4. They can't test it without hardware.

**Route chosen: fork first, upstream later.** Work lives on `feature/logitech-hidpp` in `sarg3nt/vorssaint-utils`. Once it has been stable in daily use, post the evidence on #4451 and #2510 and ask whether the maintainers would take it, split as in §7. The design answers each objection:

| Objection | How the design answers it |
| --------- | ------------------------- |
| 1 | Isolated directory, opt-in, off by default |
| 2 | Temporary diversions only, so a crash heals at the mouse's next power cycle; explicit release on quit, uninstall and session switch |
| 3 | Options+ and BetterMouse detection, plus a re-divert rate limit |
| 4 | A trace-driven test suite the maintainers can run without the mouse |

## Global Constraints

- macOS 14+, Apple Silicon. Must compile on CI's **Swift 6.0.3 / SDK 15.2** job.
- No third-party packages and no network calls.
- Every new source file starts with the SPDX GPL-3.0-or-later header and `Copyright (C) 2026 Vorssaint`.
- Reuse sources and licenses:
  - OpenLogi `crates/openlogi-hidpp` is 0BSD and the rest of OpenLogi is MIT OR Apache-2.0.
  - LinearMouse is MIT and Solaar is GPL-2.0-or-later; both are fine to consult.
  - **Do not copy from Mac Mouse Fix** (its license is not OSI-approved).
- `AppFeature` raw value `logitechMouse` must never be renamed. `installedByDefault == false`.
- When the feature is disabled, all HID work stops, every diversion is released and the manager is closed.
- Never set the persistent-divert bit (bit 2) in `setCidReporting`.
- All 15 locales get every string, and every visible Settings label is indexed for search (`SettingsSearchCoverageTests`).
- Every preference is registered in `Defaults.registeredDefaults` so it takes part in backup.
- Zero new warnings. `./build.sh`, `--selftest` and `./build.sh --test` all pass.
- Hardware claims name the Mac, macOS version, mouse, firmware and transport, plus what was not exercised.

## Review Focus

1. **The gesture button silently dies after the mouse or the Mac sleeps.** Re-arm on `0x1D4B`, on the receiver's `0x41` and on `didWake`. Tests: `a wireless-status broadcast re-arms both diversions`. Manual checks: H3 and H4.
2. **Quit, crash or uninstall while a control is diverted.** Quit and uninstall release explicitly. A crash heals at the next power cycle, and the next launch reclaims. Tests: `release hands every diverted control back`. Manual checks: H5 and H6.
3. **Logi Options+ or BetterMouse is running.** The service refuses to start while one is running. A foreign `setCidReporting` is tolerated 3 times per 10 s, then the session reports `.conflict`. Tests: `after three take-backs…`. Manual check: H7.
4. **Synthetic buttons stuck down.** Every down gets its up, including on disconnect and release. Tests: `removal releases the held button`.
5. **The open is denied or the device is seized.** The card shows the reason; nothing crashes or retries in a loop. Test: `open failures map to a state the settings card can explain`.

---

## 1. Difficulty, effort and self-assessment

**Difficulty: medium-hard.** The protocol is small. The real work is:

- lifecycle correctness: re-arm, release, contention
- the roughly 15 touch points every Vorssaint feature needs: catalog switches, hub, search index, release aliases, 15 languages, the test-source lists in `build.sh`
- unknowns that only hardware can answer

**Self-assessment.**

- **Strong:** Swift, SwiftUI and AppKit, IOKit HID, CGEvent.
- **Good but unverified:** HID++ 2.0, which is documented only through reverse-engineered sources.
- **Can't do:** press buttons, observe TCC prompts or sleep the Mac. Hardware checks are handed to you.

**Actuals so far.**

- About 2,100 lines across 3 commits, written in one session.
- 99 Logitech checks; the full suite passes at 129,050 checks.

## 2. Spikes

| ID | Question                                                                                         | Result                                                                                                                                                                                                                                           |
| -- | ------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| S1 | Does opening the HID++ collection need Input Monitoring? | **No, on Bolt or Bluetooth.** Both opened and answered without any Input Monitoring prompt; only Accessibility (for posting buttons) is used. |
| S2 | Which physical control sends `0xC3`, `0xC4`, `0x1A0`?                                            | Pending: run `./hidpp-probe buttons` with BetterMouse quit                                                                                                                                                                                       |
| S3 | What does each control do natively with no driver running? | **Gesture button: a real HID Button 6, drags included** (still works with the feature off and uninstalled). **Haptic panel: a Control+Option key chord.** Wheel mode: toggles the ratchet. So by default only the haptic panel is diverted; the gesture switch stays for older mice (MX Master 2S, #4451) |
| S4 | After a synthetic `otherMouseDown`, does real motion arrive as `otherMouseDragged`?              | Pending: needed for the Spaces drag gesture. The posts use a `.hidSystemState` source, which is the likeliest to work. Fallback: divert with rawXY (`0x33`) and synthesize drags                                                               |
| S5 | Do Bluetooth and Bolt both work, and does the mouse re-arm after waking? | **Yes.** Sleep/wake and switching back and forth between Bolt and Bluetooth worked every time. The first-ever Bluetooth pairing needed a Vorssaint restart: the fresh link opened but didn't answer HID++ yet, and Bluetooth gives no reconnect signal. A stalled Bluetooth session is now re-probed with backoff (1, 2, 5, 10 s, then every 30 s) and state changes are logged. |

**Captured from the real mouse** (MX Master 4, Bolt `046D:C548`, slot 2, BetterMouse running):

- HID++ 4.5. The feature table matches OpenLogi's trace: `0x1B04`@0x0D, `0x1004`@0x09, `0x1D4B`@0x04, `0x2111`@0x11, `0x2201`@0x14, `0x2150`@0x13, `0x2121`@0x12, `0x0005`@0x03.
- Divertable controls: `0x52 0x53 0x56 0xC3 0xC4 0x1A0` (flags `0x31`, additional flags `0x05`), plus virtual `0xD7` (`0xA0`).
- Battery `64 08 00`: 100%, full, discharging.
- DPI: current 1000, range 200–8000 in steps of 50.
- SmartShift status `02 0F 64`: ratchet, auto-disengage 15, torque 100. Capabilities `01 0A 4B`: torque is tunable, defaults 10 and 75.
- **BetterMouse leaves the thumbwheel diverted** (`0x2150` mode 1). This is why every probe hands back stale thumbwheel and hi-res-wheel diversions.
- Bolt arrival notification: `10 02 41 10 02 42 B0`, decoded as slot 2, online, kind 2 (mouse), wpid `0xB042`.

The probe is a throwaway Swift CLI, not part of the repo. It lives at `/private/tmp/claude-501/-Users-dave-src-homelab/e909913b-14a0-451e-b3d0-33555882b8c4/scratchpad/probe/hidpp-probe` (source `hidpp-probe.swift` in the same folder). Modes:

- `info`: devices, feature table, battery, controls, DPI, SmartShift
- `buttons [secs]`
- `watch [secs]`
- `drag`

## 3. Files

| File                                                     | Responsibility                                                                                                                         |
| -------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| `Services/LogitechHIDPP/HIDPPSupport.swift`              | Report IDs, `HIDPPFrame`, `HIDPPFeature`, `HIDPPError`, `HIDPPCall`, parsers (`HIDPPParse`), request builders (`HIDPPRequest`)         |
| `Services/LogitechHIDPP/LogitechControlSupport.swift`    | `LogitechControl` (CID → button 5/6/7), transitions, `RedivertLimiter`, `LogitechAccessState`, conflict app IDs, `LogitechBatterySnapshot` |
| `Services/LogitechHIDPP/LogitechDeviceSession.swift`     | `HIDPPTransporting`, `LogitechSessionSettings`, `LogitechSessionState`, per-device probe → reclaim → divert → re-arm → release          |
| `Services/LogitechHIDPP/LogitechHIDTransport.swift`      | `IOHIDDevice` adapter: shared open, input-report callback, `IOHIDDeviceSetReport`, long-only on BLE                                    |
| `Services/LogitechHIDPP/LogitechMouseService.swift`      | `IOHIDManager`, receiver vs direct routing, sessions, CGEvent posting, wake, session-switch and app-launch observers, published summaries |
| `Core/LogitechMouseStrings.swift`                        | 22 strings × 15 languages                                                                                                              |
| `UI/Settings/LogitechMouseSettings.swift`                | `LogitechMouseSection` card                                                                                                            |
| `Tests/LogitechHIDPPTests.swift`                         | Framing, parsers, controls, session against `SimulatedMXMaster4` (real capture bytes), catalog, strings, battery merge                 |
| Modified                                                 | `FeatureCatalog`, `FeaturePresets` (`.idle`), `Defaults`, `FeatureRuntime`, `AppDelegate`, `ReleaseChangeAliases`, `PeripheralBatterySampler`, `FeatureHubSettings`, `FeatureVisibilitySupport`, `SettingsDirectory`, `MouseSettings`, `FeatureCatalogTests`, `build.sh`, `MetricsTests`, `docs/PERMISSIONS.md`, `docs/PRIVACY.md`, `README.md` |

## 4. Key decisions

| Decision                     | Choice                                                                                                                                       |
| ---------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| Button numbers               | `0xC3` gesture → 5, `0xC4` wheel mode → 6, `0x1A0` haptic panel → 7 (CoreGraphics numbering; shown as Button 6/7/8)                        |
| Default diverted             | Haptic panel only. The gesture button is natively Button 6 on the MX Master 4; diverting wheel mode stops the native ratchet toggle                                            |
| Thumbwheel                   | Not diverted; native horizontal scroll. A thumbwheel another driver left diverted is handed back                                            |
| Divert mode                  | Temporary: `0x03` divert, `0x02` release. Persistence is never set                                                                           |
| DPI and SmartShift           | In v1. Off by default and nothing is written until enabled. DPI snaps to the sensor's list; torque is written only when tunable             |
| Haptics                      | Deferred                                                                                                                                     |
| Accessibility                | Required for posting buttons. Without it nothing is diverted, but battery, DPI and wheel still work                                         |
| Input Monitoring             | Not declared (S1 on Bolt). Revisit after a BLE test                                                                                          |
| Conflict                     | The service will not start while `com.logi.optionsplus`, `com.logi.cp-dev-mgr`, `com.logitech.manager.daemon` or `com.naotanhaocan.BetterMouse` runs; it restarts when that app quits |
| Receiver devices             | Only pointing devices (kinds 2, 8, 9) get a session, so keyboards on the same Bolt receiver are left alone                                   |
| Energy                       | `.idle`: the mouse sends reports only on events, plus a 5-minute battery poll                                                               |

## 5. Tasks

- [x] **Task 1: HID++ framing and parsers.** Commit `7d5a311f`.
- [x] **Task 2: Control mapping, transitions, limiter.** Commit `7d5a311f`.
- [x] **Task 3: Device session**, including reclaiming stale diversions, re-arm and release. Commit `7d5a311f`.
- [x] **Task 4: Catalog, defaults, 15-language strings, hub, search, release aliases.** Commit `023dcedc`.
- [x] **Task 5: Battery source in `PeripheralBatterySampler`.** The HID++ reading wins over a stale Bluetooth copy. Commit `023dcedc`.
- [x] **Task 6: Transport and service.** Commit `023dcedc`.
- [x] **Task 7: Settings card**, with status, per-control switches, DPI and wheel. Commit `cd5dc2b2`.
- [x] **Task 8: Docs** (PERMISSIONS, PRIVACY, README). Commit `cd5dc2b2`.
- [ ] **Task 9: Hardware verification (Bolt).** Quit BetterMouse, then install the dev build:

  ```bash
  ./build.sh --dev --install
  ```

  - [x] **H1:** In the hub, install Logitech mice and grant Accessibility. The card shows "MX Master 4" and its battery %.
  - [x] **H2:** Mouse button shortcuts → Add button. Pressing the gesture button records "Button 6" and the haptic panel records "Button 8". A bound shortcut fires.
  - [x] **H2b (S4):** Hold the gesture button and drag up with the Spaces gesture bound to Button 6. Mission Control / Spaces respond. *Round 1 failed: real motion never becomes `otherMouseDragged` after a synthetic press. Round 2 (raw XY `0x33` plus synthesized drags) was erratic: random jumps and gestures firing even with the mouse lifted. Round 3: raw XY is forced off (`0x23`), and while a diverted button is held a head-of-HID tap relabels `mouseMoved` as `otherMouseDragged` of that button.*
  - [x] **H3:** Switch the mouse off and on. The gesture button works again within about 1 s.
  - [x] **H4:** Sleep the Mac for 1 minute and wake it. The gesture button still works.
  - [x] **H5:** Uninstall the feature (or turn its switch off). Mouse button shortcuts → Add button no longer sees the gesture button as Button 6, because the mouse is back to its own behavior, which for this button is nothing on macOS.
  - [x] **H6:** Run `killall -9 VorssaintDeveloper` (the executable name). *Better than expected: right after the kill, the haptic panel went back to its native behavior (it sent a Control+Option key chord, seen as `;7u` in the terminal), with no mouse power cycle. Relaunching diverted it again.*
  - [x] **H7:** Launch BetterMouse. The card shows the conflict; quitting BetterMouse brings the feature back. *Round 1 failed: BetterMouse is a menu bar app and launch notifications skip those. Round 2: the conflict is detected via KVO and the service stops, but the settings stayed editable. Round 3: the settings are greyed out and disabled while blocked.*
  - [x] **H8:** DPI slider changes pointer speed; ratchet on/off, the free spin threshold and ratchet force all take effect.
  - [x] **H9:** Settings → System monitor → Power: turn on **Peripheral battery**. The menu bar panel's Power section then lists MX Master 4. A menu bar item is also available. *Turning it on prompts for Bluetooth, which the existing Bluetooth battery reader needs; the Logitech reading itself doesn't.*
  - [x] **H10:** Thumbwheel horizontal scroll works after leaving BetterMouse (stale diversion reclaimed).
  - [x] **H11:** "Reverse thumb wheel direction" flips thumbwheel scrolling, and the setting survives a mouse power cycle.
- [x] **Task 10: Hardware verification (Bluetooth).** Passed; see S5. Re-test a first-time pairing after the retry fix to confirm no restart is needed.
- [x] **Task 11: Fix-ups from Tasks 9 and 10.** Drag tap, conflict lockout, native gesture default, thumb wheel reverse, Bluetooth re-probe.
- [x] **Task 11b (deferred by Dave): Thumb wheel speed.** Would mean taking over the thumb wheel (it reports 120 steps per turn when taken over) and sending scaled horizontal scrolling; opt-in, only active when the speed isn't 1×.
- [x] **Task 12 (optional): Haptic feedback** on diverted press (`0x19B0` fn4). Ship it read-only first.
- [ ] **Task 13: Soak for 1–2 weeks as the daily driver**, then decide on upstreaming.

## 6. Self-review notes

- **Spec coverage:**
  - Buttons: Tasks 2, 3 and 6.
  - Battery: Tasks 3, 5 and 7.
  - On/off: hub install plus the card switch.
  - DPI and ratchet: Tasks 3 and 7.
  - Placement in Mouse and keyboard: Task 4.
  - Style: Global Constraints.
- **Open edges** live in spikes S2–S5 and Tasks 9–11.

## 7. Upstream split (later)

1. `feat(monitor): read logitech bolt battery into peripheral battery` (read-only), with `Refs #2510`.
2. `feat(logitech): divert logitech mx buttons into mouse button shortcuts`, with `Refs #4451` and `Refs #575`.
3. DPI and SmartShift settings.

## 8. Protocol reference

**Frames.**

- Short: `10 dev feat (fn<<4|swid) p0 p1 p2`, 7 bytes.
- Long: `11 dev feat (fn<<4|swid) p0…p15`, 20 bytes.
- BLE direct is long-only at `dev 0xFF`; replies may come back from `0x00`.
- swid 0 = notification. This app uses swid `0x0B`.
- 2.0 error: `1x dev FF origFeat origFnSwid code`.
- Receiver 1.0 error: sub-ID `0x8F`.

**Divert (`0x1B04` fn3).**

- Payload `[cidHi cidLo F 0 0]`. F bits: 0 divert, 1 change, 2 persist (never), 4 rawXY, 5 change rawXY.
- Events: fn0 lists up to four held CIDs.

**Battery (`0x1004` fn1).**

- `[percent, level(1/2/4/8), status(0 discharging, 1/2/4 charging, 3 full)]`.
- Same layout for the fn0 event.

**SmartShift (`0x2111`).**

- fn0 capabilities `[caps, defDisengage, defTorque]`.
- fn1 status `[mode(1 free, 2 ratchet), disengage, torque]`.
- fn2 set, where 0 means "unchanged".

**DPI (`0x2201`).**

- fn1 `[sensor, list…]` with `0xE000|step` range markers.
- fn2 current; fn3 set `[sensor, hi, lo]`.

**Thumbwheel (`0x2150`).**

- fn1 status `[mode, flags]`.
- fn2 `[mode, invert, 0]`; mode 0 = native.

**Bolt receiver.**

- Write register `0x00` = `[00 09 00]` (notifications).
- Write register `0x02` = `[02 00 00]` (announce devices).
- `0x41` notification: `10 slot 41 proto info wpidLo wpidHi`. Offline when `info & 0x40`; kind is `info & 0x0F`.

**Re-arm.**

- On a `0x1D4B` fn0 broadcast, wait 200 ms, then re-probe and re-divert.

## Code review and refactor (2026-11-27)

Three independent reviews ran on the branch: Vorssaint conventions, lifecycle and silent failures, and test coverage. My own line-by-line read made a fourth. Everything below was fixed in one pass.

**Confirmed bugs (reproduced, now pinned by tests that fail without the fix):**

- A slow reply after a retry answered the next request, shifting every feature lookup by one. Each request now carries its own software ID from `0x8…0xF`; replies must match it, and echoed values are checked.
- Restarting a live session (receiver re-announce, wake) left a held button down. `start()` now releases first.
- Stepping aside for a conflict left uncontested controls diverted with nobody translating them. They are now handed back.
- A mouse without reprogrammable controls never got the thumb wheel setting.

**Lifecycle:**

- DPI, SmartShift and thumb wheel are restored to the mouse's own values on release, and when their switch is turned off.
- Writes count only once the mouse confirms them.
- A HID++ 1.0 device (for example a Unifying receiver) is reported as unsupported instead of retrying forever.
- Re-arms are debounced and skip feature lookup.

**House patterns:**

- `SessionActivity` decides when the feature runs.
- The drag tap is served on `PointerTapRunLoop` with lock-guarded state and the `disabledTapRecovery` pattern.
- The feature suspends for Cleaning Mode and self-uninstall.
- Access state is tracked per device.
- Other conventions: `IOKit.hid` import, `// MARK: -` style, `Defaults` constants instead of literals, a localized fallback name, a guarded Accessibility prompt, issue references, and accurate doc comments.

**Simplified:**

- Dead parsers and fields removed.
- `LogitechBatterySnapshot` moved to its own file.
- Pure policies extracted for tests: `settings(...)`, `receiverAction`, `cardAccessState`, `LogitechHeldButtons`.

**Tests:**

- Went from 108 to 169 checks, one behavior per assertion.
- Three hand-injected regressions (shared software ID, no release on restart, no hand-back on conflict) each turned the suite red.
- The full suite of 129,120 checks passes. Separate Dock Preview and Switcher scroll timing tests flaked once under load, and pass on rerun and on their own.
