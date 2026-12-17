import DeviceUse
import Foundation

/// What one finished step of a script reports.
struct StepResult: Encodable, Equatable {
    var line: Int
    var action: String
    var detail: String
    /// The screenshot the step's `--screenshot` saved after its input. `nil` leaves the key out.
    var screenshot: ScreenshotRecord? = nil
    /// The screenshot `run --screenshot-each` saved after the step. `nil` leaves the key out.
    var stepScreenshot: ScreenshotRecord? = nil

    /// The line `run` prints for the step without `--json`, such as
    /// "line 1: Tapped pixel (414.0, 896.0). Saved the screenshot (828 × 1792 pixels) to /tmp/a.png".
    var humanReadable: String {
        var sentences = [detail]
        if let screenshot {
            sentences.append(screenshot.detail)
        }
        if let stepScreenshot {
            sentences.append("Saved the step screenshot to \(stepScreenshot.path)")
        }
        return "line \(line): " + sentences.joined(separator: ". ")
    }
}

/// A script step that failed, with the steps that ran before it.
struct ScriptFailure: Error {
    var lineNumber: Int
    var underlyingError: any Error
    var completedSteps: [StepResult]
    /// The screenshot taken right after the failure for `--screenshot-on-failure` or `--screenshot-each`;
    /// `nil` when none was asked for or taking it failed.
    var failureScreenshot: ScreenshotRecord? = nil
    /// Why the screenshot after the failure could not be taken; `nil` when it was taken or not asked for.
    var failureScreenshotError: (any Error)? = nil
}

/// Runs a script's steps in order on one session and stops at the first that fails.
///
/// Every input step returns once the device has the input (``InputSession`` ends each call with a barrier),
/// so the next step starts after the previous one was delivered. A failed touch or key is released by the
/// session before the error reaches here.
///
/// Each step runs with ``InputStepContext/readsScreenOrientationFreshly`` set, so a step that reads
/// coordinates with `--orientation auto` reads the interface's orientation just before it acts (about
/// 0.3 seconds) instead of using the one the session started with.
struct ScriptRunner {
    var session: InputSession
    /// The clock `wait` steps and `--screenshot-delay` sleep on.
    var clock: any Clock<Duration>
    /// Where `--screenshot-each` saves a screenshot after every step but `wait`; `nil` without it.
    var stepScreenshotFolder: String? = nil
    /// Where `--screenshot-on-failure` saves a screenshot right after a failing step; `nil` without it.
    var failureScreenshotPath: String? = nil
    /// Called after each step finishes, in order; the human-readable output prints from here.
    var stepFinished: (StepResult) -> Void = { _ in }

    func run(_ script: InputScript) async throws(ScriptFailure) -> [StepResult] {
        let lastLineNumber = script.steps.last?.lineNumber ?? 0
        var completedSteps: [StepResult] = []
        for step in script.steps {
            do {
                let result = try await perform(step, lastLineNumber: lastLineNumber)
                completedSteps.append(result)
                stepFinished(result)
            } catch {
                var failure = ScriptFailure(lineNumber: step.lineNumber, underlyingError: error, completedSteps: completedSteps)
                if let destination = failureScreenshotDestination(lineNumber: step.lineNumber, lastLineNumber: lastLineNumber) {
                    do {
                        failure.failureScreenshot = try await destination.capture(from: session)
                    } catch {
                        failure.failureScreenshotError = error
                    }
                }
                throw failure
            }
        }
        return completedSteps
    }

    private func perform(_ step: InputScript.Step, lastLineNumber: Int) async throws -> StepResult {
        switch step.action {
        case .input(let inputStep):
            // The interface may have turned since the session started, as after launching a landscape app, so
            // a step reading coordinates with `--orientation auto` reads the orientation afresh.
            let outcome = try await InputStepContext.$readsScreenOrientationFreshly.withValue(true) {
                try await inputStep.performAsScriptLine(on: session)
            }
            let detail = outcome.detail
            var result = StepResult(line: step.lineNumber, action: type(of: inputStep).actionName, detail: detail)
            // Only steps that send input take --screenshot and --screenshot-delay.
            let screenshotAfterInput = inputStep.screenshotAfterInput
            let sendsInput = screenshotAfterInput != nil
            if let screenshotRequest = screenshotAfterInput?.request {
                result.screenshot = try await screenshotRequest.capture(
                    afterInputDescribedAs: detail, from: session, clock: clock)
            }
            if let stepScreenshotFolder {
                let destination = ScreenshotDestination(
                    path: Self.screenshotPath(in: stepScreenshotFolder, lineNumber: step.lineNumber, lastLineNumber: lastLineNumber))
                do {
                    if let ownScreenshot = result.screenshot ?? outcome.savedScreenshot {
                        result.stepScreenshot = try destination.copy(of: ownScreenshot)
                    } else {
                        // A step that sent input gets the time an animation takes, as --screenshot does; a step
                        // that only read the screen is pictured as it left it.
                        if sendsInput {
                            try await clock.sleep(for: ScreenshotAfterInputOptions.defaultDelay)
                        }
                        result.stepScreenshot = try await destination.capture(from: session)
                    }
                } catch {
                    throw ScreenshotAfterInputFailure(actionDetail: detail, underlyingError: error, inputWasSent: sendsInput)
                }
            }
            return result
        case .wait(let duration):
            try await clock.sleep(for: duration)
            return StepResult(line: step.lineNumber, action: WaitStep.configuration.commandName ?? "wait", detail: "Waited \(duration)")
        }
    }

    /// Where the screenshot after a failure on `lineNumber` goes: `--screenshot-on-failure`'s path, or else
    /// `line-<N>-failed.png` in `--screenshot-each`'s folder; `nil` when neither was given.
    private func failureScreenshotDestination(lineNumber: Int, lastLineNumber: Int) -> ScreenshotDestination? {
        if let failureScreenshotPath {
            return ScreenshotDestination(path: failureScreenshotPath)
        }
        return stepScreenshotFolder.map { folder in
            ScreenshotDestination(path: Self.screenshotPath(in: folder, lineNumber: lineNumber, lastLineNumber: lastLineNumber, failed: true))
        }
    }

    /// `<folder>/line-<N>.png`, or `line-<N>-failed.png` for a failure, with `N` padded with zeros to as many
    /// digits as `lastLineNumber` has, so the files sort by line: `line-03.png` in a 14-line script.
    static func screenshotPath(in folder: String, lineNumber: Int, lastLineNumber: Int, failed: Bool = false) -> String {
        let digits = String(lastLineNumber).count
        let lineText = String(lineNumber)
        let paddedLineText = String(repeating: "0", count: max(0, digits - lineText.count)) + lineText
        let name = failed ? "line-\(paddedLineText)-failed.png" : "line-\(paddedLineText).png"
        return CommandEnvironment.resolvedURL(forPath: folder, directoryHint: .isDirectory).appending(path: name).path(percentEncoded: false)
    }
}
