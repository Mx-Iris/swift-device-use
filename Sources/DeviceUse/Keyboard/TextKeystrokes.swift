/// One key press that types a character on a US keyboard layout.
package struct Keystroke: Hashable, Sendable {
    package var usage: UInt16
    package var needsShift: Bool

    package init(usage: UInt16, needsShift: Bool) {
        self.usage = usage
        self.needsShift = needsShift
    }
}

/// Maps characters to the keys that type them on a US keyboard layout.
///
/// The device turns these keys into text through its own active input method, so the result matches the
/// characters only while a US English keyboard is active; a Chinese or Japanese input method composes them
/// into candidates instead.
package enum TextKeystrokes {
    /// Unshifted and shifted characters of the keys that are not letters, by Keyboard/Keypad page usage.
    private static let symbolKeys: [(usage: UInt16, unshifted: Character, shifted: Character)] = [
        (0x1E, "1", "!"), (0x1F, "2", "@"), (0x20, "3", "#"), (0x21, "4", "$"), (0x22, "5", "%"),
        (0x23, "6", "^"), (0x24, "7", "&"), (0x25, "8", "*"), (0x26, "9", "("), (0x27, "0", ")"),
        (0x2D, "-", "_"), (0x2E, "=", "+"), (0x2F, "[", "{"), (0x30, "]", "}"), (0x31, "\\", "|"),
        (0x33, ";", ":"), (0x34, "'", "\""), (0x35, "`", "~"), (0x36, ",", "<"), (0x37, ".", ">"),
        (0x38, "/", "?"),
    ]

    private static let keystrokesByCharacter: [Character: Keystroke] = {
        var keystrokes: [Character: Keystroke] = [
            " ": Keystroke(usage: 0x2C, needsShift: false),
            "\t": Keystroke(usage: 0x2B, needsShift: false),
            "\n": Keystroke(usage: 0x28, needsShift: false),
            "\r\n": Keystroke(usage: 0x28, needsShift: false),
        ]
        for (offset, asciiValue) in (UInt8(ascii: "a")...UInt8(ascii: "z")).enumerated() {
            let usage = UInt16(0x04 + offset)
            let lowercase = Character(Unicode.Scalar(asciiValue))
            keystrokes[lowercase] = Keystroke(usage: usage, needsShift: false)
            keystrokes[Character(lowercase.uppercased())] = Keystroke(usage: usage, needsShift: true)
        }
        for symbolKey in symbolKeys {
            keystrokes[symbolKey.unshifted] = Keystroke(usage: symbolKey.usage, needsShift: false)
            keystrokes[symbolKey.shifted] = Keystroke(usage: symbolKey.usage, needsShift: true)
        }
        return keystrokes
    }()

    package static func keystroke(for character: Character) -> Keystroke? {
        keystrokesByCharacter[character]
    }

    /// The keystrokes for the whole text; throws `.unsupportedCharacter` naming the first character a US
    /// keyboard cannot type, before anything is sent.
    package static func keystrokes(for text: String) throws -> [Keystroke] {
        try text.map { character in
            guard let keystroke = keystroke(for: character) else {
                let scalars = character.unicodeScalars
                    .map { "U+\(String($0.value, radix: 16, uppercase: true))" }
                    .joined(separator: " ")
                throw DeviceUseError(
                    .unsupportedCharacter,
                    "\"\(character)\" (\(scalars)) cannot be typed with a US keyboard layout. Paste such text instead: device-use paste, or InputSession.paste(_:options:).")
            }
            return keystroke
        }
    }
}

/// One key going down or up, and when, measured from the start of the sequence.
package struct TimedKeyEvent: Hashable, Sendable {
    package var offset: Duration
    package var usage: UInt16
    package var isDown: Bool

    package init(offset: Duration, usage: UInt16, isDown: Bool) {
        self.offset = offset
        self.usage = usage
        self.isDown = isDown
    }
}

/// Turns key presses into timed key events. Pure: it decides what to send and when, nothing else.
package enum KeystrokePlanner {
    /// How long each key stays down.
    package static let keyHoldDuration = Duration.milliseconds(30)
    /// The pause between one key coming up and the next going down.
    package static let keystrokeGap = Duration.milliseconds(30)
    package static let shiftUsage: UInt16 = 0xE1

    /// Holds `modifiers` down in order, presses `usage`, then releases the modifiers in reverse order.
    package static func keystroke(_ usage: UInt16, modifiers: [UInt16]) -> [TimedKeyEvent] {
        var events = modifiers.map { TimedKeyEvent(offset: .zero, usage: $0, isDown: true) }
        events.append(TimedKeyEvent(offset: .zero, usage: usage, isDown: true))
        events.append(TimedKeyEvent(offset: keyHoldDuration, usage: usage, isDown: false))
        events += modifiers.reversed().map { TimedKeyEvent(offset: keyHoldDuration, usage: $0, isDown: false) }
        return events
    }

    /// Types the keystrokes one after another, holding Shift around those that need it.
    package static func text(_ keystrokes: [Keystroke]) -> [TimedKeyEvent] {
        var events: [TimedKeyEvent] = []
        var start = Duration.zero
        for keystroke in keystrokes {
            let modifiers = keystroke.needsShift ? [shiftUsage] : []
            events += self.keystroke(keystroke.usage, modifiers: modifiers).map { event in
                var shiftedEvent = event
                shiftedEvent.offset += start
                return shiftedEvent
            }
            start += keyHoldDuration + keystrokeGap
        }
        return events
    }
}
