import DeviceUse

/// What one finished step of a script reports.
struct StepResult: Encodable, Equatable {
    var line: Int
    var action: String
    var detail: String
    /// The screenshot the step's `--screenshot` saved after its input. `nil` leaves the key out.
    var screenshot: ScreenshotRecord? = nil

    /// The line `run` prints for the step without `--json`, such as
    /// "line 1: Tapped pixel (414.0, 896.0). Saved the screenshot (828 × 1792 pixels) to /tmp/a.png".
    var humanReadable: String {
        guard let screenshot else {
            return "line \(line): \(detail)"
        }
        return "line \(line): \(detail). \(screenshot.detail)"
    }
}

/// A script step that failed, with the steps that ran before it.
struct ScriptFailure: Error {
    var lineNumber: Int
    var underlyingError: any Error
    var completedSteps: [StepResult]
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
    /// Called after each step finishes, in order; the human-readable output prints from here.
    var stepFinished: (StepResult) -> Void = { _ in }

    func run(_ script: InputScript) async throws(ScriptFailure) -> [StepResult] {
        var completedSteps: [StepResult] = []
        for step in script.steps {
            do {
                let result = try await perform(step)
                completedSteps.append(result)
                stepFinished(result)
            } catch {
                throw ScriptFailure(lineNumber: step.lineNumber, underlyingError: error, completedSteps: completedSteps)
            }
        }
        return completedSteps
    }

    private func perform(_ step: InputScript.Step) async throws -> StepResult {
        switch step.action {
        case .input(let inputStep):
            // The interface may have turned since the session started, as after launching a landscape app, so
            // a step reading coordinates with `--orientation auto` reads the orientation afresh.
            let detail = try await InputStepContext.$readsScreenOrientationFreshly.withValue(true) {
                try await inputStep.perform(on: session)
            }
            var result = StepResult(line: step.lineNumber, action: type(of: inputStep).actionName, detail: detail)
            if let screenshotRequest = inputStep.screenshotAfterInput?.request {
                result.screenshot = try await screenshotRequest.capture(
                    afterInputDescribedAs: detail, from: session, clock: clock)
            }
            return result
        case .wait(let duration):
            try await clock.sleep(for: duration)
            return StepResult(line: step.lineNumber, action: WaitStep.configuration.commandName ?? "wait", detail: "Waited \(duration)")
        }
    }
}
