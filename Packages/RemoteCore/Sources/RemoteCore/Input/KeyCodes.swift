import Foundation

/// macOS の仮想キーコード（Carbon の kVK_*）
public enum MacKey {
    public static let a: UInt16 = 0x00
    public static let s: UInt16 = 0x01
    public static let d: UInt16 = 0x02
    public static let f: UInt16 = 0x03
    public static let h: UInt16 = 0x04
    public static let g: UInt16 = 0x05
    public static let z: UInt16 = 0x06
    public static let x: UInt16 = 0x07
    public static let c: UInt16 = 0x08
    public static let v: UInt16 = 0x09
    public static let isoSection: UInt16 = 0x0A
    public static let b: UInt16 = 0x0B
    public static let q: UInt16 = 0x0C
    public static let w: UInt16 = 0x0D
    public static let e: UInt16 = 0x0E
    public static let r: UInt16 = 0x0F
    public static let y: UInt16 = 0x10
    public static let t: UInt16 = 0x11
    public static let n1: UInt16 = 0x12
    public static let n2: UInt16 = 0x13
    public static let n3: UInt16 = 0x14
    public static let n4: UInt16 = 0x15
    public static let n6: UInt16 = 0x16
    public static let n5: UInt16 = 0x17
    public static let equal: UInt16 = 0x18
    public static let n9: UInt16 = 0x19
    public static let n7: UInt16 = 0x1A
    public static let minus: UInt16 = 0x1B
    public static let n8: UInt16 = 0x1C
    public static let n0: UInt16 = 0x1D
    public static let rightBracket: UInt16 = 0x1E
    public static let o: UInt16 = 0x1F
    public static let u: UInt16 = 0x20
    public static let leftBracket: UInt16 = 0x21
    public static let i: UInt16 = 0x22
    public static let p: UInt16 = 0x23
    public static let returnKey: UInt16 = 0x24
    public static let l: UInt16 = 0x25
    public static let j: UInt16 = 0x26
    public static let quote: UInt16 = 0x27
    public static let k: UInt16 = 0x28
    public static let semicolon: UInt16 = 0x29
    public static let backslash: UInt16 = 0x2A
    public static let comma: UInt16 = 0x2B
    public static let slash: UInt16 = 0x2C
    public static let n: UInt16 = 0x2D
    public static let m: UInt16 = 0x2E
    public static let period: UInt16 = 0x2F
    public static let tab: UInt16 = 0x30
    public static let space: UInt16 = 0x31
    public static let grave: UInt16 = 0x32
    public static let delete: UInt16 = 0x33
    public static let escape: UInt16 = 0x35
    public static let rightCommand: UInt16 = 0x36
    public static let command: UInt16 = 0x37
    public static let shift: UInt16 = 0x38
    public static let capsLock: UInt16 = 0x39
    public static let option: UInt16 = 0x3A
    public static let control: UInt16 = 0x3B
    public static let rightShift: UInt16 = 0x3C
    public static let rightOption: UInt16 = 0x3D
    public static let rightControl: UInt16 = 0x3E
    public static let function: UInt16 = 0x3F
    public static let f17: UInt16 = 0x40
    public static let keypadDecimal: UInt16 = 0x41
    public static let keypadMultiply: UInt16 = 0x43
    public static let keypadPlus: UInt16 = 0x45
    public static let keypadClear: UInt16 = 0x47
    public static let volumeUp: UInt16 = 0x48
    public static let volumeDown: UInt16 = 0x49
    public static let mute: UInt16 = 0x4A
    public static let keypadDivide: UInt16 = 0x4B
    public static let keypadEnter: UInt16 = 0x4C
    public static let keypadMinus: UInt16 = 0x4E
    public static let f18: UInt16 = 0x4F
    public static let f19: UInt16 = 0x50
    public static let keypadEquals: UInt16 = 0x51
    public static let keypad0: UInt16 = 0x52
    public static let keypad1: UInt16 = 0x53
    public static let keypad2: UInt16 = 0x54
    public static let keypad3: UInt16 = 0x55
    public static let keypad4: UInt16 = 0x56
    public static let keypad5: UInt16 = 0x57
    public static let keypad6: UInt16 = 0x58
    public static let keypad7: UInt16 = 0x59
    public static let f20: UInt16 = 0x5A
    public static let keypad8: UInt16 = 0x5B
    public static let keypad9: UInt16 = 0x5C
    public static let jisYen: UInt16 = 0x5D
    public static let jisUnderscore: UInt16 = 0x5E
    public static let jisKeypadComma: UInt16 = 0x5F
    public static let f5: UInt16 = 0x60
    public static let f6: UInt16 = 0x61
    public static let f7: UInt16 = 0x62
    public static let f3: UInt16 = 0x63
    public static let f8: UInt16 = 0x64
    public static let f9: UInt16 = 0x65
    public static let jisEisu: UInt16 = 0x66
    public static let f11: UInt16 = 0x67
    public static let jisKana: UInt16 = 0x68
    public static let f13: UInt16 = 0x69
    public static let f16: UInt16 = 0x6A
    public static let f14: UInt16 = 0x6B
    public static let f10: UInt16 = 0x6D
    public static let f12: UInt16 = 0x6F
    public static let f15: UInt16 = 0x71
    public static let help: UInt16 = 0x72
    public static let home: UInt16 = 0x73
    public static let pageUp: UInt16 = 0x74
    public static let forwardDelete: UInt16 = 0x75
    public static let f4: UInt16 = 0x76
    public static let end: UInt16 = 0x77
    public static let f2: UInt16 = 0x78
    public static let pageDown: UInt16 = 0x79
    public static let f1: UInt16 = 0x7A
    public static let leftArrow: UInt16 = 0x7B
    public static let rightArrow: UInt16 = 0x7C
    public static let downArrow: UInt16 = 0x7D
    public static let upArrow: UInt16 = 0x7E

