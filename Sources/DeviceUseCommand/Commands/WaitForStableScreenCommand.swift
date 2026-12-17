import ArgumentParser
import DeviceUse
import Foundation

struct WaitForStableScreenCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(
        commandName: "wait-for-stable-screen",
        abstract: "Wait until the device's screen stops changing.",
        discussion: """
            Takes screenshots until the screen has held still for --for seconds, and says how long that \
            took. Use it after an action whose result shows no text you know in advance, such as an answer \
            loading; when you know the text, wait-for-text is more precise. Each screenshot is compared with \
            the first of the still period. A change counts when more than 0.03% of the screenshot's pixels \
            change, so a blinking text cursor, the status bar clock and rendering noise do not; a new line of \
            text or a spinning indicator does. With --region, only that part of the screen is watched. When \
            the screen is still changing after --timeout seconds, it fails with screenNotStable and says \
            where the last change was. It sends no input.
            """)

    @Option(
        name: .customLong("for"),
        parsing: .unconditional,
        help: ArgumentHelp("How long the screen has to hold still, in seconds.", valueName: "seconds"))
    var stableSeconds: Double = 1

    @Option(parsing: .unconditional, help: ArgumentHelp(
        "How long to keep watching, in seconds from the start; at least --for.",
        valueName: "seconds"))
    var timeout: Double = 10

    @Option(
        help: ArgumentHelp(
            "Watch only this part of the screen: x,y,width,height in the screenshot's pixels, from the top-left corner, such as 0,200,828,1300.",
            valueName: PixelRegionArgument.valueName),
        transform: PixelRegionArgument.parse)
    var region: CGRect?

    @Option(help: ArgumentHelp(
        "Also save the last screenshot, the one that held still, here. An existing file is replaced; the folder must exist.",
        valueName: "path"))
    var screenshot: String?

    @OptionGroup var options: SessionOptions

    func validate() throws {
        let stableDuration = try secondsDuration(stableSeconds, optionName: "--for")
        let timeoutDuration = try secondsDuration(timeout, optionName: "--timeout")
        guard timeoutDuration >= stableDuration else {
            throw ValidationError(
                "--timeout (\(timeout)) must be at least --for (\(stableSeconds)): the screen has to hold still that long.")
        }
        if let screenshot {
            _ = try ScreenshotDestination(validating: screenshot)
        }
    }

    /// Says how long the screen held still and how long the wait took, then what `--screenshot` saved.
    func perform(on session: InputSession) async throws -> String {
        try await performAsScriptLine(on: session).detail
    }

    /// Hands over the still screenshot `--screenshot` saved, which `run --screenshot-each` copies.
    func performAsScriptLine(on session: InputSession) async throws -> ScriptLineOutcome {
        let waited = try await wait(on: session)
        guard let screenshotRecord = waited.screenshotRecord else {
            return ScriptLineOutcome(detail: waited.detail)
        }
        return ScriptLineOutcome(detail: "\(waited.detail). \(screenshotRecord.detail)", savedScreenshot: screenshotRecord)
    }

    /// Reports the saved screenshot as `screenshot`, so it follows the description and appears in JSON.
    func report(on session: InputSession) async throws -> InputReport {
        let waited = try await wait(on: session)
        return InputReport(
            detail: waited.detail,
            landscape: waited.screenshotRecord?.landscape,
            screenshot: waited.screenshotRecord)
    }

    func run() async throws {
        try await performInput(self)
    }

    /// What a finished wait found.
    private struct Waited {
        /// Such as "The screen held still for 1.0 seconds after 4.37 seconds".
        var detail: String
        /// The screenshot `--screenshot` saved; `nil` without it.
        var screenshotRecord: ScreenshotRecord?
    }

    private func wait(on session: InputSession) async throws -> Waited {
        let stableDuration = try secondsDuration(stableSeconds, optionName: "--for")
        let timeoutDuration = try secondsDuration(timeout, optionName: "--timeout")
        let elapsedTime = session.startStopwatch()
        let stillScreenshot = try await session.waitForStableScreen(for: stableDuration, timeout: timeoutDuration, in: region)
        let detail = "The screen held still for \(stableDuration) after \(roundedToHundredthsOfASecond(elapsedTime()))"
        let screenshotRecord = try screenshot.map { path in
            try ScreenshotDestination(path: path).save(stillScreenshot, of: session.screen)
        }
        return Waited(detail: detail, screenshotRecord: screenshotRecord)
    }
}
