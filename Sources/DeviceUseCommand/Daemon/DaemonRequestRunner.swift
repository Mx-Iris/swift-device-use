import ArgumentParser
import DeviceUse
import Foundation

/// Runs a command line in the background process as it would run in its own process, on the device's
/// session from the pool, with the client's working directory and standard input, and its output sent back
/// line by line.
struct DaemonRequestRunner: DaemonRunHandling {
    let sessionPool: DeviceSessionPool

    func run(_ request: DaemonRunRequest, emit: @escaping @Sendable (DaemonEvent) -> Void) async -> Int32 {
        let streams = OutputStreams(
            standardOutput: { line in emit(.output(stream: .standardOutput, line: line)) },
            standardError: { line in emit(.output(stream: .standardError, line: line)) })
        let workingDirectory = URL(filePath: request.workingDirectory, directoryHint: .isDirectory)
        return await CommandEnvironment.$workingDirectory.withValue(workingDirectory) {
            await CommandEnvironment.$standardInput.withValue(request.standardInput) {
                // A pooled session outlives turns of the interface, so every command reads the orientation
                // the interface is in now rather than the one the session started with.
                await InputStepContext.$readsScreenOrientationFreshly.withValue(true) {
                    await execute(request.arguments, streams: streams)
                }
            }
        }
    }

    func deviceNames() async -> [String] {
        await sessionPool.deviceNames()
    }

    /// Parses `arguments` and runs the command, returning its exit status. Parsing happens here again, in
    /// the request's environment, so relative paths are checked against the client's working directory.
    private func execute(_ arguments: [String], streams: OutputStreams) async -> Int32 {
        let command: any ParsableCommand
        do {
            command = try DeviceUseCommandLine.parseAsRoot(arguments)
        } catch {
            return report(error, to: streams)
        }
        let failureRecorder = CommandFailureRecorder()
        do {
            try await CommandEnvironment.$failureRecorder.withValue(failureRecorder) {
                switch command {
                case let runCommand as RunCommand:
                    let scriptText = try runCommand.readScriptText()
                    try await sessionPool.withSession(
                        device: runCommand.options.device,
                        configuration: runCommand.options.configuration,
                        sendsInput: true,
                        failureRecorder: failureRecorder
                    ) { startSession in
                        try await runCommand.execute(
                            scriptText: scriptText, startSession: startSession, clock: ContinuousClock(), streams: streams)
                    }
                case let step as any InputStep:
                    try await sessionPool.withSession(
                        device: step.options.device,
                        configuration: step.options.configuration,
                        // Only screenshot, find-text, wait-for-text and wait-for-stable-screen have no
                        // --screenshot; they read the screen and send nothing.
                        sendsInput: step.screenshotAfterInput != nil,
                        failureRecorder: failureRecorder
                    ) { startSession in
                        try await performInput(step, to: streams, startSession: startSession)
                    }
                default:
                    throw ValidationError("device-use \(arguments.first ?? "") does not run in the background process.")
                }
            }
            return ExitCode.success.rawValue
        } catch {
            return report(error, to: streams)
        }
    }

    /// Writes `error` as ArgumentParser would when a command fails with it, and returns its exit status. A
    /// command that already wrote its failure throws `ExitCode`, which adds nothing.
    private func report(_ error: any Error, to streams: OutputStreams) -> Int32 {
        if let exitCode = error as? ExitCode {
            return exitCode.rawValue
        }
        let message = DeviceUseCommandLine.fullMessage(for: error)
        if !message.isEmpty {
            streams.standardError(message)
        }
        return DeviceUseCommandLine.exitCode(for: error).rawValue
    }
}
