import ArgumentParser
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
        pngData: Data = DevicectlClient.pngSignature,
        recorded: RecordedStreams
    ) async throws {
        let step = try #require(try DeviceUseCommandLine.parseAsRoot(["screenshot"] + arguments) as? ScreenshotCommand)
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = DevicectlClient.capturingScreenshots(pngData, width: width, height: height)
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

    // MARK: - --region

    @Test("--region reads x,y,width,height in whole pixels")
    func regionIsParsedFromFourIntegers() throws {
        let step = try #require(try DeviceUseCommandLine.parseAsRoot(["screenshot", "/tmp/screen.png", "--region", "0,992,828,800"]) as? ScreenshotCommand)

        #expect(step.region == CGRect(x: 0, y: 992, width: 828, height: 800))
    }

    @Test("a malformed --region is a usage error", arguments: [
        "0,0,0,5", "0,0,5,0", "-1,0,5,5", "0,0,5", "0,0,5,5,5", "0.5,0,5,5", "a,b,c,d", "0, 0,5,5",
        "100001,0,5,5", "0,0,100001,5", "9223372036854775807,0,1,1",
    ])
    func malformedRegionIsAUsageError(region: String) {
        #expect {
            _ = try DeviceUseCommandLine.parseAsRoot(["screenshot", "/tmp/screen.png", "--region=\(region)"])
        } throws: { error in
            DeviceUseCommandLine.exitCode(for: error) == .validationFailure
                && DeviceUseCommandLine.message(for: error).contains("--region takes x,y,width,height in whole pixels")
        }
    }

    @Test("--region saves only that part of the screenshot, at full resolution")
    func screenshotWithRegionSavesTheCrop() async throws {
        let folder = try TemporaryFolder()
        let marker = DrawnRectangle(CGRect(x: 30, y: 320, width: 5, height: 6), .red)
        let screenshot = Screenshot.drawn(width: 200, height: 400, rectangles: [marker])

        try await runScreenshot(
            [folder.pngPath, "--region", "20,300,100,100"],
            width: 200, height: 400, pngData: screenshot.pngRepresentation, recorded: RecordedStreams())

        let saved = Screenshot(pngRepresentation: try Data(contentsOf: folder.url.appending(path: "screen.png")), pixelWidth: 100, pixelHeight: 100)
        let expected = Screenshot.drawn(width: 100, height: 100, rectangles: [DrawnRectangle(CGRect(x: 10, y: 20, width: 5, height: 6), .red)])
        #expect(try ScreenshotPixels(decoding: saved).difference(from: ScreenshotPixels(decoding: expected)).changedPixelCount == 0)
        #expect(try ScreenshotPixels(decoding: saved).pixelWidth == 100)
    }

    @Test("the result names the region and how its pixels map to the screen")
    func regionOutputNamesTheOffset() async throws {
        let folder = try TemporaryFolder()
        let recorded = RecordedStreams()

        try await runScreenshot(
            [folder.pngPath, "--region", "0,250,200,150"],
            width: 200, height: 400, pngData: Screenshot.drawn().pngRepresentation, recorded: recorded)

        #expect(recorded.standardOutput == [
            "Saved the region 0,250,200,150 of the screenshot (200 × 150 pixels) to \(folder.pngPath) on Test iPhone. A pixel (x, y) in it is (x + 0, y + 250) on the screen.",
        ])
        #expect(recorded.standardError.isEmpty)
    }

    @Test("a region of a landscape screenshot still carries the landscape hint")
    func regionOfALandscapeScreenshotKeepsTheLandscapeHint() async throws {
        let folder = try TemporaryFolder()
        let recorded = RecordedStreams()

        try await runScreenshot(
            [folder.pngPath, "--region", "100,10,50,20"],
            width: 400, height: 200, rotationFromNativeOrientation: 270,
            pngData: Screenshot.drawn(width: 400, height: 200).pngRepresentation, recorded: recorded)

        #expect(recorded.standardOutput == [
            "Saved the region 100,10,50,20 of the screenshot (50 × 20 pixels) to \(folder.pngPath) on Test iPhone. A pixel (x, y) in it is (x + 100, y + 10) on the screen. \(Self.landscapeHint)",
        ])
    }

    @Test("with --json, the result carries the region")
    func regionAppearsInJSON() async throws {
        let folder = try TemporaryFolder()
        let recorded = RecordedStreams()

        try await runScreenshot(
            [folder.pngPath, "--region", "0,250,200,150", "--json"],
            width: 200, height: 400, pngData: Screenshot.drawn().pngRepresentation, recorded: recorded)

        let data = try decodedData(try #require(recorded.standardOutput.only))
        let region = try #require(data["region"] as? [String: Int])
        #expect(region == ["x": 0, "y": 250, "width": 200, "height": 150])
    }

    @Test("a region reaching past the screenshot fails with locationOutOfBounds and writes nothing")
    func regionPastTheScreenshotFailsAndWritesNothing() async throws {
        let folder = try TemporaryFolder()
        let recorded = RecordedStreams()

        await #expect(throws: ExitCode.failure) {
            try await runScreenshot(
                [folder.pngPath, "--region", "0,250,200,151"],
                width: 200, height: 400, pngData: Screenshot.drawn().pngRepresentation, recorded: recorded)
        }

        #expect(recorded.standardError == [
            "Error: The region 0,250,200,151 reaches past the screenshot (200 × 400 pixels).",
        ])
        #expect(!FileManager.default.fileExists(atPath: folder.pngPath))
    }

    @Test("a screenshot step in a script takes --region and says how its pixels map to the screen")
    func scriptScreenshotStepTakesRegion() async throws {
        let folder = try TemporaryFolder()
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(
            transport: transport, clock: clock,
            devicectl: .capturingScreenshots(Screenshot.drawn().pngRepresentation, width: 200, height: 400))
        let script = try InputScript(parsing: "screenshot \(folder.pngPath) --region 10,20,30,40")

        let results = try await ScriptRunner(session: session, clock: clock).run(script)

        #expect(results.map(\.detail) == [
            "Saved the region 10,20,30,40 of the screenshot (30 × 40 pixels) to \(folder.pngPath). A pixel (x, y) in it is (x + 10, y + 20) on the screen",
        ])
        #expect(transport.takeEvents().isEmpty)
    }
}

private extension Array {
    /// The single element, or `nil` when there are none or several.
    var only: Element? {
        count == 1 ? first : nil
    }
}
