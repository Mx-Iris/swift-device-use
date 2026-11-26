import DeviceInput

/// What one finished step of a script reports.
struct StepResult: Encodable, Equatable {
    var line: Int
    var action: String
    var detail: String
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
struct ScriptRunner {
    var session: InputSession
    /// The clock `wait` steps sleep on.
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
            let detail = try await inputStep.perform(on: session)
            return StepResult(line: step.lineNumber, action: type(of: inputStep).actionName, detail: detail)
        case .wait(let duration):
            try await clock.sleep(for: duration)
            return StepResult(line: step.lineNumber, action: WaitStep.configuration.commandName ?? "wait", detail: "Waited \(duration)")
        }
    }
}
