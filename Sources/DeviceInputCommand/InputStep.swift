import ArgumentParser
import DeviceInput
import Foundation

/// One input action of the command line: a subcommand on its own, or one line of a `run` script.
///
/// A conforming command keeps its action in ``perform(on:)`` and its `run()` is a single call to
/// ``performInput(_:)``, so a single command and a script line send exactly the same input.
protocol InputStep: ParsableCommand {
    /// The session options given with the step. Inside a script they stay at their defaults.
    var options: SessionOptions { get }

    /// Whether the step reads its text from standard input, which a script cannot offer.
    var readsStandardInput: Bool { get }

    /// Sends the step's input through `session` and describes what it did, such as
    /// "Tapped pixel (509.0, 818.0)".
    func perform(on session: InputSession) async throws -> String
}

extension InputStep {
    var readsStandardInput: Bool {
        false
    }

    /// The name results report, the same as the subcommand's name.
    static var actionName: String {
        configuration.commandName ?? String(describing: Self.self)
    }
}

/// Starts a session, performs one step and prints the outcome. Failures print to standard error (or as
/// JSON to standard output with `--json`) and exit with status 1.
func performInput(_ step: some InputStep, to streams: OutputStreams = .process) async throws {
    let options = step.options
    do {
        let session = try await InputSession(device: options.device, configuration: options.configuration)
        let detail = try await step.perform(on: session)
        let result = ActionResult(action: type(of: step).actionName, device: session.device.name, detail: detail)
        streams.standardOutput(
            CommandOutput.render(success: result, humanReadable: "\(detail) on \(session.device.name).", json: options.json))
    } catch {
        streams.writeFailure(CommandOutput.render(failure: error, json: options.json), json: options.json)
        throw ExitCode.failure
    }
}
