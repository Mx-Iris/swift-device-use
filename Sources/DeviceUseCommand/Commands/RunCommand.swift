import ArgumentParser
import DeviceUse
import Foundation

struct RunCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "run",
        abstract: "Run a script of input steps over one connection.",
        discussion: """
            Each line is one step, written like a device-use subcommand without the "device-use" prefix: \
            \(InputScript.stepNames.filter { stepName in stepName != WaitStep.configuration.commandName }.joined(separator: ", ")), \
            plus `wait <seconds>` to pause. \
            Words split like a shell without expansions: quote text with spaces, and `#` starts a comment. \
            The whole script is checked before anything is sent, and the run stops at the first step that \
            fails. --device and --json apply to the whole script; steps cannot take them or --stdin.
            """)

    @Argument(help: "The script file. Omit it or pass - to read standard input.")
    var scriptPath: String?

    @Option(
        name: .customLong("screenshot-each"),
        help: ArgumentHelp(
            "Save a screenshot after every step but wait into this folder, as line-<N>.png: a copy of a full screenshot the step saved itself, else taken 0.5 seconds after a step that sends input and at once after one that only reads the screen. A failing step leaves line-<N>-failed.png. The folder must exist.",
            valueName: "folder"))
    var screenshotEachFolder: String?

    @Option(
        name: .customLong("screenshot-on-failure"),
        help: ArgumentHelp(
            "When a step fails, save a screenshot taken right after the failure here. An existing file is replaced; the folder must exist.",
            valueName: "path"))
    var screenshotOnFailurePath: String?

    @OptionGroup var options: SessionOptions

    func validate() throws {
        if let screenshotEachFolder {
            var isFolder: ObjCBool = false
            let folderPath = CommandEnvironment.resolvedURL(forPath: screenshotEachFolder).path(percentEncoded: false)
            guard FileManager.default.fileExists(atPath: folderPath, isDirectory: &isFolder), isFolder.boolValue else {
                throw ValidationError("The folder \(screenshotEachFolder) for --screenshot-each does not exist.")
            }
        }
        if let screenshotOnFailurePath {
            _ = try ScreenshotDestination(validating: screenshotOnFailurePath)
        }
    }

    func run() async throws {
        let options = options
        try await execute(
            scriptText: try readScriptText(),
            startSession: { try await InputSession(device: options.device, configuration: options.configuration) },
            clock: ContinuousClock(),
            streams: .process)
    }

    /// The script from the file, or from standard input when no path or `-` is given.
    func readScriptText() throws -> String {
        guard let scriptPath, scriptPath != "-" else {
            return try readStandardInput()
        }
        do {
            return try String(contentsOf: CommandEnvironment.resolvedURL(forPath: scriptPath), encoding: .utf8)
        } catch {
            throw ValidationError("Cannot read the script at \(scriptPath): \(error.localizedDescription)")
        }
    }

    /// Everything `run` does once it has the script text. The session, the clock and the output streams
    /// come from the caller so tests can run a script without a device.
    ///
    /// A script that does not parse, or has no steps, throws `ValidationError` (exit status 64) before
    /// `startSession` is called. A failure to connect or a failing step is written to `streams` and throws
    /// `ExitCode.failure`.
    func execute(
        scriptText: String,
        startSession: () async throws -> InputSession,
        clock: any Clock<Duration>,
        streams: OutputStreams
    ) async throws {
        let script: InputScript
        do {
            script = try InputScript(parsing: scriptText)
        } catch {
            throw ValidationError(error.description)
        }
        guard !script.steps.isEmpty else {
            throw ValidationError("The script has no steps.")
        }

        let json = options.json
        let session: InputSession
        do {
            session = try await startSession()
        } catch {
            CommandEnvironment.recordFailure(error)
            streams.writeFailure(CommandOutput.render(failure: error, json: json), json: json)
            throw ExitCode.failure
        }

        let runner = ScriptRunner(
            session: session,
            clock: clock,
            stepScreenshotFolder: screenshotEachFolder,
            failureScreenshotPath: screenshotOnFailurePath,
            stepFinished: { result in
                if !json {
                    streams.standardOutput(result.humanReadable)
                }
            })
        do {
            let results = try await runner.run(script)
            let stepCountText = results.count == 1 ? "1 step" : "\(results.count) steps"
            streams.standardOutput(CommandOutput.render(
                success: ScriptResult(device: session.device.name, steps: results),
                humanReadable: "Ran \(stepCountText) on \(session.device.name).",
                json: json))
        } catch {
            CommandEnvironment.recordFailure(error.underlyingError)
            streams.writeFailure(CommandOutput.render(scriptFailure: error, stepCount: script.steps.count, json: json), json: json)
            throw ExitCode.failure
        }
    }
}
