/// A key on a hardware keyboard attached to the device, identified by its USB HID Keyboard/Keypad page
/// (0x07) usage. Named keys follow `XCUIKeyboardKey`.
///
/// ```swift
/// try await session.typeKey(.return)
/// try await session.typeKey(KeyboardKey(character: "a")!, modifierFlags: .command)
/// ```
public struct KeyboardKey: Hashable, Sendable {
    /// The Keyboard/Keypad page usage the device receives.
    public let usage: UInt16

    /// A key by its USB HID Keyboard/Keypad page (0x07) usage.
    public init(usage: UInt16) {
        self.usage = usage
    }

    /// The key that types `character` on a US keyboard without Shift; `nil` when no such key exists, as for
    /// uppercase letters and shifted symbols (type those with ``InputSession/typeText(_:)``).
    public init?(character: Character) {
        guard let keystroke = TextKeystrokes.keystroke(for: character), !keystroke.needsShift else {
            return nil
        }
        self.init(usage: keystroke.usage)
    }

    public static let `return` = KeyboardKey(usage: 0x28)
    public static let escape = KeyboardKey(usage: 0x29)
    /// Backspace: deletes the character before the insertion point.
    public static let delete = KeyboardKey(usage: 0x2A)
    public static let tab = KeyboardKey(usage: 0x2B)
    public static let space = KeyboardKey(usage: 0x2C)
    /// Deletes the character after the insertion point.
    public static let forwardDelete = KeyboardKey(usage: 0x4C)
    public static let home = KeyboardKey(usage: 0x4A)
    public static let pageUp = KeyboardKey(usage: 0x4B)
    public static let end = KeyboardKey(usage: 0x4D)
    public static let pageDown = KeyboardKey(usage: 0x4E)
    public static let rightArrow = KeyboardKey(usage: 0x4F)
    public static let leftArrow = KeyboardKey(usage: 0x50)
    public static let downArrow = KeyboardKey(usage: 0x51)
    public static let upArrow = KeyboardKey(usage: 0x52)
}

/// Modifier keys held while a key is typed.
public struct KeyModifierFlags: OptionSet, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let shift = KeyModifierFlags(rawValue: 1 << 1)
    public static let control = KeyModifierFlags(rawValue: 1 << 2)
    public static let option = KeyModifierFlags(rawValue: 1 << 3)
    public static let command = KeyModifierFlags(rawValue: 1 << 4)

    /// The left-hand modifier key usages to hold, in the order they go down.
    package var usages: [UInt16] {
        var usages: [UInt16] = []
        if contains(.control) { usages.append(0xE0) }
        if contains(.option) { usages.append(0xE2) }
        if contains(.shift) { usages.append(0xE1) }
        if contains(.command) { usages.append(0xE3) }
        return usages
    }
}
