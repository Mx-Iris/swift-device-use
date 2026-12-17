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

            With --restore-pasteboard, device-use first saves the device's pasteboard, every item and type, \
            to a Mac pasteboard of its own (the Mac's own pasteboard is not touched), reads the screen for the \
            prompt after Command-V, and writes the saved pasteboard back once the paste has gone through: when \
            there was no prompt, or once --allow-prompt tapped Allow. When the first reading finds no prompt, \
            it reads the screen again half a second later, in case the prompt is slow to come up. While the \
            prompt still waits for Allow, the pasteboard is not restored and keeps the pasted text, and the \
            output says so. When writing the text or sending Command-V fails, nothing was pasted, and the \
            saved pasteboard is written back before the error is reported.
            """)

    @Argument(help: "The text to paste. Omit it with --stdin.")
    var text: String?

    @Flag(help: "Read the text from standard input instead.")
    var stdin = false

    @Flag(help: "After pasting, tap Allow on the system's paste prompt if it appears.")
    var allowPrompt = false

    @Flag(help: "Save the device's pasteboard before pasting and write it back afterwards.")
    var restorePasteboard = false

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

    /// Says what the paste did, and with --allow-prompt or --restore-pasteboard what became of the prompt
    /// and the pasteboard, such as `Pasted 2 characters, allowed the paste prompt and restored the pasteboard`.
    func perform(on session: InputSession) async throws -> String {
        try await report(on: session).detail
    }

    func report(on session: InputSession) async throws -> InputReport {
        let text = try text ?? readStandardInput()
        var options: PasteOptions = []
        if allowPrompt {
            options.insert(.allowingPrompt)
        }
        if restorePasteboard {
            options.insert(.restoringPasteboard)
        }
        let outcome = try await session.paste(text, options: options)
        let pasted = "Pasted \(text.count) characters"
        guard !options.isEmpty else {
            return InputReport(detail: pasted)
        }
        let record = PasteOutcomeRecord(outcome, restoringPasteboard: restorePasteboard)
        if outcome.promptAppeared && !outcome.promptAllowed {
            // Only --restore-pasteboard without --allow-prompt leaves the prompt waiting.
            return InputReport(
                detail: "\(pasted) and left the paste prompt waiting without restoring the pasteboard",
                note: "The device pasteboard holds the pasted text until it is restored or replaced.",
                pasteOutcome: record)
        }
        let restored = outcome.pasteboardWasEmpty ? "emptied the pasteboard again" : "restored the pasteboard"
        let detail = switch (outcome.promptAllowed, outcome.pasteboardRestored) {
        case (true, true): "\(pasted), allowed the paste prompt and \(restored)"
        case (true, false): "\(pasted) and allowed the paste prompt"
        case (false, true): "\(pasted) without a paste prompt and \(restored)"
        case (false, false): "\(pasted) without a paste prompt"
        }
        // devicectl cannot remove every item, so "emptied" needs saying what is left.
        let note = outcome.pasteboardWasEmpty
            ? "It was empty before; it now holds one empty text item, the closest to empty devicectl can leave it."
            : nil
        return InputReport(detail: detail, note: note, pasteOutcome: record)
    }

    func run() async throws {
        try await performInput(self)
    }
}

/// What `paste` reports about the paste prompt and the pasteboard in JSON, with `--allow-prompt` or
/// `--restore-pasteboard`.
struct PasteOutcomeRecord: Encodable, Equatable {
    /// The system asked whether the app may paste.
    var promptAppeared: Bool
    /// The prompt appeared and device-use tapped Allow.
    var promptAllowed: Bool
    /// The device pasteboard holds what it held before the paste again. `nil`, leaving the key out,
    /// without `--restore-pasteboard`.
    var pasteboardRestored: Bool?
    /// `true` when the device pasteboard was empty before the paste, so restoring it left one empty text
    /// item; `nil`, leaving the key out, otherwise.
    var pasteboardWasEmpty: Bool?

    init(_ outcome: PasteOutcome, restoringPasteboard: Bool) {
        promptAppeared = outcome.promptAppeared
        promptAllowed = outcome.promptAllowed
        pasteboardRestored = restoringPasteboard ? outcome.pasteboardRestored : nil
        pasteboardWasEmpty = restoringPasteboard && outcome.pasteboardWasEmpty ? true : nil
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
    /// Every modifier's name, in the order `--modifiers` lists them in its help.
    static let orderedModifiers: [(name: String, flag: KeyModifierFlags)] = [
        ("command", .command), ("shift", .shift), ("option", .option), ("control", .control),
    ]

    static let namedModifiers = Dictionary(uniqueKeysWithValues: orderedModifiers.map { modifier in (modifier.name, modifier.flag) })

    var flags: KeyModifierFlags

    /// The names of the modifiers held, in the order of ``orderedModifiers`` whatever order they were given in,
    /// such as `command and shift` or `command, option and control`.
    var spokenNames: String {
        let names = Self.orderedModifiers.filter { modifier in flags.contains(modifier.flag) }.map(\.name)
        guard let lastName = names.last, names.count > 1 else {
            return names.first ?? ""
        }
        return names.dropLast().joined(separator: ", ") + " and " + lastName
    }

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
        guard let modifiers, !modifiers.flags.isEmpty else {
            return "Pressed key \(key.name)"
        }
        return "Pressed key \(key.name) with \(modifiers.spokenNames)"
    }

    func run() async throws {
        try await performInput(self)
    }
}
