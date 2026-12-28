import Carbon.HIToolbox
import CoreGraphics
import DictationCore

/// The key that starts dictation: any single key, picked by pressing it in Settings.
///
/// A modifier (⌘ ⌥ ⌃ ⇧ fn, left or right) does nothing on its own, so holding it never types
/// anything. Any other key is taken away from every app while it is the dictation key: a
/// function key costs nothing, a letter can no longer be typed.
struct Hotkey: Equatable {
    /// The virtual key code (kVK_*), as events carry it.
    let keyCode: Int64

    static let rightCommand = Hotkey(keyCode: Int64(kVK_RightCommand))

    init(keyCode: Int64) { self.keyCode = keyCode }

    /// Reads what `rawValue` stored, and the names earlier versions stored.
    init?(rawValue: String) {
        if let code = Int64(rawValue) {
            self.init(keyCode: code)
            return
        }
        let legacy: [String: Int] = ["rightCommand": kVK_RightCommand, "rightOption": kVK_RightOption,
                                     "rightControl": kVK_RightControl, "fn": kVK_Function]
        guard let code = legacy[rawValue] else { return nil }
        self.init(keyCode: Int64(code))
    }

    var rawValue: String { String(keyCode) }

    /// Keys that can't be the dictation key: Escape cancels dictation (and picking a key), and
    /// Caps Lock is a toggle with no release to listen for.
    static let refused: Set<Int64> = [Int64(kVK_Escape), Int64(kVK_CapsLock)]

    // MARK: Modifiers

    private struct Modifier {
        /// Which of the pair: true for the right-hand one, nil for a key with no twin.
        let right: Bool?
        let symbol: String
        let spanish: String
        let english: String
        /// Bit of the event's flags set while this very key is down. Sided keys use the
        /// device-specific bits (NX_DEVICE*KEYMASK), so the twin on the other side doesn't count.
        let mask: UInt64
    }

    private static let modifiers: [Int64: Modifier] = [
        Int64(kVK_RightCommand): Modifier(right: true, symbol: "⌘", spanish: "Comando", english: "Command", mask: 0x10),
        Int64(kVK_Command): Modifier(right: false, symbol: "⌘", spanish: "Comando", english: "Command", mask: 0x08),
        Int64(kVK_RightOption): Modifier(right: true, symbol: "⌥", spanish: "Opción", english: "Option", mask: 0x40),
        Int64(kVK_Option): Modifier(right: false, symbol: "⌥", spanish: "Opción", english: "Option", mask: 0x20),
        Int64(kVK_RightControl): Modifier(right: true, symbol: "⌃", spanish: "Control", english: "Control", mask: 0x2000),
        Int64(kVK_Control): Modifier(right: false, symbol: "⌃", spanish: "Control", english: "Control", mask: 0x01),
        Int64(kVK_RightShift): Modifier(right: true, symbol: "⇧", spanish: "Mayúsculas", english: "Shift", mask: 0x04),
        Int64(kVK_Shift): Modifier(right: false, symbol: "⇧", spanish: "Mayúsculas", english: "Shift", mask: 0x02),
        Int64(kVK_Function): Modifier(right: nil, symbol: "fn", spanish: "Fn / Globo 🌐", english: "Fn / Globe 🌐",
                                      mask: CGEventFlags.maskSecondaryFn.rawValue),
    ]

    /// Whether the key is a modifier, which reports as a change of flags rather than a key press.
    var isModifier: Bool { Self.modifiers[keyCode] != nil }

    /// For a modifier, the flag bit set while it is down; 0 for any other key.
    var flagMask: UInt64 { Self.modifiers[keyCode]?.mask ?? 0 }

    /// Whether this modifier is down, going by an event's flags. When they don't say which side
    /// is down, either side counts.
    func isHeld(in flags: UInt64) -> Bool {
        guard isModifier else { return false }
        if flags & flagMask != 0 { return true }
        let sides = Self.modifiers.values.reduce(0) { $0 | $1.mask } & 0xFFFF
        return flags & sides == 0 && flags & anySideMask != 0
    }

    /// The flag set while the modifier is down on either side.
    private var anySideMask: UInt64 {
        switch Int(keyCode) {
        case kVK_Command, kVK_RightCommand: return CGEventFlags.maskCommand.rawValue
        case kVK_Option, kVK_RightOption: return CGEventFlags.maskAlternate.rawValue
        case kVK_Control, kVK_RightControl: return CGEventFlags.maskControl.rawValue
        case kVK_Shift, kVK_RightShift: return CGEventFlags.maskShift.rawValue
        default: return flagMask
        }
    }

