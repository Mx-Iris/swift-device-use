import ArgumentParser
import Foundation
import DeviceUse

struct TypeCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(
        commandName: "type",
        abstract: "Type text with the keys of a US keyboard.",
        discussion: """
            The device feeds the keys to its active input method: with a Chinese or Japanese keyboard active \
            the letters become candidates rather than text. Use `paste` for exact text or for characters a US \
            keyboard cannot type. Put `--` before text that starts with a hyphen.
            """)

    @Argument(help: "The text to type. Omit it with --stdin.")
    var text: String?

    @Flag(help: "Read the text from standard input instead.")
    var stdin = false

    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    func validate() throws {
        guard (text == nil) == stdin else {
            throw ValidationError("Give the text as an argument or with --stdin, not both or neither.")
        }
    }

    var readsStandardInput: Bool {
        stdin
    }

    func perform(on session: InputSession) async throws -> String {
        let text = try text ?? readStandardInput()
        try await session.typeText(text)
        return "Typed \(text.count) characters"
    }

    func run() async throws {
        try await performInput(self)
    }
}

struct PasteCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(
        commandName: "paste",
        abstract: "Enter text exactly as given by pasting it.",
        discussion: """
            Writes the text to the device's pasteboard, replacing what is there, then presses Command-V. A text \
            field must have the keyboard focus.

            The first time an app pastes, iOS may ask whether to allow it (“Allow Paste”), and the text \
            appears only after Allow. With --allow-prompt, half a second after Command-V device-use reads the \
            screen with Vision and, when the prompt is there, taps Allow, saying whether it did. When the \
            prompt is there but its Allow button cannot be read, it fails with textNotFound: the text was \
            sent, and Allow is left to tap.
            """)

    @Argument(help: "The text to paste. Omit it with --stdin.")
    var text: String?

    @Flag(help: "Read the text from standard input instead.")
    var stdin = false

    @Flag(help: "After pasting, tap Allow on the system's paste prompt if it appears.")
    var allowPrompt = false

    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    func validate() throws {
        guard (text == nil) == stdin else {
            throw ValidationError("Give the text as an argument or with --stdin, not both or neither.")
        }
    }

    var readsStandardInput: Bool {
        stdin
    }

    /// Says what the paste did, and with --allow-prompt what became of the prompt, such as
    /// `Pasted 2 characters and allowed the paste prompt`.
    func perform(on session: InputSession) async throws -> String {
        try await report(on: session).detail
    }

    func report(on session: InputSession) async throws -> InputReport {
        let text = try text ?? readStandardInput()
        let options: PasteOptions = allowPrompt ? .allowingPrompt : []
        let outcome = try await session.paste(text, options: options)
        var detail = "Pasted \(text.count) characters"
        guard !options.isEmpty else {
            return InputReport(detail: detail)
        }
        detail += outcome.promptAllowed ? " and allowed the paste prompt" : " without a paste prompt"
        return InputReport(detail: detail, pasteOutcome: PasteOutcomeRecord(outcome))
    }

    func run() async throws {
        try await performInput(self)
    }
}

/// What `paste` reports about the paste prompt in JSON, with `--allow-prompt`.
struct PasteOutcomeRecord: Encodable, Equatable {
    /// The system asked whether the app may paste.
    var promptAppeared: Bool
    /// The prompt appeared and device-use tapped Allow.
    var promptAllowed: Bool

    init(_ outcome: PasteOutcome) {
        promptAppeared = outcome.promptAppeared
        promptAllowed = outcome.promptAllowed
    }
}

/// A key named on the command line: a key name or a single character typed without Shift.
struct KeyArgument: ExpressibleByArgument {
    static let namedKeys: [String: KeyboardKey] = [
        "return": .return, "escape": .escape, "delete": .delete, "tab": .tab, "space": .space,
        "forward-delete": .forwardDelete, "home": .home, "end": .end, "page-up": .pageUp, "page-down": .pageDown,
        "up": .upArrow, "down": .downArrow, "left": .leftArrow, "right": .rightArrow,
    ]

    var key: KeyboardKey
    var name: String

    init?(argument: String) {
        if let key = Self.namedKeys[argument] {
            self.key = key
        } else if argument.count == 1, let character = argument.first, let key = KeyboardKey(character: character) {
            self.key = key
        } else {
            return nil
        }
        name = argument
    }

    static var allValueStrings: [String] {
        namedKeys.keys.sorted()
    }
}

/// Modifier keys named on the command line, separated by commas.
struct ModifierList: ExpressibleByArgument {
    static let namedModifiers: [String: KeyModifierFlags] = [
        "command": .command, "shift": .shift, "option": .option, "control": .control,
    ]

    var flags: KeyModifierFlags

    init?(argument: String) {
        var flags: KeyModifierFlags = []
        for name in argument.split(separator: ",") {
            guard let modifier = Self.namedModifiers[name.trimmingCharacters(in: .whitespaces)] else {
                return nil
            }
            flags.insert(modifier)
        }
        self.flags = flags
    }
}

struct KeyCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(
        commandName: "key",
        abstract: "Press one key, optionally with modifiers, as for a keyboard shortcut.",
        discussion: "Keys: \(KeyArgument.allValueStrings.joined(separator: ", ")), or one character typed without Shift.")

    @Argument(help: "The key to press.")
    var key: KeyArgument

    @Option(help: "Modifiers to hold, separated by commas: command, shift, option, control.")
    var modifiers: ModifierList?

    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    func perform(on session: InputSession) async throws -> String {
        try await session.typeKey(key.key, modifierFlags: modifiers?.flags ?? [])
        return "Pressed key \(key.name)"
    }

    func run() async throws {
        try await performInput(self)
    }
}
