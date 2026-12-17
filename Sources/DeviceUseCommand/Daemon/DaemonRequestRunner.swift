import ArgumentParser
import DeviceUse
import Foundation

/// Runs a command line in the background process as it would run in its own process, on the device's
/// session from the pool, with the client's working directory and standard input, and its output sent back
/// line by line.
struct DaemonRequestRunner: DaemonRunHandling {
    let sessionPool: DeviceSessionPool

    func run(_ request: DaemonRunRequest, emit: @escaping @Sendable (DaemonEvent) -> Void) async -> DaemonRunResult {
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

    /// Parses `arguments` and runs the command. Parsing happens here again, in the request's environment,
    /// so relative paths are checked against the client's working directory.
    private func execute(_ arguments: [String], streams: OutputStreams) async -> DaemonRunResult {
        let command: any ParsableCommand
        do {
            command = try DeviceUseCommandLine.parseAsRoot(arguments)
        } catch {
            return .finished(exitCode: report(error, to: streams))
        }
        let failureRecorder = CommandFailureRecorder()
        let outcome: PooledCommandOutcome<Bool>
        do {
            outcome = try await CommandEnvironment.$failureRecorder.withValue(failureRecorder) {
                switch command {
                case let runCommand as RunCommand:
                    let scriptText = try runCommand.readScriptText()
                    return try await sessionPool.withSession(
                        device: runCommand.options.device,
                        configuration: runCommand.options.configuration,
                        sendsInput: true,
                        failureRecorder: failureRecorder
                    ) { startSession in
                        try await runCommand.execute(
                            scriptText: scriptText, startSession: startSession, clock: ContinuousClock(), streams: streams)
                        return true
                    }
                case let step as any InputStep:
                    return try await sessionPool.withSession(
                        device: step.options.device,
                        configuration: step.options.configuration,
                        // Only screenshot, find-text, wait-for-text and wait-for-stable-screen have no
                        // --screenshot; they read the screen and send nothing.
                        sendsInput: step.screenshotAfterInput != nil,
                        failureRecorder: failureRecorder
                    ) { startSession in
                        try await performInput(step, to: streams, startSession: startSession)
                        return true
                    }
                default:
                    throw ValidationError("device-use \(arguments.first ?? "") does not run in the background process.")
                }
            }
        } catch {
            let exitCode = report(error, to: streams)
            let connectionLost = failureRecorder.codes.contains(where: DeviceSessionPool.connectionLossCodes.contains)
            return connectionLost ? .finishedNeedingRestart(exitCode: exitCode) : .finished(exitCode: exitCode)
        }
        switch outcome {
        case .ran(_, let connectionLost):
            let exitCode = ExitCode.success.rawValue
            return connectionLost ? .finishedNeedingRestart(exitCode: exitCode) : .finished(exitCode: exitCode)
        case .connectionStale(let reason):
            return .declinedNeedingRestart(reason: reason)
        case .cancelledBeforeRunning:
            return .declined(reason: "The background process is stopping.")
        }
    }

    /// Writes `error` as ArgumentParser would when a command fails with it, and returns its exit status. A
    /// command that already wrote its failure throws `ExitCode`, which adds nothing.
    private func report(_ error: any Error, to streams: OutputStreams) -> Int32 {
        if let exitCode = error as? ExitCode {
            return exitCode.rawValue
        }
        if error is CancellationError {
            streams.standardError(CommandOutput.render(failure: error, json: false))
            return ExitCode.failure.rawValue
        }
        let message = DeviceUseCommandLine.fullMessage(for: error)
        if !message.isEmpty {
            streams.standardError(message)
        }
        return DeviceUseCommandLine.exitCode(for: error).rawValue
    }
}
