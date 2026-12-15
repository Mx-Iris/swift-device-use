import Foundation
import Testing
import DeviceUse
import TestingSupport
@testable import DeviceUseCommand

@Suite("screenshot")
struct ScreenshotCommandTests {
    private static let landscapeHint =
        "The screenshot is landscape: pass --orientation landscape-left or landscape-right with coordinates read off it."

    /// A folder for one test's PNG, removed when the test ends.
    private final class TemporaryFolder {
        let url = FileManager.default.temporaryDirectory.appending(path: "device-use-\(UUID().uuidString)")

        init() throws {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        deinit {
            try? FileManager.default.removeItem(at: url)
        }

        var pngPath: String {
            url.appending(path: "screen.png").path(percentEncoded: false)
        }
    }

    /// Runs `screenshot` as a command on its own, on a portrait iPhone whose screenshot is `width` × `height`.
    private func runScreenshot(
        _ arguments: [String],
        width: Int,
        height: Int,
        recorded: RecordedStreams
    ) async throws {
        let step = try #require(try DeviceUseCommandLine.parseAsRoot(["screenshot"] + arguments) as? ScreenshotCommand)
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = DevicectlClient.capturingScreenshots(width: width, height: height)
        try await performInput(step, to: recorded.streams) {
            InputSession.recording(transport: transport, clock: clock, devicectl: devicectl)
        }
        #expect(transport.takeEvents().isEmpty)
    }

    private func decodedData(_ line: String) throws -> [String: Any] {
        let envelope = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        return try #require(envelope["data"] as? [String: Any])
    }

    @Test("a landscape screenshot of a portrait screen ends with a hint to pass --orientation")
    func landscapeScreenshotPrintsOrientationHint() async throws {
        let folder = try TemporaryFolder()
        let recorded = RecordedStreams()

        try await runScreenshot([folder.pngPath], width: 1792, height: 828, recorded: recorded)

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

        try await runScreenshot([folder.pngPath, "--json"], width: 1792, height: 828, recorded: landscape)
        try await runScreenshot([folder.pngPath, "--json"], width: 828, height: 1792, recorded: portrait)

        let landscapeLine = try #require(landscape.standardOutput.only)
        #expect(landscapeLine.contains(#""landscape":true"#))
        #expect(try decodedData(landscapeLine)["detail"] as? String
            == "Saved the screenshot (1792 × 828 pixels) to \(folder.pngPath)")
        #expect(try decodedData(try #require(portrait.standardOutput.only))["landscape"] as? Bool == false)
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
    }
}

private extension Array {
    /// The single element, or `nil` when there are none or several.
    var only: Element? {
        count == 1 ? first : nil
    }
}
