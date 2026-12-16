import ArgumentParser

/// A `run` script, parsed and checked before anything is sent.
///
/// Each line is one step, written like a `device-use` subcommand without the `device-use` prefix, or
/// `wait <seconds>`. Blank lines and comments are skipped.
struct InputScript {
    struct Step {
        enum Action {
            case input(any InputStep)
            case wait(Duration)
        }

        /// The line of the script the step came from, counting from 1.
        var lineNumber: Int
        var action: Action
    }

    var steps: [Step]

    /// The names a script line can start with, in the order help text lists them.
    static var stepNames: [String] {
        // A closure, not the key path `\.configuration.commandName`: Swift 6.4.2 crashes in SILGen lowering a
        // key path whose root is a metatype existential (`any ParsableCommand.Type`).
        ScriptStepParser.configuration.subcommands.compactMap { stepType in stepType.configuration.commandName }
    }

    /// Parses every line; throws for the first line that is not a valid step.
    init(parsing text: String) throws(ScriptSyntaxError) {
        var steps: [Step] = []
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (lineIndex, line) in lines.enumerated() {
            let lineNumber = lineIndex + 1
            if let action = try Self.action(parsing: line, lineNumber: lineNumber) {
                steps.append(Step(lineNumber: lineNumber, action: action))
            }
        }
        self.steps = steps
    }

    /// Parses one line; `nil` for a line without a step.
    private static func action(parsing line: Substring, lineNumber: Int) throws(ScriptSyntaxError) -> Step.Action? {
        let words: [String]
        do {
            words = try ScriptTokenizer.words(in: line)
        } catch {
            throw ScriptSyntaxError(lineNumber: lineNumber, message: error.message)
        }
        guard let stepName = words.first else {
            return nil
        }
        guard stepNames.contains(stepName) else {
            throw ScriptSyntaxError(
                lineNumber: lineNumber,
                message: "unknown step \"\(stepName)\"; steps are \(stepNames.joined(separator: ", "))")
        }

        let helpRequested = ScriptSyntaxError(
            lineNumber: lineNumber,
            message: "help is not available inside a script; run device-use help \(stepName)")
        let command: any ParsableCommand
        do {
            command = try ScriptStepParser.parseAsRoot(words)
        } catch is CleanExit {
            throw helpRequested
        } catch {
            throw ScriptSyntaxError(lineNumber: lineNumber, message: ScriptStepParser.message(for: error))
        }

        switch command {
        case let waitStep as WaitStep:
            return .wait(.seconds(waitStep.seconds))
        case let inputStep as any InputStep:
            let options = inputStep.options
            if options.device != nil || options.json || options.settleDuration != nil {
                throw ScriptSyntaxError(
                    lineNumber: lineNumber,
                    message: "--device, --json and --settle-duration apply to the whole script; give them to device-use run")
            }
            if inputStep.readsStandardInput {
                throw ScriptSyntaxError(
                    lineNumber: lineNumber,
                    message: "--stdin is not available inside a script; write the text on the line")
            }
            return .input(inputStep)
        default:
            // The first word is a step name, so anything else is ArgumentParser's own help command, which
            // `--help` and `-h` parse into.
            throw helpRequested
        }
    }
}

/// The first line of a script that is not a valid step.
struct ScriptSyntaxError: Error, Equatable, CustomStringConvertible {
    var lineNumber: Int
    var message: String

    var description: String {
        "line \(lineNumber): \(message)"
    }
}

/// The root that parses one script line: the input commands plus `wait`, and nothing else.
struct ScriptStepParser: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "step",
        subcommands: [
            TapCommand.self, DoubleTapCommand.self, LongPressCommand.self, SwipeCommand.self, DragCommand.self,
            PinchCommand.self, RotateCommand.self, TouchCommand.self, ButtonCommand.self, TypeCommand.self,
            KeyCommand.self, PasteCommand.self, ScreenshotCommand.self, FindTextCommand.self,
            WaitForTextCommand.self, WaitForStableScreenCommand.self, InstallCommand.self, LaunchCommand.self,
            TerminateCommand.self,
            UninstallCommand.self, OpenURLCommand.self, OrientationCommand.self, WaitStep.self,
        ])
}

/// `wait <seconds>`: pauses a script without sending input. Only scripts have it.
struct WaitStep: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "wait", abstract: "Pause the script.")

    @Argument(help: "How long to wait, in seconds.")
    var seconds: Double

    func validate() throws {
        _ = try secondsDuration(seconds, optionName: "wait")
    }
}
