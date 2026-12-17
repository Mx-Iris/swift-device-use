import ArgumentParser
import DeviceUse
import Foundation

/// Decides where a parsed command runs: in the background process, which keeps the connection to each
/// device between commands, or in this process.
enum CommandRouting {
    /// The environment variable that keeps every command in its own process when set to anything but an
    /// empty string or `0`.
    static let noDaemonVariable = "DEVICE_USE_NO_DAEMON"

    /// Whether `command` runs in the background process: every command that sends input or reads the screen,
    /// and `run`. `devices`, `daemon`, help and the version stay here, as does everything when `environment`
    /// sets ``noDaemonVariable``.
    static func usesDaemon(_ command: any ParsableCommand, environment: [String: String]) -> Bool {
        if let value = environment[noDaemonVariable], !value.isEmpty, value != "0" {
            return false
        }
        return command is RunCommand || command is any InputStep
    }

    /// Whether `command` reads its standard input, which the client then reads in full and sends along.
    static func readsStandardInput(_ command: any ParsableCommand) -> Bool {
        if let runCommand = command as? RunCommand {
            return runCommand.scriptPath == nil || runCommand.scriptPath == "-"
        }
        return (command as? any InputStep)?.readsStandardInput ?? false
    }

    /// Whether `command` reports in JSON, which a failure the client reports itself follows too.
    static func writesJSON(_ command: any ParsableCommand) -> Bool {
        if let runCommand = command as? RunCommand {
            return runCommand.options.json
        }
        return (command as? any InputStep)?.options.json ?? false
    }

    /// The line written to standard error when the client runs a command itself because no background
    /// process took it.
    static func fallbackNotice(reason: String) -> String {
        "device-use: the background process is unavailable (\(reason)); running this command on its own."
    }
}

extension DeviceUseCommandLine {
    /// Runs `command` through the background process. Returns only when no background process took it, so
    /// the caller runs it itself; otherwise exits with the command's status.
    static func runInDaemon(_ command: any ParsableCommand, arguments: [String], standardInput: Data?) async {
        let reason: String
        do {
            let client = try DaemonClient.live(version: configuration.version)
            let request = DaemonRunRequest(
                arguments: arguments,
                workingDirectory: FileManager.default.currentDirectoryPath,
                standardInput: standardInput,
                clientDigest: client.files.identity.digest)
            switch try await client.run(request, streams: .process) {
            case .finished(let exitCode):
                Foundation.exit(exitCode)
            case .unavailable(let unavailableReason):
                reason = unavailableReason
            }
        } catch let error as DeviceUseError where error.code == .resultUnknown {
            let json = CommandRouting.writesJSON(command)
            OutputStreams.process.writeFailure(CommandOutput.render(failure: error, json: json), json: json)
            Foundation.exit(ExitCode.failure.rawValue)
        } catch {
            reason = String(describing: error)
        }
        OutputStreams.process.standardError(CommandRouting.fallbackNotice(reason: reason))
    }

    /// Runs `command` in this process, with `standardInput` when the client already read it, and exits.
    static func runInProcess(_ command: any ParsableCommand, standardInput: Data?) async -> Never {
        do {
            try await CommandEnvironment.$standardInput.withValue(standardInput) {
                var command = command
                if var asyncCommand = command as? any AsyncParsableCommand {
                    try await asyncCommand.run()
                } else {
                    try command.run()
                }
            }
        } catch {
            exit(withError: error)
        }
        exit()
    }
}
