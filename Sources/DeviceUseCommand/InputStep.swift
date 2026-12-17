import ArgumentParser
import DeviceUse
import Foundation

/// One input action of the command line: a subcommand on its own, or one line of a `run` script.
///
/// A conforming command keeps its action in ``perform(on:)`` and its `run()` is a single call to
/// ``performInput(_:to:clock:startSession:)``, so a single command and a script line send exactly the same input.
protocol InputStep: ParsableCommand {
    /// The session options given with the step. Inside a script they stay at their defaults.
    var options: SessionOptions { get }

    /// `--screenshot` and `--screenshot-delay` as given with the step; `nil` for a step that has neither,
    /// which is only `screenshot`.
    var screenshotAfterInput: ScreenshotAfterInputOptions? { get }

    /// Whether the step reads its text from standard input, which a script cannot offer.
    var readsStandardInput: Bool { get }

    /// Sends the step's input through `session` and describes what it did, such as
    /// "Tapped pixel (509.0, 818.0)".
    func perform(on session: InputSession) async throws -> String

    /// Sends the step's input through `session` when it runs as a command on its own, and describes what it
    /// did. By default this is what ``perform(on:)`` returns; a step with more to tell overrides it.
    func report(on session: InputSession) async throws -> InputReport

    /// Runs the step as a line of a script: what ``perform(on:)`` does, plus the full screenshot the step
    /// saved of its own accord, which `run --screenshot-each` copies instead of taking another. By default a
    /// step saves none; `screenshot` (without `--region`), `find-text --screenshot` and
    /// `wait-for-stable-screen --screenshot` do.
    func performAsScriptLine(on session: InputSession) async throws -> ScriptLineOutcome
}

/// What a step reports when it runs as a line of a script.
struct ScriptLineOutcome: Equatable {
    /// What the step did, as ``InputStep/perform(on:)`` describes it.
    var detail: String
    /// A full screenshot the step saved of its own accord after it acted; `nil` when it saved none. Not the
    /// screenshot `--screenshot` takes after a step's input, which the runner takes itself.
    var savedScreenshot: ScreenshotRecord? = nil
}

/// What the caller of a step tells it beyond the session, for the duration of the step.
enum InputStepContext {
    /// Whether a step that reads coordinates with `--orientation auto` reads the interface's orientation from
    /// the device before it acts, instead of using the one the session started with. A caller whose session
    /// outlives a turn of the interface sets it; a command on its own leaves it unset.
    @TaskLocal static var readsScreenOrientationFreshly = false
}

/// What a step run as a command on its own reports.
struct InputReport: Equatable {
    /// What the step did, as ``InputStep/perform(on:)`` describes it.
    var detail: String
    /// A sentence printed after the description, such as a hint about the result. JSON leaves it out.
    var note: String? = nil
    /// Whether a screenshot came out landscape on a portrait screen; only `screenshot` and `find-text` set it.
    var landscape: Bool? = nil
    /// The orientation the interface was in when the step took its screenshot; only `screenshot` sets it.
    var orientation: ScreenOrientation? = nil
    /// The screenshot the step itself saved, such as the one `find-text --screenshot` read. The step gives
    /// any hint about it in ``note``.
    var screenshot: ScreenshotRecord? = nil
    /// The lines of text the step read off the screen, listed before the description; only `find-text`
    /// sets it.
    var texts: [RecognizedTextRecord]? = nil
    /// What became of the paste prompt and the pasteboard; only `paste --allow-prompt` and
    /// `paste --restore-pasteboard` set it.
    var pasteOutcome: PasteOutcomeRecord? = nil
    /// The part of the screenshot `screenshot --region` saved; only that command sets it.
    var region: PixelRegionRecord? = nil
}

extension InputStep {
    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        nil
    }

    var readsStandardInput: Bool {
        false
    }

    func report(on session: InputSession) async throws -> InputReport {
        InputReport(detail: try await perform(on: session))
    }

    func performAsScriptLine(on session: InputSession) async throws -> ScriptLineOutcome {
        ScriptLineOutcome(detail: try await perform(on: session))
    }

    /// The name results report, the same as the subcommand's name.
    static var actionName: String {
        configuration.commandName ?? String(describing: Self.self)
    }
}

/// Starts a session, performs one step and prints the outcome. When the step asks for a screenshot with
/// `--screenshot`, waits `--screenshot-delay` on `clock` after the input was delivered, saves the
/// screenshot over the same session and reports it after the step's own result. Failures print to standard
/// error (or as JSON to standard output with `--json`) and exit with status 1; a failed screenshot after a
/// delivered input says the input was delivered. A step whose input fails takes no screenshot.
///
/// `startSession` replaces the connection to the device chosen by `--device`, so tests can run a step on
/// a recording session.
func performInput(
    _ step: some InputStep,
    to streams: OutputStreams = .process,
    clock: any Clock<Duration> = ContinuousClock(),
    startSession: (() async throws -> InputSession)? = nil
) async throws {
    let options = step.options
    do {
        let session: InputSession
        if let startSession {
            session = try await startSession()
        } else {
            session = try await InputSession(device: options.device, configuration: options.configuration)
        }
        let report = try await step.report(on: session)
        var screenshotAfterInputRecord: ScreenshotRecord? = nil
        if let screenshotRequest = step.screenshotAfterInput?.request {
            screenshotAfterInputRecord = try await screenshotRequest.capture(
                afterInputDescribedAs: report.detail, from: session, clock: clock)
        }
        let screenshotRecord = screenshotAfterInputRecord ?? report.screenshot
        let result = ActionResult(
            action: type(of: step).actionName,
            device: session.device.name,
            detail: report.detail,
            landscape: screenshotAfterInputRecord?.landscape ?? report.landscape,
            orientation: report.orientation?.description,
            screenshot: screenshotRecord,
            texts: report.texts,
            pasteOutcome: report.pasteOutcome,
            region: report.region)
        var sentences = ["\(report.detail) on \(session.device.name)."]
        if let note = report.note {
            sentences.append(note)
        }
        if let screenshotRecord {
            sentences.append("\(screenshotRecord.detail).")
        }
        if let landscapeNote = screenshotAfterInputRecord?.landscapeNote {
            sentences.append(landscapeNote)
        }
        let textRows = report.texts?.map(\.humanReadable) ?? []
        let humanReadable = (textRows + [sentences.joined(separator: " ")]).joined(separator: "\n")
        streams.standardOutput(CommandOutput.render(success: result, humanReadable: humanReadable, json: options.json))
    } catch {
        CommandEnvironment.recordFailure(error)
        streams.writeFailure(CommandOutput.render(failure: error, json: options.json), json: options.json)
        throw ExitCode.failure
    }
}