    public static let functionKeys: [UInt16] = [f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12]

    public static func isArrow(_ code: UInt16) -> Bool { (leftArrow...upArrow).contains(code) }

    /// 日本語入力を切り替えるキー（英数・かな）
    public static func isLanguageKey(_ code: UInt16) -> Bool { code == jisEisu || code == jisKana }

    /// 実キーボードでは fn フラグ付きで届くキー（矢印・ファンクション・Home/End など）
    public static func carriesFunctionFlag(_ code: UInt16) -> Bool {
        isArrow(code) || functionKeys.contains(code) || [help, home, pageUp, forwardDelete, end, pageDown].contains(code)
    }

    /// 修飾キーそのもの → 対応する修飾フラグ
    public static func modifierFlag(for code: UInt16) -> KeyModifiers? {
        switch code {
        case command, rightCommand: .command
        case shift, rightShift: .shift
        case option, rightOption: .option
        case control, rightControl: .control
        case capsLock: .capsLock
        case function: .function
        default: nil
        }
    }

    /// Mac の修飾キーの変化（flagsChanged）で、そのキーがいま押されているか。
    /// 左右どちらのキーかを示すビット（NX_DEVICE*KEYMASK）で判定するので、反対側を押したままでも正しく分かる。
    /// 押下状態を持たない Caps Lock・fn と、修飾キー以外では nil。
    public static func isModifierKeyDown(_ code: UInt16, eventFlags: UInt) -> Bool? {
        let bit: UInt
        switch code {
        case control: bit = 0x0001
        case shift: bit = 0x0002
        case rightShift: bit = 0x0004
        case command: bit = 0x0008
        case rightCommand: bit = 0x0010
        case option: bit = 0x0020
        case rightOption: bit = 0x0040
        case rightControl: bit = 0x2000
        default: return nil
        }
        return eventFlags & bit != 0
    }

    /// USB HID（キーボードページ）の使用番号 → macOS 仮想キーコード。
    /// iPhone に接続した Bluetooth キーボードの `UIKey.keyCode` をそのまま渡せる。
    public static func fromHIDUsage(_ usage: Int) -> UInt16? {
        hidTable[usage]
    }

