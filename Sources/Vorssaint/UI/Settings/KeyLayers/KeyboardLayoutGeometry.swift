// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Carbon.HIToolbox
import CoreGraphics

/// One key on the drawn keyboard, in key units (1 = a letter key).
struct LayerKeyCap: Equatable {
    let keyCode: UInt16
    let frame: CGRect
}

/// The MacBook keyboard below the function row, which layers leave alone.
/// ANSI only for now; ISO and JIS boards still work, they just draw as ANSI.
enum KeyboardLayoutGeometry {
    static let width: CGFloat = 14.5
    static let height: CGFloat = 5

    static let macBookANSI: [LayerKeyCap] = {
        var caps: [LayerKeyCap] = []
        func row(_ y: CGFloat, _ keys: [(Int, CGFloat)]) {
            var x: CGFloat = 0
            for (code, width) in keys {
                caps.append(LayerKeyCap(keyCode: UInt16(code), frame: CGRect(x: x, y: y, width: width, height: 1)))
                x += width
            }
        }
        row(0, [(kVK_ANSI_Grave, 1), (kVK_ANSI_1, 1), (kVK_ANSI_2, 1), (kVK_ANSI_3, 1), (kVK_ANSI_4, 1),
                (kVK_ANSI_5, 1), (kVK_ANSI_6, 1), (kVK_ANSI_7, 1), (kVK_ANSI_8, 1), (kVK_ANSI_9, 1),
                (kVK_ANSI_0, 1), (kVK_ANSI_Minus, 1), (kVK_ANSI_Equal, 1), (kVK_Delete, 1.5)])
        row(1, [(kVK_Tab, 1.5), (kVK_ANSI_Q, 1), (kVK_ANSI_W, 1), (kVK_ANSI_E, 1), (kVK_ANSI_R, 1),
                (kVK_ANSI_T, 1), (kVK_ANSI_Y, 1), (kVK_ANSI_U, 1), (kVK_ANSI_I, 1), (kVK_ANSI_O, 1),
                (kVK_ANSI_P, 1), (kVK_ANSI_LeftBracket, 1), (kVK_ANSI_RightBracket, 1),
                (kVK_ANSI_Backslash, 1)])
        row(2, [(kVK_CapsLock, 1.75), (kVK_ANSI_A, 1), (kVK_ANSI_S, 1), (kVK_ANSI_D, 1), (kVK_ANSI_F, 1),
                (kVK_ANSI_G, 1), (kVK_ANSI_H, 1), (kVK_ANSI_J, 1), (kVK_ANSI_K, 1), (kVK_ANSI_L, 1),
                (kVK_ANSI_Semicolon, 1), (kVK_ANSI_Quote, 1), (kVK_Return, 1.75)])
        row(3, [(kVK_Shift, 2.25), (kVK_ANSI_Z, 1), (kVK_ANSI_X, 1), (kVK_ANSI_C, 1), (kVK_ANSI_V, 1),
                (kVK_ANSI_B, 1), (kVK_ANSI_N, 1), (kVK_ANSI_M, 1), (kVK_ANSI_Comma, 1),
                (kVK_ANSI_Period, 1), (kVK_ANSI_Slash, 1), (kVK_RightShift, 2.25)])
        row(4, [(kVK_Function, 1), (kVK_Control, 1), (kVK_Option, 1), (kVK_Command, 1.25),
                (kVK_Space, 5), (kVK_RightCommand, 1.25), (kVK_RightOption, 1)])
        caps.append(LayerKeyCap(keyCode: UInt16(kVK_LeftArrow), frame: CGRect(x: 11.5, y: 4.5, width: 1, height: 0.5)))
        caps.append(LayerKeyCap(keyCode: UInt16(kVK_UpArrow), frame: CGRect(x: 12.5, y: 4, width: 1, height: 0.5)))
        caps.append(LayerKeyCap(keyCode: UInt16(kVK_DownArrow), frame: CGRect(x: 12.5, y: 4.5, width: 1, height: 0.5)))
        caps.append(LayerKeyCap(keyCode: UInt16(kVK_RightArrow), frame: CGRect(x: 13.5, y: 4.5, width: 1, height: 0.5)))
        return caps
    }()

    /// Every key a layer action (Blank unset keys) should consider.
    static var allKeyCodes: [UInt16] { macBookANSI.map(\.keyCode) }
}
