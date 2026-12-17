import ArgumentParser
import DeviceUse
import Foundation

/// What a successful input command reports.
struct ActionResult: Encodable, Equatable {
    var action: String
    var device: String
    var detail: String
    /// Whether a screenshot came out landscape on a portrait screen; set by `screenshot`, by `find-text` and
    /// by a step run with `--screenshot`. `nil` leaves the key out.
    var landscape: Bool? = nil
    /// The orientation the interface was in when `screenshot` took its screenshot, such as `landscape-left`;
    /// only `screenshot` sets it. `nil` leaves the key out.
    var orientation: String? = nil
    /// The screenshot `--screenshot` saved: after the input, or for `find-text` the one it read. `nil`
    /// leaves the key out.
    var screenshot: ScreenshotRecord? = nil
    /// The lines of text `find-text` read off the screen. `nil` leaves the key out.
    var texts: [RecognizedTextRecord]? = nil
    /// Whether the paste prompt appeared and was allowed, and whether the pasteboard was restored; set by
    /// `paste --allow-prompt` and `paste --restore-pasteboard`. `nil` leaves the key out.
    var pasteOutcome: PasteOutcomeRecord? = nil
    /// The part of the screenshot `screenshot --region` saved, in the screenshot's pixels. `nil` leaves the
    /// key out.
    var region: PixelRegionRecord? = nil
}

/// The JSON object printed with `--json`: `{"ok": true, "data": …}` or `{"ok": false, "error": …}`, the
/// same envelope sim-use uses.
struct CommandEnvelope<Payload: Encodable>: Encodable {
    struct Failure: Encodable, Equatable {
        var code: String
        var message: String
        /// The script line that failed; only `run` sets it. `nil` leaves the key out.
        var line: Int? = nil
        /// How many script steps finished before the failure; only `run` sets it. `nil` leaves the key out.
        var completedSteps: Int? = nil
        /// `true` when the step's input reached the device and only the screenshot after it failed, so the
        /// caller must not send the input again. `nil` leaves the key out.
        var inputDelivered: Bool? = nil
        /// The screenshot `run --screenshot-on-failure` or `--screenshot-each` saved right after the failing
        /// step. `nil` leaves the key out.
        var failureScreenshot: ScreenshotRecord? = nil
    }

    var ok: Bool
    var data: Payload?
    var error: Failure?
}

/// What `run` reports on success: the device and every step, in order.
struct ScriptResult: Encodable, Equatable {
    var device: String
    var steps: [StepResult]
}

/// Where a command writes its output: the process's standard output and standard error, or a recorder in
/// tests. Each call writes one line.
struct OutputStreams {
    var standardOutput: (String) -> Void
    var standardError: (String) -> Void

    /// The process's own streams. Writes are unbuffered, so `run` shows each step as it finishes even when
    /// standard output is a pipe.
    static var process: OutputStreams {
        OutputStreams(
            standardOutput: { line in FileHandle.standardOutput.write(Data((line + "\n").utf8)) },
            standardError: { line in FileHandle.standardError.write(Data((line + "\n").utf8)) })
    }

    /// Writes a failure where the caller expects it: as JSON on standard output with `--json`, otherwise as
    /// one line on standard error.
    func writeFailure(_ line: String, json: Bool) {
        if json {
            standardOutput(line)
        } else {
            standardError(line)
        }
    }
}

enum CommandOutput {
    static func render<Payload: Encodable>(success payload: Payload, humanReadable: String, json: Bool) -> String {
        json ? encode(CommandEnvelope(ok: true, data: payload, error: nil)) : humanReadable
    }

    static func render(failure error: any Error, json: Bool) -> String {
        let failure: CommandEnvelope<ActionResult>.Failure = failureFields(for: error)
        if json {
            return encode(CommandEnvelope<ActionResult>(ok: false, data: nil, error: failure))
        }
        return "Error: \(failure.message)"
    }

    /// Renders a failed `run`: the error plus the line that failed and how many of `stepCount` steps ran, and
    /// where the screenshot taken after the failure went, or why it could not be taken.
    static func render(scriptFailure: ScriptFailure, stepCount: Int, json: Bool) -> String {
        var failure: CommandEnvelope<ScriptResult>.Failure = failureFields(for: scriptFailure.underlyingError)
        let completedStepCount = scriptFailure.completedSteps.count
        var failureScreenshotSentence: String?
        if let failureScreenshot = scriptFailure.failureScreenshot {
            failureScreenshotSentence = "Saved a screenshot taken after the failure to \(failureScreenshot.path)."
        } else if let failureScreenshotError = scriptFailure.failureScreenshotError {
            let reason: CommandEnvelope<ScriptResult>.Failure = failureFields(for: failureScreenshotError)
            failureScreenshotSentence = "The screenshot after the failure failed too: \(reason.message)"
        }
        if json {
            failure.line = scriptFailure.lineNumber
            failure.completedSteps = completedStepCount
            failure.failureScreenshot = scriptFailure.failureScreenshot
            if scriptFailure.failureScreenshot == nil, let failureScreenshotSentence {
                failure.message += " " + failureScreenshotSentence
            }
            return encode(CommandEnvelope<ScriptResult>(ok: false, data: nil, error: failure))
        }
        let summary = "Error: line \(scriptFailure.lineNumber): \(failure.message) (\(completedStepCount) of \(stepCount) steps ran.)"
        return [summary, failureScreenshotSentence].compactMap { $0 }.joined(separator: " ")
    }

    /// The code and message of `error`. A failed screenshot after a delivered input keeps the screenshot
    /// error's code, opens its message with what the input did and sets `inputDelivered`.
    private static func failureFields<Payload: Encodable>(for error: any Error) -> CommandEnvelope<Payload>.Failure {
        if let screenshotFailure = error as? ScreenshotAfterInputFailure {
            var failure: CommandEnvelope<Payload>.Failure = failureFields(for: screenshotFailure.underlyingError)
            failure.message = "\(screenshotFailure.actionDetail), but the screenshot failed: \(failure.message)"
            failure.inputDelivered = screenshotFailure.inputWasSent ? true : nil
            return failure
        }
        return if let inputError = error as? DeviceUseError {
            .init(code: inputError.code.description, message: inputError.description)
        } else if error is CancellationError {
            // Only the background process cancels a command, when it stops or its client goes away; the
            // command may have sent part of its input.
            .init(code: DeviceUseError.Code.resultUnknown.description, message: DaemonClient.resultUnknownMessage)
        } else {
            .init(code: "unexpected", message: String(describing: error))
        }
    }

    private static func encode<Payload: Encodable>(_ envelope: CommandEnvelope<Payload>) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(envelope) else {
            return #"{"error":{"code":"unexpected","message":"The result could not be encoded."},"ok":false}"#
        }
        return String(decoding: data, as: UTF8.self)
    }
}