    /// The modifier as Carbon's hot keys name it; 0 for Fn and for any other key.
    var carbonModifier: Int {
        switch Int(keyCode) {
        case kVK_Command, kVK_RightCommand: return cmdKey
        case kVK_Option, kVK_RightOption: return optionKey
        case kVK_Control, kVK_RightControl: return controlKey
        case kVK_Shift, kVK_RightShift: return shiftKey
        default: return 0
        }
    }

    /// Whether other apps lose the key while it is the dictation key: everything but the
    /// modifiers and the function keys types or does something there.
    var isTakenFromApps: Bool { !isModifier && !Self.spare.contains(keyCode) }

    /// Whether macOS gives the 🌐 key a job of its own ("Press 🌐 key to" in Keyboard
    /// settings: emoji, input source or dictation), which a double tap of Fn would also do.
    /// Unset means the factory setting, which does something.
    static var globeKeyHasAction: Bool {
        let domain = "com.apple.HIToolbox" as CFString
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, domain) as? Int != 0
    }

    // MARK: Names

    /// As printed on the key, for the hint on the pill and the key drawn in the window.
    var keyCap: String {
        if let modifier = Self.modifiers[keyCode] {
            guard let right = modifier.right else { return modifier.symbol }
            return right ? tr("\(modifier.symbol) derecho", "right \(modifier.symbol)")
                         : tr("\(modifier.symbol) izquierdo", "left \(modifier.symbol)")
        }
        if let name = Self.named[keyCode] { return tr(name.spanish, name.english) }
        if let character = Self.character(for: keyCode) {
            return Self.keypad.contains(keyCode) ? tr("\(character) numérico", "keypad \(character)") : character.uppercased()
        }
        return tr("tecla \(keyCode)", "key \(keyCode)")
    }

    var title: String {
        if let modifier = Self.modifiers[keyCode] {
            let name = tr(modifier.spanish, modifier.english)
            guard let right = modifier.right else { return name }
            return right ? tr("\(name) derecho \(modifier.symbol)", "Right \(name) \(modifier.symbol)")
                         : tr("\(name) izquierdo \(modifier.symbol)", "Left \(name) \(modifier.symbol)")
        }
        return keyCap
    }

    /// Keys whose name isn't the character they type.
    private static let named: [Int64: (spanish: String, english: String)] = {
        var names: [Int: (String, String)] = [
            kVK_Space: ("espacio", "space"), kVK_Return: ("retorno", "return"), kVK_ANSI_KeypadEnter: ("intro", "enter"),
            kVK_Tab: ("tab", "tab"), kVK_Delete: ("borrar", "delete"), kVK_ForwardDelete: ("⌦", "⌦"), kVK_Escape: ("esc", "esc"),
            kVK_CapsLock: ("bloq mayús", "caps lock"), kVK_LeftArrow: ("←", "←"), kVK_RightArrow: ("→", "→"),
            kVK_UpArrow: ("↑", "↑"), kVK_DownArrow: ("↓", "↓"), kVK_Home: ("inicio", "home"), kVK_End: ("fin", "end"),
            kVK_PageUp: ("re pág", "page up"), kVK_PageDown: ("av pág", "page down"), kVK_Help: ("ayuda", "help"),
            kVK_ANSI_KeypadClear: ("limpiar", "clear"),
        ]
        for code in functionKeys { names[code] = (fKeyName(code), fKeyName(code)) }
        return Dictionary(uniqueKeysWithValues: names.map { (Int64($0.key), (spanish: $0.value.0, english: $0.value.1)) })
    }()

    private static let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                                       kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
    private static func fKeyName(_ code: Int) -> String { "F\((functionKeys.firstIndex(of: code) ?? 0) + 1)" }

    /// Keys few apps use for anything: the function keys and Help.
    private static let spare: Set<Int64> = Set((functionKeys + [kVK_Help]).map(Int64.init))

    private static let keypad: Set<Int64> = Set([
        kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
        kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9,
        kVK_ANSI_KeypadDecimal, kVK_ANSI_KeypadMultiply, kVK_ANSI_KeypadPlus, kVK_ANSI_KeypadDivide,
        kVK_ANSI_KeypadMinus, kVK_ANSI_KeypadEquals,
    ].map(Int64.init))

    /// What the key types on the current keyboard layout, without modifiers.
    private static func character(for keyCode: Int64) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { bytes -> OSStatus in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, characters.count, &length, &characters)
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: characters, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