    private static let hidTable: [Int: UInt16] = [
        0x04: a, 0x05: b, 0x06: c, 0x07: d, 0x08: e, 0x09: f, 0x0A: g, 0x0B: h, 0x0C: i, 0x0D: j,
        0x0E: k, 0x0F: l, 0x10: m, 0x11: n, 0x12: o, 0x13: p, 0x14: q, 0x15: r, 0x16: s, 0x17: t,
        0x18: u, 0x19: v, 0x1A: w, 0x1B: x, 0x1C: y, 0x1D: z,
        0x1E: n1, 0x1F: n2, 0x20: n3, 0x21: n4, 0x22: n5, 0x23: n6, 0x24: n7, 0x25: n8, 0x26: n9, 0x27: n0,
        0x28: returnKey, 0x29: escape, 0x2A: delete, 0x2B: tab, 0x2C: space,
        0x2D: minus, 0x2E: equal, 0x2F: leftBracket, 0x30: rightBracket, 0x31: backslash, 0x32: backslash,
        0x33: semicolon, 0x34: quote, 0x35: grave, 0x36: comma, 0x37: period, 0x38: slash, 0x39: capsLock,
        0x3A: f1, 0x3B: f2, 0x3C: f3, 0x3D: f4, 0x3E: f5, 0x3F: f6, 0x40: f7, 0x41: f8, 0x42: f9, 0x43: f10, 0x44: f11, 0x45: f12,
        0x49: help, 0x4A: home, 0x4B: pageUp, 0x4C: forwardDelete, 0x4D: end, 0x4E: pageDown,
        0x4F: rightArrow, 0x50: leftArrow, 0x51: downArrow, 0x52: upArrow,
        0x53: keypadClear, 0x54: keypadDivide, 0x55: keypadMultiply, 0x56: keypadMinus, 0x57: keypadPlus, 0x58: keypadEnter,
        0x59: keypad1, 0x5A: keypad2, 0x5B: keypad3, 0x5C: keypad4, 0x5D: keypad5, 0x5E: keypad6,
        0x5F: keypad7, 0x60: keypad8, 0x61: keypad9, 0x62: keypad0, 0x63: keypadDecimal,
        0x64: isoSection, 0x67: keypadEquals,
        0x68: f13, 0x69: f14, 0x6A: f15, 0x6B: f16, 0x6C: f17, 0x6D: f18, 0x6E: f19, 0x6F: f20,
        0x7F: mute, 0x80: volumeUp, 0x81: volumeDown,
        0x85: jisKeypadComma, 0x87: jisUnderscore, 0x89: jisYen, 0x90: jisKana, 0x91: jisEisu,
        0xE0: control, 0xE1: shift, 0xE2: option, 0xE3: command,
        0xE4: rightControl, 0xE5: rightShift, 0xE6: rightOption, 0xE7: rightCommand,
    ]

    /// US 配列での文字 → (キーコード, Shift が必要か)。修飾キー付きの入力（⌘C など）に使う。
    public static func fromCharacter(_ character: Character) -> (code: UInt16, shift: Bool)? {
        let lower = Character(character.lowercased())
        if let code = baseCharacters[lower] {
            let isUpperLetter = character.isLetter && character.isUppercase
            return (code, isUpperLetter)
        }
        if let code = shiftedCharacters[character] { return (code, true) }
        return nil
    }

    private static let baseCharacters: [Character: UInt16] = [
        "a": a, "b": b, "c": c, "d": d, "e": e, "f": f, "g": g, "h": h, "i": i, "j": j, "k": k, "l": l, "m": m,
        "n": n, "o": o, "p": p, "q": q, "r": r, "s": s, "t": t, "u": u, "v": v, "w": w, "x": x, "y": y, "z": z,
        "1": n1, "2": n2, "3": n3, "4": n4, "5": n5, "6": n6, "7": n7, "8": n8, "9": n9, "0": n0,
        "-": minus, "=": equal, "[": leftBracket, "]": rightBracket, "\\": backslash, ";": semicolon,
        "'": quote, ",": comma, ".": period, "/": slash, "`": grave, " ": space, "\t": tab, "\n": returnKey,
    ]

    private static let shiftedCharacters: [Character: UInt16] = [
        "!": n1, "@": n2, "#": n3, "$": n4, "%": n5, "^": n6, "&": n7, "*": n8, "(": n9, ")": n0,
        "_": minus, "+": equal, "{": leftBracket, "}": rightBracket, "|": backslash, ":": semicolon,
        "\"": quote, "<": comma, ">": period, "?": slash, "~": grave,
    ]
}
