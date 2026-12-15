import Foundation
import Testing
import DeviceUse
import TestingSupport
@testable import DeviceUseCommand

@Suite("screenshot")
struct ScreenshotCommandTests {
    private static let landscapeHint =
        "The screenshot is landscape: coordinates read off it are converted to portrait on their own; pass --orientation landscape-left or landscape-right only when the interface has turned since."

    /// Runs `screenshot` as a command on its own, on a portrait iPhone whose screenshot is `width` × `height`
    /// and whose interface was turned `rotationFromNativeOrientation` degrees when the session started.
    private func runScreenshot(
        _ arguments: [String],
        width: Int,
        height: Int,
        rotationFromNativeOrientation: Int = 0,
        recorded: RecordedStreams
    ) async throws {
        let step = try #require(try DeviceUseCommandLine.parseAsRoot(["screenshot"] + arguments) as? ScreenshotCommand)
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = DevicectlClient.capturingScreenshots(width: width, height: height)
        let screen = ScreenGeometry(pixelWidth: 828, pixelHeight: 1792, pointScale: 2, rotationFromNativeOrientation: rotationFromNativeOrientation)
        try await performInput(step, to: recorded.streams) {
            InputSession.recording(transport: transport, clock: clock, screen: screen, devicectl: devicectl)
        }
        #expect(transport.takeEvents().isEmpty)
    }

    private func decodedData(_ line: String) throws -> [String: Any] {
        let envelope = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        return try #require(envelope["data"] as? [String: Any])
    }

    @Test("a landscape screenshot of a portrait screen ends with a hint that coordinates read off it are converted on their own")
    func screenshotHintSaysCoordinatesAreConverted() async throws {
        let folder = try TemporaryFolder()
        let recorded = RecordedStreams()

        try await runScreenshot([folder.pngPath], width: 1792, height: 828, rotationFromNativeOrientation: 270, recorded: recorded)

        #expect(recorded.standardOutput == [
            "Saved the screenshot (1792 × 828 pixels) to \(folder.pngPath) on Test iPhone. \(Self.landscapeHint)",
        ])
        #expect(recorded.standardError.isEmpty)
    }

    @Test("a portrait screenshot prints no hint")
    func portraitScreenshotPrintsNoHint() async throws {
        let folder = try TemporaryFolder()
        let recorded = RecordedStreams()

        try await runScreenshot([folder.pngPath], width: 828, height: 1792, recorded: recorded)

        #expect(recorded.standardOutput == [
            "Saved the screenshot (828 × 1792 pixels) to \(folder.pngPath) on Test iPhone.",
        ])
    }

    @Test("with --json, the result says whether the screenshot is landscape")
    func jsonReportsLandscape() async throws {
        let folder = try TemporaryFolder()
        let landscape = RecordedStreams()
        let portrait = RecordedStreams()

        try await runScreenshot([folder.pngPath, "--json"], width: 1792, height: 828, rotationFromNativeOrientation: 270, recorded: landscape)
        try await runScreenshot([folder.pngPath, "--json"], width: 828, height: 1792, recorded: portrait)

        let landscapeLine = try #require(landscape.standardOutput.only)
        #expect(landscapeLine.contains(#""landscape":true"#))
        #expect(try decodedData(landscapeLine)["detail"] as? String
            == "Saved the screenshot (1792 × 828 pixels) to \(folder.pngPath)")
        #expect(try decodedData(portrait.standardOutput.only ?? "")["landscape"] as? Bool == false)
    }

    @Test("with --json, the result names the orientation the interface was in")
    func jsonReportsTheInterfaceOrientation() async throws {
        let folder = try TemporaryFolder()
        let landscapeLeft = RecordedStreams()
        let portrait = RecordedStreams()

        try await runScreenshot([folder.pngPath, "--json"], width: 1792, height: 828, rotationFromNativeOrientation: 270, recorded: landscapeLeft)
        try await runScreenshot([folder.pngPath, "--json"], width: 828, height: 1792, recorded: portrait)

        #expect(try decodedData(landscapeLeft.standardOutput.only ?? "")["orientation"] as? String == "landscape-left")
        #expect(try decodedData(portrait.standardOutput.only ?? "")["orientation"] as? String == "portrait")
    }

    @Test("in a script, screenshot reads the interface's orientation afresh")
    func screenshotInAScriptReadsTheOrientationAfresh() async throws {
        let folder = try TemporaryFolder()
        let step = try #require(try DeviceUseCommandLine.parseAsRoot(["screenshot", folder.pngPath]) as? ScreenshotCommand)
        let clock = ImmediateClock()
        let devicectl = RecordingDevicectl.turningInterface(screenshotSizes: [(width: 1792, height: 828)], currentOrientations: ["rot90"])
        // The session started in portrait; the interface has turned since.
        let session = InputSession.recording(transport: RecordingInputTransport(clock: clock), clock: clock, devicectl: devicectl.client)

        let report = try await InputStepContext.$readsScreenOrientationFreshly.withValue(true) {
            try await step.report(on: session)
        }

        #expect(report.orientation == .landscapeRight)
        #expect(devicectl.commandCount(startingWith: DevicectlClient.displaysCommand) == 1)
    }

    @Test("other commands leave landscape out of the JSON")
    func otherCommandsLeaveLandscapeOut() async throws {
        let step = try #require(try DeviceUseCommandLine.parseAsRoot(["tap", "1", "2", "--json"]) as? TapCommand)
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recorded = RecordedStreams()

        try await performInput(step, to: recorded.streams) {
            InputSession.recording(transport: transport, clock: clock)
        }

        _ = transport.takeEvents()
        #expect(try decodedData(try #require(recorded.standardOutput.only))["landscape"] == nil)
        #expect(try decodedData(try #require(recorded.standardOutput.only))["orientation"] == nil)
    }
}

private extension Array {
    /// The single element, or `nil` when there are none or several.
    var only: Element? {
        count == 1 ? first : nil
    }
}
