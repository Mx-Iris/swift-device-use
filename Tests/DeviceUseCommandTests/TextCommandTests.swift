import ArgumentParser
import CoreGraphics
import Foundation
import Synchronization
import Testing
import DeviceUse
import TestingSupport
@testable import DeviceUseCommand

@Suite("find-text")
struct TextCommandTests {
    private static let photosLabel = RecognizedText(
        string: "照片", confidence: 1, frame: CGRect(x: 300, y: 600, width: 52, height: 28))
    private static let settingsLabel = RecognizedText(
        string: "设置", confidence: 0.5, frame: CGRect(x: 100, y: 1103, width: 52, height: 28))
    /// “设置” on a landscape-left screenshot of the iPhone 11, centered at pixel (1665, 126).
    private static let landscapeSettingsLabel = RecognizedText(
        string: "设置", confidence: 1, frame: CGRect(x: 1639, y: 112, width: 52, height: 28))

    private func findText(_ arguments: [String]) throws -> FindTextCommand {
        try #require(try DeviceUseCommandLine.parseAsRoot(["find-text"] + arguments) as? FindTextCommand)
    }

    /// Runs `find-text` with `arguments` as a command on its own, on a session whose screen shows `lines`
    /// on a `width` × `height` screenshot. Returns the error it threw, if any.
    @discardableResult
    private func runFindText(
        _ arguments: [String],
        recognizer: RecordingTextRecognizer,
        devicectl: DevicectlClient = .capturingScreenshots(),
        recorded: RecordedStreams
    ) async throws -> (any Error)? {
        let command = try findText(arguments)
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        defer { #expect(transport.takeEvents().isEmpty, "find-text sends no input") }
        do {
            try await performInput(command, to: recorded.streams, clock: clock) {
                InputSession.recording(transport: transport, clock: clock, devicectl: devicectl, textRecognizer: recognizer)
            }
            return nil
        } catch {
            return error
        }
    }

    private func decodedData(_ line: String) throws -> [String: Any] {
        let envelope = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        return try #require(envelope["data"] as? [String: Any])
    }

    private func decodedError(_ line: String) throws -> [String: Any] {
        let envelope = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        return try #require(envelope["error"] as? [String: Any])
    }

    // MARK: - Listing

    @Test("without text, find-text lists every line with its center, size and confidence, then a summary")
    func findTextListsEveryLine() async throws {
        let recorded = RecordedStreams()

        let error = try await runFindText(
            [], recognizer: RecordingTextRecognizer(lines: [Self.photosLabel, Self.settingsLabel]), recorded: recorded)

        #expect(error == nil)
        #expect(recorded.standardOutput == [
            """
            "照片"  pixel (326, 614)  52 × 28  confidence 1.00
            "设置"  pixel (126, 1117)  52 × 28  confidence 0.50
            Found 2 lines of text on Test iPhone.
            """,
        ])
        #expect(recorded.standardError.isEmpty)
    }

    @Test("with --json, every line comes with its text, center, size and confidence")
    func findTextJSONListsEachLine() async throws {
        let recorded = RecordedStreams()

        try await runFindText(
            ["--json"], recognizer: RecordingTextRecognizer(lines: [Self.photosLabel, Self.settingsLabel]), recorded: recorded)

        let data = try decodedData(try #require(recorded.standardOutput.first))
        #expect(data["action"] as? String == "find-text")
        #expect(data["detail"] as? String == "Found 2 lines of text")
        #expect(data["landscape"] as? Bool == false)
        let texts = try #require(data["texts"] as? [[String: Any]])
        #expect(texts.count == 2)
        let settings = try #require(texts.last)
        #expect(settings["text"] as? String == "设置")
        #expect(settings["centerX"] as? Double == 126)
        #expect(settings["centerY"] as? Double == 1117)
        #expect(settings["width"] as? Double == 52)
        #expect(settings["height"] as? Double == 28)
        #expect(settings["confidence"] as? Double == 0.5)
        #expect(settings["portraitCenterX"] == nil, "portrait coordinates only come with --orientation")
    }

    @Test("the numbers in the JSON are kept to hundredths")
    func findTextJSONRoundsToHundredths() async throws {
        let recorded = RecordedStreams()
        let unevenLine = RecognizedText(
            string: "设置",
            confidence: Double(Float(0.3)),
            frame: CGRect(x: 100.0999998, y: 1102.769230, width: 51.749999999999986, height: 27.56923076923067))

        try await runFindText(["--json"], recognizer: RecordingTextRecognizer(lines: [unevenLine]), recorded: recorded)

        let data = try decodedData(try #require(recorded.standardOutput.first))
        let line = try #require((data["texts"] as? [[String: Any]])?.first)
        #expect(line["confidence"] as? Double == 0.3)
        #expect(line["centerX"] as? Double == 125.97)
        #expect(line["centerY"] as? Double == 1116.55)
        #expect(line["width"] as? Double == 51.75)
        #expect(line["height"] as? Double == 27.57)
    }

    @Test("a screen without text is not an error")
    func findTextOnAScreenWithoutText() async throws {
        let recorded = RecordedStreams()

        let error = try await runFindText([], recognizer: RecordingTextRecognizer(lines: []), recorded: recorded)

        #expect(error == nil)
        #expect(recorded.standardOutput == ["Found no text on Test iPhone."])
    }

    @Test("with text, find-text lists only the lines that read it")
    func findTextWithTextListsOnlyMatches() async throws {
        let recorded = RecordedStreams()
        let settingsCaption = RecognizedText(
            string: "打开设置以继续", confidence: 1, frame: CGRect(x: 40, y: 1500, width: 200, height: 28))

        try await runFindText(
            ["设置"],
            recognizer: RecordingTextRecognizer(lines: [Self.photosLabel, Self.settingsLabel, settingsCaption]),
            recorded: recorded)

        #expect(recorded.standardOutput == [
            """
            "设置"  pixel (126, 1117)  52 × 28  confidence 0.50
            Found 1 line reading "设置" on Test iPhone.
            """,
        ])
    }

    @Test("with text that several lines read, find-text lists them all instead of failing")
    func findTextListsSeveralMatches() async throws {
        let recorded = RecordedStreams()
        let photosCaption = RecognizedText(
            string: "照片", confidence: 0.9, frame: CGRect(x: 40, y: 1500, width: 52, height: 28))

        let error = try await runFindText(
            ["照片"],
            recognizer: RecordingTextRecognizer(lines: [Self.photosLabel, Self.settingsLabel, photosCaption]),
            recorded: recorded)

        #expect(error == nil)
        #expect(recorded.standardOutput.first?.hasSuffix("Found 2 lines reading \"照片\" on Test iPhone.") == true)
    }

    @Test("with text no line reads, find-text exits with textNotFound")
    func findTextWithoutMatchExitsWithTextNotFound() async throws {
        let recorded = RecordedStreams()
        let jsonRecorded = RecordedStreams()
        let recognizer = RecordingTextRecognizer(lines: [Self.photosLabel, Self.settingsLabel])

        let error = try await runFindText(["通用"], recognizer: recognizer, recorded: recorded)
        try await runFindText(["通用", "--json"], recognizer: recognizer, recorded: jsonRecorded)

        #expect((error as? ExitCode) == .failure)
        #expect(recorded.standardOutput.isEmpty)
        #expect(recorded.standardError == ["Error: No text on the screen of Test iPhone reads \"通用\"."])
        let failure = try decodedError(try #require(jsonRecorded.standardOutput.first))
        #expect(failure["code"] as? String == "textNotFound")
    }

    // MARK: - --screenshot

    @Test("--screenshot saves the very screenshot the text was read from")
    func findTextSavesTheScreenshotItRead() async throws {
        let folder = try TemporaryFolder()
        let recorded = RecordedStreams()
        let pngData = DevicectlClient.pngSignature + Data("the screen find-text read".utf8)
        let capturing = DevicectlClient.capturingScreenshots(pngData)
        let captureCount = Mutex(0)
        let countingDevicectl = DevicectlClient { arguments, standardInput in
            if arguments.starts(with: ["device", "capture", "screenshot"]) {
                captureCount.withLock { $0 += 1 }
            }
            return try await capturing.runJSONCommand(arguments, standardInput)
        }

        try await runFindText(
            ["--screenshot", folder.pngPath],
            recognizer: RecordingTextRecognizer(lines: [Self.settingsLabel]),
            devicectl: countingDevicectl,
            recorded: recorded)

        #expect(captureCount.withLock { $0 } == 1, "one screenshot is both read and saved")
        #expect(try Data(contentsOf: URL(filePath: folder.pngPath)) == pngData)
        #expect(recorded.standardOutput == [
            """
            "设置"  pixel (126, 1117)  52 × 28  confidence 0.50
            Found 1 line of text on Test iPhone. Saved the screenshot (828 × 1792 pixels) to \(folder.pngPath).
            """,
        ])
    }

    @Test("--screenshot still saves the screenshot when the text is not on it")
    func findTextSavesTheScreenshotEvenWithoutAMatch() async throws {
        let folder = try TemporaryFolder()
        let recorded = RecordedStreams()

        let error = try await runFindText(
            ["通用", "--screenshot", folder.pngPath],
            recognizer: RecordingTextRecognizer(lines: [Self.settingsLabel]),
            recorded: recorded)

        #expect((error as? ExitCode) == .failure)
        #expect(FileManager.default.fileExists(atPath: folder.pngPath))
        #expect(recorded.standardError == [
            "Error: No text on the screen of Test iPhone reads \"通用\". The screenshot it read is at \(folder.pngPath).",
        ])
    }

    @Test("find-text takes --screenshot but not --screenshot-delay, and checks the folder before connecting")
    func findTextScreenshotOptionIsTheScreenshotItReads() throws {
        let folder = try TemporaryFolder()
        let help = DeviceUseCommandLine.helpMessage(for: FindTextCommand.self)
        #expect(help.contains("--screenshot <"))
        #expect(!help.contains("--screenshot-delay"))
        #expect(try findText(["--screenshot", folder.pngPath]).screenshot == folder.pngPath)
        #expect(try findText([]).screenshotAfterInput == nil)
        #expect(throws: (any Error).self) {
            try DeviceUseCommandLine.parseAsRoot(["find-text", "--screenshot", folder.path(of: "missing/screen.png")])
        }
        #expect(throws: (any Error).self) {
            try DeviceUseCommandLine.parseAsRoot(["find-text", "--screenshot", folder.pngPath, "--screenshot-delay", "1"])
        }
    }

    // MARK: - --language

    @Test("--language replaces the whole list of languages, in the order given")
    func languageOptionReplacesTheList() async throws {
        let recognizer = RecordingTextRecognizer(lines: [Self.settingsLabel])
        let defaultRecognizer = RecordingTextRecognizer(lines: [Self.settingsLabel])

        try await runFindText(["--language", "en-US", "--language", "ja-JP"], recognizer: recognizer, recorded: RecordedStreams())
        try await runFindText([], recognizer: defaultRecognizer, recorded: RecordedStreams())

        #expect(recognizer.requestedLanguages == [[Locale.Language(identifier: "en-US"), Locale.Language(identifier: "ja-JP")]])
        #expect(defaultRecognizer.requestedLanguages == [TextRecognitionLanguages.standard])
        #expect(throws: (any Error).self) {
            try DeviceUseCommandLine.parseAsRoot(["find-text", "--language", " "])
        }
    }

    // MARK: - --orientation

    @Test("with --orientation, every line also gets its center in native portrait pixels")
    func orientationAddsPortraitCoordinates() async throws {
        let recorded = RecordedStreams()
        let jsonRecorded = RecordedStreams()
        let recognizer = RecordingTextRecognizer(lines: [Self.landscapeSettingsLabel])
        let landscapeScreenshots = DevicectlClient.capturingScreenshots(width: 1792, height: 828)

        try await runFindText(["--orientation", "landscape-left"], recognizer: recognizer, devicectl: landscapeScreenshots, recorded: recorded)
        try await runFindText(
            ["--orientation", "landscape-left", "--json"], recognizer: recognizer, devicectl: landscapeScreenshots, recorded: jsonRecorded)

        #expect(recorded.standardOutput == [
            """
            "设置"  pixel (1665, 126)  52 × 28  confidence 1.00  portrait pixel (702, 1665)
            Found 1 line of text on Test iPhone.
            """,
        ])
        let data = try decodedData(try #require(jsonRecorded.standardOutput.first))
        let settings = try #require((data["texts"] as? [[String: Any]])?.first)
        #expect(settings["portraitCenterX"] as? Double == 702)
        #expect(settings["portraitCenterY"] as? Double == 1665)
    }

    @Test("without --orientation, the lines on a landscape screen are converted to portrait in the orientation the display reports")
    func findTextOnALandscapeScreenListsPortraitCoordinates() async throws {
        let recorded = RecordedStreams()
        let jsonRecorded = RecordedStreams()
        let recognizer = RecordingTextRecognizer(lines: [Self.landscapeSettingsLabel])
        let landscapeLeftScreen = DevicectlClient.capturingScreenshots(width: 1792, height: 828, currentOrientation: "rot270")

        try await runFindText([], recognizer: recognizer, devicectl: landscapeLeftScreen, recorded: recorded)
        try await runFindText(["--json"], recognizer: recognizer, devicectl: landscapeLeftScreen, recorded: jsonRecorded)

        // No hint follows: nothing is left for the caller to convert.
        #expect(recorded.standardOutput == [
            """
            "设置"  pixel (1665, 126)  52 × 28  confidence 1.00  portrait pixel (702, 1665)
            Found 1 line of text on Test iPhone.
            """,
        ])
        let data = try decodedData(try #require(jsonRecorded.standardOutput.first))
        #expect(data["landscape"] as? Bool == true)
        let settings = try #require((data["texts"] as? [[String: Any]])?.first)
        #expect(settings["portraitCenterX"] as? Double == 702)
        #expect(settings["portraitCenterY"] as? Double == 1665)
    }

    @Test("with --orientation portrait, a landscape screenshot is listed in its own pixels without asking the display")
    func findTextWithPortraitNamedListsALandscapeScreenshotInItsOwnPixels() async throws {
        let recorded = RecordedStreams()
        let devicectl = RecordingDevicectl.turningInterface(screenshotSizes: [(width: 1792, height: 828)], currentOrientations: ["rot270"])

        try await runFindText(
            ["--orientation", "portrait"],
            recognizer: RecordingTextRecognizer(lines: [Self.landscapeSettingsLabel]),
            devicectl: devicectl.client,
            recorded: recorded)

        #expect(recorded.standardOutput == [
            """
            "设置"  pixel (1665, 126)  52 × 28  confidence 1.00
            Found 1 line of text on Test iPhone.
            """,
        ])
        #expect(devicectl.commandCount(startingWith: DevicectlClient.displaysCommand) == 0)
    }

    @Test("an --orientation that disagrees with the screenshot's shape fails with locationOutOfBounds")
    func orientationThatDisagreesWithTheScreenshotFails() async throws {
        let landscapeOnPortrait = RecordedStreams()
        let upsideDownOnLandscape = RecordedStreams()

        try await runFindText(
            ["--orientation", "landscape-left", "--json"],
            recognizer: RecordingTextRecognizer(lines: [Self.settingsLabel]),
            recorded: landscapeOnPortrait)
        try await runFindText(
            ["--orientation", "portrait-upside-down"],
            recognizer: RecordingTextRecognizer(lines: [Self.landscapeSettingsLabel]),
            devicectl: .capturingScreenshots(width: 1792, height: 828),
            recorded: upsideDownOnLandscape)

        let failure = try decodedError(try #require(landscapeOnPortrait.standardOutput.first))
        #expect(failure["code"] as? String == "locationOutOfBounds")
        #expect(failure["message"] as? String
            == "The screenshot is portrait (828 × 1792 pixels), but --orientation landscape-left is a landscape orientation; leave --orientation out, or pass the orientation the interface is in.")
        #expect(upsideDownOnLandscape.standardError == [
            "Error: The screenshot is landscape (1792 × 828 pixels), but --orientation portrait-upside-down is a portrait orientation; leave --orientation out, or pass the orientation the interface is in.",
        ])
    }

    @Test("--orientation face-up or face-down is a usage error")
    func flatOrientationIsAUsageError() {
        for flatOrientation in ["face-up", "face-down"] {
            #expect(throws: (any Error).self) {
                try DeviceUseCommandLine.parseAsRoot(["find-text", "--orientation", flatOrientation])
            }
        }
    }

    // MARK: - Scripts

    @Test("find-text is a script step whose result lists the lines it found")
    func findTextIsAScriptStep() async throws {
        let script = try InputScript(parsing: "find-text 设置 --language zh-Hans")
        guard case .input(let step) = try #require(script.steps.only).action else {
            Issue.record("find-text did not parse as an input step")
            return
        }
        let clock = ImmediateClock()
        let session = InputSession.recording(
            transport: RecordingInputTransport(clock: clock),
            clock: clock,
            devicectl: .capturingScreenshots(),
            textRecognizer: RecordingTextRecognizer(lines: [Self.photosLabel, Self.settingsLabel]))

        let detail = try await step.perform(on: session)

        #expect(type(of: step).actionName == "find-text")
        #expect(detail == "Found 1 line reading \"设置\": \"设置\" at pixel (126.0, 1117.0)")
    }
}

@Suite("tap, double-tap and long-press --text")
struct TapTextCommandTests {
    private static let photosLabel = RecognizedText(
        string: "照片", confidence: 1, frame: CGRect(x: 300, y: 600, width: 52, height: 28))
    private static let settingsLabel = RecognizedText(
        string: "设置", confidence: 0.5, frame: CGRect(x: 100, y: 1103, width: 52, height: 28))
    /// “设置” on a landscape-left screenshot of the iPhone 11, centered at pixel (1665, 126).
    private static let landscapeSettingsLabel = RecognizedText(
        string: "设置", confidence: 1, frame: CGRect(x: 1639, y: 112, width: 52, height: 28))

    /// Where a touch at `location` lands, as the transport receives it.
    private func touchPoint(_ location: ScreenLocation) throws -> NormalizedPoint {
        try ScreenGeometry.iPhone11.normalizedPoint(for: location)
    }

    /// The point of the first touch in `events`, `nil` when there is none.
    private func firstTouchPoint(_ events: [RecordingInputTransport.Event]) -> NormalizedPoint? {
        for event in events {
            if case .touch(let contacts, _, _) = event {
                return contacts.primary
            }
        }
        return nil
    }

    /// Runs `arguments` as a command on its own on a session whose screen shows what `recognizer` reads,
    /// on screenshots from `devicectl`. Returns the error it threw, if any.
    @discardableResult
    private func runOnItsOwn(
        _ arguments: [String],
        recognizer: RecordingTextRecognizer,
        transport: RecordingInputTransport,
        clock: ImmediateClock,
        devicectl: DevicectlClient = .capturingScreenshots(),
        recorded: RecordedStreams
    ) async throws -> (any Error)? {
        let command = try #require(try DeviceUseCommandLine.parseAsRoot(arguments) as? any InputStep)
        do {
            try await performInput(command, to: recorded.streams, clock: clock) {
                InputSession.recording(transport: transport, clock: clock, devicectl: devicectl, textRecognizer: recognizer)
            }
            return nil
        } catch {
            return error
        }
    }

    private func decodedError(_ line: String) throws -> [String: Any] {
        let envelope = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        return try #require(envelope["error"] as? [String: Any])
    }

    @Test("tap --text touches the middle of the one line that reads the text, and says which line it was")
    func tapTextTouchesTheMiddleOfTheLine() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recorded = RecordedStreams()

        let error = try await runOnItsOwn(
            ["tap", "--text", "设置"],
            recognizer: RecordingTextRecognizer(lines: [Self.photosLabel, Self.settingsLabel]),
            transport: transport,
            clock: clock,
            recorded: recorded)

        #expect(error == nil)
        let settingsCenter = try touchPoint(.pixels(x: 126, y: 1117))
        #expect(transport.takeEvents() == [
            .touch(TouchContacts(primary: settingsCenter), .start, at: .zero),
            .touch(TouchContacts(primary: settingsCenter), .end, at: .milliseconds(80)),
            .barrier(at: .milliseconds(80)),
        ])
        #expect(recorded.standardOutput == ["Tapped \"设置\" at pixel (126.0, 1117.0) on Test iPhone."])
    }

    @Test("double-tap and long-press --text touch the middle of the line too", arguments: [
        (["double-tap", "--text", "设置"], "Double-tapped \"设置\" at pixel (126.0, 1117.0)"),
        (["long-press", "--text", "设置", "--duration", "1"], "Pressed \"设置\" at pixel (126.0, 1117.0) for 1.0 seconds"),
    ])
    func doubleTapAndLongPressTouchTheLine(arguments: [String], expectedDetail: String) async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(
            transport: transport,
            clock: clock,
            devicectl: .capturingScreenshots(),
            textRecognizer: RecordingTextRecognizer(lines: [Self.photosLabel, Self.settingsLabel]))
        let step = try #require(try DeviceUseCommandLine.parseAsRoot(arguments) as? any InputStep)

        let detail = try await step.perform(on: session)

        #expect(detail == expectedDetail)
        #expect(firstTouchPoint(transport.takeEvents()) == (try touchPoint(.pixels(x: 126, y: 1117))))
    }

    @Test("with --orientation, the line on a landscape screenshot is touched where it is in that orientation")
    func tapTextOnALandscapeScreenshotUsesTheOrientation() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recorded = RecordedStreams()

        let error = try await runOnItsOwn(
            ["tap", "--text", "设置", "--orientation", "landscape-left"],
            recognizer: RecordingTextRecognizer(lines: [Self.landscapeSettingsLabel]),
            transport: transport,
            clock: clock,
            devicectl: .capturingScreenshots(width: 1792, height: 828),
            recorded: recorded)

        #expect(error == nil)
        #expect(firstTouchPoint(transport.takeEvents())
            == (try touchPoint(.pixels(x: 1665, y: 126, orientation: .landscapeLeft))))
        #expect(recorded.standardOutput == ["Tapped \"设置\" at pixel (1665.0, 126.0) in landscape-left on Test iPhone."])
    }

    @Test("without --orientation, the line on a landscape screen is touched in the orientation the display reports")
    func tapTextOnALandscapeScreenUsesTheReadOrientation() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recorded = RecordedStreams()
        let devicectl = RecordingDevicectl.turningInterface(screenshotSizes: [(width: 1792, height: 828)], currentOrientations: ["rot270"])

        let error = try await runOnItsOwn(
            ["tap", "--text", "设置"],
            recognizer: RecordingTextRecognizer(lines: [Self.landscapeSettingsLabel]),
            transport: transport,
            clock: clock,
            devicectl: devicectl.client,
            recorded: recorded)

        #expect(error == nil)
        #expect(firstTouchPoint(transport.takeEvents())
            == (try touchPoint(.pixels(x: 1665, y: 126, orientation: .landscapeLeft))))
        #expect(recorded.standardOutput == ["Tapped \"设置\" at pixel (1665.0, 126.0) in landscape-left on Test iPhone."])
        // The display is read after the screenshot, whatever orientation the session started in.
        #expect(devicectl.commands.map { Array($0.prefix(3)) } == [["device", "capture", "screenshot"], DevicectlClient.displaysCommand])
    }

    @Test("a screenshot whose shape disagrees with the display is taken again a second later, and the text read once they agree")
    func shapeDisagreeingWithTheOrientationIsRetriedOnce() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recorded = RecordedStreams()
        let recognizer = RecordingTextRecognizer(lines: [Self.landscapeSettingsLabel])
        // The display already reports landscape-left; the first screenshot is still portrait.
        let devicectl = RecordingDevicectl.turningInterface(
            screenshotSizes: [(width: 828, height: 1792), (width: 1792, height: 828)], currentOrientations: ["rot270"])

        let error = try await runOnItsOwn(
            ["tap", "--text", "设置"], recognizer: recognizer, transport: transport, clock: clock, devicectl: devicectl.client, recorded: recorded)

        #expect(error == nil)
        #expect(firstTouchPoint(transport.takeEvents())
            == (try touchPoint(.pixels(x: 1665, y: 126, orientation: .landscapeLeft))))
        #expect(devicectl.commandCount(startingWith: ["device", "capture", "screenshot"]) == 2)
        #expect(devicectl.commandCount(startingWith: DevicectlClient.displaysCommand) == 2)
        #expect(recognizer.requestedLanguages.count == 1)
        #expect(clock.elapsed >= .seconds(1))
    }

    @Test("a screenshot whose shape still disagrees with the display a second later fails with locationOutOfBounds, and nothing is touched")
    func shapeStillDisagreeingFailsWithLocationOutOfBounds() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recorded = RecordedStreams()
        let devicectl = RecordingDevicectl.turningInterface(screenshotSizes: [(width: 1792, height: 828)], currentOrientations: ["rot0"])

        let error = try await runOnItsOwn(
            ["tap", "--text", "设置", "--json"],
            recognizer: RecordingTextRecognizer(lines: [Self.landscapeSettingsLabel]),
            transport: transport,
            clock: clock,
            devicectl: devicectl.client,
            recorded: recorded)

        #expect((error as? ExitCode) == .failure)
        #expect(transport.takeEvents().isEmpty)
        let failure = try decodedError(try #require(recorded.standardOutput.first))
        #expect(failure["code"] as? String == "locationOutOfBounds")
        #expect(failure["message"] as? String
            == "The interface is turning (the screenshot is 1792 × 828 but the display reports portrait); try again.")
        #expect(devicectl.commandCount(startingWith: ["device", "capture", "screenshot"]) == 2)
        #expect(clock.elapsed == .seconds(1))
    }

    @Test("an --orientation that disagrees with the screenshot's shape is refused, and nothing is touched")
    func orientationThatDisagreesWithTheScreenshotIsRejected() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recorded = RecordedStreams()

        let error = try await runOnItsOwn(
            ["tap", "--text", "设置", "--orientation", "landscape-right"],
            recognizer: RecordingTextRecognizer(lines: [Self.settingsLabel]),
            transport: transport,
            clock: clock,
            recorded: recorded)

        #expect((error as? ExitCode) == .failure)
        #expect(transport.takeEvents().isEmpty)
        #expect(recorded.standardError == [
            "Error: The screenshot is portrait (828 × 1792 pixels), but --orientation landscape-right is a landscape orientation; leave --orientation out, or pass the orientation the interface is in.",
        ])
    }

    @Test("--orientation portrait on a landscape screenshot is refused like any other disagreement, and nothing is touched")
    func portraitOrientationOnALandscapeScreenshotIsRejected() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recorded = RecordedStreams()

        let error = try await runOnItsOwn(
            ["tap", "--text", "设置", "--orientation", "portrait"],
            recognizer: RecordingTextRecognizer(lines: [Self.landscapeSettingsLabel]),
            transport: transport,
            clock: clock,
            devicectl: .capturingScreenshots(width: 1792, height: 828),
            recorded: recorded)

        #expect((error as? ExitCode) == .failure)
        #expect(transport.takeEvents().isEmpty)
        #expect(recorded.standardError == [
            "Error: The screenshot is landscape (1792 × 828 pixels), but --orientation portrait is a portrait orientation; leave --orientation out, or pass the orientation the interface is in.",
        ])
    }

    @Test("text no line reads fails with textNotFound, and nothing is touched")
    func tapTextWithoutMatchSendsNothing() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recorded = RecordedStreams()

        let error = try await runOnItsOwn(
            ["tap", "--text", "通用", "--json"],
            recognizer: RecordingTextRecognizer(lines: [Self.photosLabel, Self.settingsLabel]),
            transport: transport,
            clock: clock,
            recorded: recorded)

        #expect((error as? ExitCode) == .failure)
        #expect(transport.takeEvents().isEmpty)
        let failure = try decodedError(try #require(recorded.standardOutput.first))
        #expect(failure["code"] as? String == "textNotFound")
        #expect(failure["message"] as? String == "No text on the screen of Test iPhone reads \"通用\".")
    }

    @Test("text several lines read fails with multipleTextsMatched listing each, and nothing is touched")
    func tapTextWithSeveralMatchesSendsNothing() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recorded = RecordedStreams()
        let photosCaption = RecognizedText(
            string: "照片", confidence: 0.9, frame: CGRect(x: 40, y: 1500, width: 52, height: 28))

        let error = try await runOnItsOwn(
            ["long-press", "--text", "照片", "--json"],
            recognizer: RecordingTextRecognizer(lines: [Self.photosLabel, photosCaption]),
            transport: transport,
            clock: clock,
            recorded: recorded)

        #expect((error as? ExitCode) == .failure)
        #expect(transport.takeEvents().isEmpty)
        let failure = try decodedError(try #require(recorded.standardOutput.first))
        #expect(failure["code"] as? String == "multipleTextsMatched")
        let message = try #require(failure["message"] as? String)
        #expect(message.contains("\"照片\" at pixel (326.0, 614.0)"))
        #expect(message.contains("\"照片\" at pixel (66.0, 1514.0)"))
    }

    @Test("--language replaces the languages the text is recognized in")
    func tapTextUsesTheGivenLanguages() async throws {
        let clock = ImmediateClock()
        let recognizer = RecordingTextRecognizer(lines: [Self.settingsLabel])
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(
            transport: transport,
            clock: clock,
            devicectl: .capturingScreenshots(),
            textRecognizer: recognizer)
        let step = try #require(
            try DeviceUseCommandLine.parseAsRoot(["tap", "--text", "设置", "--language", "zh-Hans"]) as? any InputStep)

        _ = try await step.perform(on: session)

        #expect(recognizer.requestedLanguages == [[Locale.Language(identifier: "zh-Hans")]])
        #expect(firstTouchPoint(transport.takeEvents()) == (try touchPoint(.pixels(x: 126, y: 1117))))
    }

    @Test("a script line can tap text, with the same options as the command")
    func scriptLineCanTapText() async throws {
        let script = try InputScript(parsing: """
            tap --text 设置
            double-tap --text "照片"
            """)
        guard case .input(let tapStep) = try #require(script.steps.first).action else {
            Issue.record("tap --text did not parse as an input step")
            return
        }
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(
            transport: transport,
            clock: clock,
            devicectl: .capturingScreenshots(),
            textRecognizer: RecordingTextRecognizer(lines: [Self.photosLabel, Self.settingsLabel]))

        let detail = try await tapStep.perform(on: session)

        #expect(script.steps.count == 2)
        #expect(detail == "Tapped \"设置\" at pixel (126.0, 1117.0)")
        #expect(firstTouchPoint(transport.takeEvents()) == (try touchPoint(.pixels(x: 126, y: 1117))))
    }
}

@Suite("wait-for-text")
struct WaitForTextCommandTests {
    private static let settingsLabel = RecognizedText(
        string: "设置", confidence: 0.5, frame: CGRect(x: 100, y: 1103, width: 52, height: 28))

    private func waitForText(_ arguments: [String]) throws -> WaitForTextCommand {
        try #require(try DeviceUseCommandLine.parseAsRoot(["wait-for-text"] + arguments) as? WaitForTextCommand)
    }

    /// Runs `wait-for-text` with `arguments` as a command on its own, on a session whose screen reads as
    /// `recognizer` answers, timed by `clock`. Returns the error it threw, if any.
    @discardableResult
    private func runWaitForText(
        _ arguments: [String],
        recognizer: RecordingTextRecognizer,
        clock: ImmediateClock = ImmediateClock(),
        recorded: RecordedStreams
    ) async throws -> (any Error)? {
        let command = try waitForText(arguments)
        let transport = RecordingInputTransport(clock: clock)
        defer { #expect(transport.takeEvents().isEmpty, "wait-for-text sends no input") }
        do {
            try await performInput(command, to: recorded.streams, clock: clock) {
                InputSession.recording(
                    transport: transport, clock: clock, devicectl: .capturingScreenshots(), textRecognizer: recognizer)
            }
            return nil
        } catch {
            return error
        }
    }

    /// The `data` (`key` "data") or `error` (`key` "error") object of a JSON result.
    private func decodedObject(_ key: String, in line: String) throws -> [String: Any] {
        let envelope = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        return try #require(envelope[key] as? [String: Any])
    }

    // MARK: - Appearing

    @Test("once the text appears, wait-for-text says where it is and how long it took")
    func waitForTextReportsHowLongItTook() async throws {
        let clock = ImmediateClock()
        let recorded = RecordedStreams()
        let jsonRecorded = RecordedStreams()

        let error = try await runWaitForText(
            ["设置"], recognizer: RecordingTextRecognizer(results: [[], [], [Self.settingsLabel]]), clock: clock, recorded: recorded)
        try await runWaitForText(
            ["设置", "--json"], recognizer: RecordingTextRecognizer(results: [[], [Self.settingsLabel]]), recorded: jsonRecorded)

        #expect(error == nil)
        #expect(clock.elapsed == .milliseconds(500), "two pauses of 250 ms between three readings")
        #expect(recorded.standardOutput == ["Found \"设置\" at pixel (126.0, 1117.0) after 0.5 seconds on Test iPhone."])
        #expect(recorded.standardError.isEmpty)
        let data = try decodedObject("data", in: try #require(jsonRecorded.standardOutput.first))
        #expect(data["action"] as? String == "wait-for-text")
        #expect(data["detail"] as? String == "Found \"设置\" at pixel (126.0, 1117.0) after 0.25 seconds")
    }

    @Test("text already on the screen is found on the first reading")
    func waitForTextFindsTextThatIsAlreadyThere() async throws {
        let clock = ImmediateClock()
        let recognizer = RecordingTextRecognizer(lines: [Self.settingsLabel])
        let recorded = RecordedStreams()

        try await runWaitForText(["设置", "--language", "zh-Hans"], recognizer: recognizer, clock: clock, recorded: recorded)

        #expect(clock.elapsed == .zero)
        #expect(recognizer.requestedLanguages == [[Locale.Language(identifier: "zh-Hans")]])
        #expect(recorded.standardOutput == ["Found \"设置\" at pixel (126.0, 1117.0) after 0.0 seconds on Test iPhone."])
    }

    @Test("text that does not appear within --timeout fails with textNotFound once the whole timeout has passed")
    func waitForTextTimesOutWithTextNotFound() async throws {
        let clock = ImmediateClock()
        let recorded = RecordedStreams()
        let jsonRecorded = RecordedStreams()

        let error = try await runWaitForText(
            ["不存在的文字", "--timeout", "3"], recognizer: RecordingTextRecognizer(lines: [Self.settingsLabel]), clock: clock, recorded: recorded)
        try await runWaitForText(
            ["不存在的文字", "--timeout", "3", "--json"], recognizer: RecordingTextRecognizer(lines: []), recorded: jsonRecorded)

        #expect((error as? ExitCode) == .failure)
        #expect(clock.elapsed == .seconds(3))
        #expect(recorded.standardOutput.isEmpty)
        #expect(recorded.standardError == ["Error: \"不存在的文字\" did not appear on the screen of Test iPhone within 3.0 seconds."])
        let failure = try decodedObject("error", in: try #require(jsonRecorded.standardOutput.first))
        #expect(failure["code"] as? String == "textNotFound")
    }

    @Test("without --timeout, wait-for-text waits 10 seconds")
    func waitForTextWaitsTenSecondsByDefault() async throws {
        let clock = ImmediateClock()

        let error = try await runWaitForText(["设置"], recognizer: RecordingTextRecognizer(lines: []), clock: clock, recorded: RecordedStreams())

        #expect((error as? ExitCode) == .failure)
        #expect(clock.elapsed == .seconds(10))
    }

    @Test("text that several lines read fails with multipleTextsMatched at once")
    func waitForTextWithSeveralMatchesFails() async throws {
        let clock = ImmediateClock()
        let recorded = RecordedStreams()
        let settingsCaption = RecognizedText(
            string: "设置", confidence: 1, frame: CGRect(x: 40, y: 1500, width: 52, height: 28))

        try await runWaitForText(
            ["设置", "--json"],
            recognizer: RecordingTextRecognizer(lines: [Self.settingsLabel, settingsCaption]),
            clock: clock,
            recorded: recorded)

        #expect(clock.elapsed == .zero)
        let failure = try decodedObject("error", in: try #require(recorded.standardOutput.first))
        #expect(failure["code"] as? String == "multipleTextsMatched")
    }

    // MARK: - --gone

    @Test("with --gone, wait-for-text waits until no line reads the text and says how long it took")
    func goneWaitsForTheTextToDisappear() async throws {
        let clock = ImmediateClock()
        let recorded = RecordedStreams()

        let error = try await runWaitForText(
            ["设置", "--gone"],
            recognizer: RecordingTextRecognizer(results: [[Self.settingsLabel], [Self.settingsLabel], []]),
            clock: clock,
            recorded: recorded)

        #expect(error == nil)
        #expect(clock.elapsed == .milliseconds(500))
        #expect(recorded.standardOutput == ["\"设置\" is gone after 0.5 seconds on Test iPhone."])
    }

    @Test("with --gone, text still on the screen after --timeout fails with textNotFound saying it is still there")
    func goneTimesOutWhileTheTextStays() async throws {
        let clock = ImmediateClock()
        let recorded = RecordedStreams()

        let error = try await runWaitForText(
            ["设置", "--gone", "--timeout", "2"],
            recognizer: RecordingTextRecognizer(lines: [Self.settingsLabel]),
            clock: clock,
            recorded: recorded)

        #expect((error as? ExitCode) == .failure)
        #expect(clock.elapsed == .seconds(2))
        #expect(recorded.standardError == ["Error: \"设置\" is still on the screen of Test iPhone after 2.0 seconds."])
    }

    // MARK: - Options

    @Test("--timeout takes zero or a positive number of seconds, at most a day")
    func timeoutIsCheckedBeforeConnecting() throws {
        #expect(try waitForText(["设置"]).timeout == 10)
        #expect(try waitForText(["设置", "--timeout", "0"]).timeout == 0)
        #expect(try waitForText(["设置", "--timeout", "2.5"]).timeout == 2.5)
        for rejectedTimeout in ["-1", "86401", "nan", "inf"] {
            #expect(throws: (any Error).self, "--timeout \(rejectedTimeout)") {
                try DeviceUseCommandLine.parseAsRoot(["wait-for-text", "设置", "--timeout", rejectedTimeout])
            }
        }
    }

    @Test("--timeout 0 reads the screen exactly once")
    func zeroTimeoutReadsOnce() async throws {
        let clock = ImmediateClock()
        let recognizer = RecordingTextRecognizer(results: [[], [Self.settingsLabel]])

        let error = try await runWaitForText(["设置", "--timeout", "0"], recognizer: recognizer, clock: clock, recorded: RecordedStreams())

        #expect((error as? ExitCode) == .failure)
        #expect(recognizer.requestedLanguages.count == 1)
    }

    @Test("the text is required and cannot be blank")
    func textIsRequired() {
        for arguments in [["wait-for-text"], ["wait-for-text", " "], ["wait-for-text", "--gone"]] {
            #expect(throws: (any Error).self, "\(arguments)") {
                try DeviceUseCommandLine.parseAsRoot(arguments)
            }
        }
    }

    @Test("wait-for-text sends no input, so it takes neither --screenshot nor --screenshot-delay")
    func waitForTextTakesNoScreenshotOptions() throws {
        let help = DeviceUseCommandLine.helpMessage(for: WaitForTextCommand.self)
        #expect(!help.contains("--screenshot"))
        #expect(try waitForText(["设置"]).screenshotAfterInput == nil)
        #expect(throws: (any Error).self) {
            try DeviceUseCommandLine.parseAsRoot(["wait-for-text", "设置", "--screenshot-delay", "1"])
        }
    }

    // MARK: - Scripts

    @Test("wait-for-text is a script step with the same options as the command")
    func waitForTextIsAScriptStep() async throws {
        let script = try InputScript(parsing: """
            wait-for-text "设置" --timeout 5
            wait-for-text 通用 --gone --timeout 1
            """)
        guard case .input(let waitStep) = try #require(script.steps.first).action,
              case .input(let goneStep) = try #require(script.steps.last).action
        else {
            Issue.record("wait-for-text did not parse as an input step")
            return
        }
        let clock = ImmediateClock()
        let session = InputSession.recording(
            transport: RecordingInputTransport(clock: clock),
            clock: clock,
            devicectl: .capturingScreenshots(),
            textRecognizer: RecordingTextRecognizer(results: [[], [Self.settingsLabel]]))

        let detail = try await waitStep.perform(on: session)
        let goneDetail = try await goneStep.perform(on: session)

        #expect(type(of: waitStep).actionName == "wait-for-text")
        #expect(detail == "Found \"设置\" at pixel (126.0, 1117.0) after 0.25 seconds")
        #expect(goneDetail == "\"通用\" is gone after 0.0 seconds")
    }
}

private extension Array {
    /// The single element, or `nil` when there are none or several.
    var only: Element? {
        count == 1 ? first : nil
    }
}

@Suite("paste --allow-prompt")
struct PasteAllowPromptCommandTests {
    private static let promptTitle = RecognizedText(
        string: "“备忘录”想从“dtpasteboardd”粘贴", confidence: 1, frame: CGRect(x: 180, y: 780, width: 470, height: 36))
    private static let allowButton = RecognizedText(
        string: "允许粘贴", confidence: 1, frame: CGRect(x: 350, y: 900, width: 128, height: 36))
    private static let doNotAllowButton = RecognizedText(
        string: "不允许粘贴", confidence: 1, frame: CGRect(x: 340, y: 1000, width: 148, height: 36))

    /// A devicectl that accepts every pasteboard write and captures iPhone 11 screenshots.
    private static let pastingAndCapturing: DevicectlClient = {
        let screenshots = DevicectlClient.capturingScreenshots()
        return DevicectlClient { arguments, standardInput in
            if arguments.starts(with: ["device", "pasteboard", "copy"]) {
                return Data(#"{"info": {"outcome": "success"}, "result": {}}"#.utf8)
            }
            return try await screenshots.runJSONCommand(arguments, standardInput)
        }
    }()

    /// Runs `paste` with `arguments` as a command on its own on a session whose screen shows what
    /// `recognizer` reads. Returns the error it threw, if any, and the input sent.
    @discardableResult
    private func runPaste(
        _ arguments: [String],
        recognizer: RecordingTextRecognizer,
        recorded: RecordedStreams
    ) async throws -> (error: (any Error)?, events: [RecordingInputTransport.Event]) {
        let command = try #require(try DeviceUseCommandLine.parseAsRoot(["paste"] + arguments) as? PasteCommand)
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        do {
            try await performInput(command, to: recorded.streams, clock: clock) {
                InputSession.recording(
                    transport: transport, clock: clock, devicectl: Self.pastingAndCapturing, textRecognizer: recognizer)
            }
            return (nil, transport.takeEvents())
        } catch {
            return (error, transport.takeEvents())
        }
    }

    private func touchCount(_ events: [RecordingInputTransport.Event]) -> Int {
        events.count { event in
            if case .touch(_, .start, _) = event { true } else { false }
        }
    }

    /// The `data` (`key` "data") or `error` (`key` "error") object of a JSON result.
    private func decodedObject(_ key: String, in line: String) throws -> [String: Any] {
        let envelope = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        return try #require(envelope[key] as? [String: Any])
    }

    @Test("with the prompt on the screen, paste --allow-prompt taps Allow and says so")
    func allowPromptSaysItAllowedThePrompt() async throws {
        let recorded = RecordedStreams()

        let run = try await runPaste(
            ["你好", "--allow-prompt"],
            recognizer: RecordingTextRecognizer(lines: [Self.promptTitle, Self.doNotAllowButton, Self.allowButton]),
            recorded: recorded)

        #expect(run.error == nil)
        #expect(touchCount(run.events) == 1)
        #expect(recorded.standardOutput == ["Pasted 2 characters and allowed the paste prompt on Test iPhone."])
    }

    @Test("without the prompt on the screen, paste --allow-prompt says none appeared")
    func allowPromptSaysWhenNoPromptAppeared() async throws {
        let recorded = RecordedStreams()

        let run = try await runPaste(
            ["你好", "--allow-prompt"], recognizer: RecordingTextRecognizer(lines: []), recorded: recorded)

        #expect(run.error == nil)
        #expect(touchCount(run.events) == 0)
        #expect(recorded.standardOutput == ["Pasted 2 characters without a paste prompt on Test iPhone."])
    }

    @Test("with --json, paste --allow-prompt reports whether the prompt appeared and was allowed")
    func allowPromptJSONReportsThePasteOutcome() async throws {
        let allowedRecorded = RecordedStreams()
        let noPromptRecorded = RecordedStreams()
        let plainRecorded = RecordedStreams()

        try await runPaste(
            ["你好", "--allow-prompt", "--json"],
            recognizer: RecordingTextRecognizer(lines: [Self.promptTitle, Self.allowButton]),
            recorded: allowedRecorded)
        try await runPaste(
            ["你好", "--allow-prompt", "--json"], recognizer: RecordingTextRecognizer(lines: []), recorded: noPromptRecorded)
        try await runPaste(["你好", "--json"], recognizer: RecordingTextRecognizer(lines: []), recorded: plainRecorded)

        let allowedData = try decodedObject("data", in: try #require(allowedRecorded.standardOutput.first))
        #expect(allowedData["detail"] as? String == "Pasted 2 characters and allowed the paste prompt")
        let allowedOutcome = try #require(allowedData["pasteOutcome"] as? [String: Bool])
        #expect(allowedOutcome == ["promptAppeared": true, "promptAllowed": true])
        let noPromptData = try decodedObject("data", in: try #require(noPromptRecorded.standardOutput.first))
        let noPromptOutcome = try #require(noPromptData["pasteOutcome"] as? [String: Bool])
        #expect(noPromptOutcome == ["promptAppeared": false, "promptAllowed": false])
        let plainData = try decodedObject("data", in: try #require(plainRecorded.standardOutput.first))
        #expect(plainData["pasteOutcome"] == nil)
        #expect(plainData["detail"] as? String == "Pasted 2 characters")
    }

    @Test("a prompt without a known Allow line fails with textNotFound, saying the text was sent")
    func allowPromptWithoutAllowLineFails() async throws {
        let recorded = RecordedStreams()
        let jsonRecorded = RecordedStreams()
        let lines = [Self.promptTitle, Self.doNotAllowButton]

        let run = try await runPaste(["你好", "--allow-prompt"], recognizer: RecordingTextRecognizer(lines: lines), recorded: recorded)
        try await runPaste(["你好", "--allow-prompt", "--json"], recognizer: RecordingTextRecognizer(lines: lines), recorded: jsonRecorded)

        #expect((run.error as? ExitCode) == .failure)
        #expect(touchCount(run.events) == 0)
        #expect(recorded.standardOutput.isEmpty)
        let message = try #require(recorded.standardError.first)
        #expect(message.hasPrefix("Error: "))
        #expect(message.contains("Command-V was sent"))
        let failure = try decodedObject("error", in: try #require(jsonRecorded.standardOutput.first))
        #expect(failure["code"] as? String == "textNotFound")
    }

    @Test("a script line can paste with --allow-prompt")
    func scriptLineCanAllowThePrompt() async throws {
        let script = try InputScript(parsing: #"paste "你好" --allow-prompt"#)
        guard case .input(let pasteStep) = try #require(script.steps.first).action else {
            Issue.record("paste --allow-prompt did not parse as an input step")
            return
        }
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(
            transport: transport,
            clock: clock,
            devicectl: Self.pastingAndCapturing,
            textRecognizer: RecordingTextRecognizer(lines: [Self.promptTitle, Self.allowButton]))

        let detail = try await pasteStep.perform(on: session)

        #expect(detail == "Pasted 2 characters and allowed the paste prompt")
        #expect(touchCount(transport.takeEvents()) == 1)
    }
}

@Suite("paste --restore-pasteboard")
struct PasteRestorePasteboardCommandTests {
    private static let promptTitle = RecognizedText(
        string: "“备忘录”想从“dtpasteboardd”粘贴", confidence: 1, frame: CGRect(x: 180, y: 780, width: 470, height: 36))
    private static let allowButton = RecognizedText(
        string: "允许粘贴", confidence: 1, frame: CGRect(x: 350, y: 900, width: 128, height: 36))

    /// A devicectl that saves, writes and restores the pasteboard, captures iPhone 11 screenshots, and records
    /// the pasteboard commands it ran. With `deviceHoldsNothing`, saving reports an empty device pasteboard.
    private final class PasteboardDevicectl: Sendable {
        private let recordedPasteboardCommands = Mutex<[[String]]>([])
        private let deviceHoldsNothing: Bool

        init(deviceHoldsNothing: Bool = false) {
            self.deviceHoldsNothing = deviceHoldsNothing
        }

        /// The first four words of each pasteboard command, oldest first.
        var pasteboardCommands: [[String]] {
            recordedPasteboardCommands.withLock { $0 }
        }

        var client: DevicectlClient {
            let screenshots = DevicectlClient.capturingScreenshots()
            return DevicectlClient { [self] arguments, standardInput in
                if arguments.starts(with: ["device", "capture", "screenshot"]) || arguments.starts(with: DevicectlClient.displaysCommand) {
                    return try await screenshots.runJSONCommand(arguments, standardInput)
                }
                recordedPasteboardCommands.withLock { $0.append(Array(arguments.prefix(4))) }
                if deviceHoldsNothing, arguments.starts(with: ["device", "pasteboard", "transfer", "from"]) {
                    return Data(#"{"info": {"outcome": "success"}, "result": {"itemCount": 0, "types": []}}"#.utf8)
                }
                return Data(#"{"info": {"outcome": "success"}, "result": {}}"#.utf8)
            }
        }
    }

    /// Runs `paste` with `arguments` as a command on its own on a session whose screen shows `lines`.
    @discardableResult
    private func runPaste(
        _ arguments: [String],
        lines: [RecognizedText],
        devicectl: PasteboardDevicectl = PasteboardDevicectl(),
        recorded: RecordedStreams
    ) async throws -> (error: (any Error)?, events: [RecordingInputTransport.Event]) {
        let command = try #require(try DeviceUseCommandLine.parseAsRoot(["paste"] + arguments) as? PasteCommand)
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        do {
            try await performInput(command, to: recorded.streams, clock: clock) {
                InputSession.recording(
                    transport: transport, clock: clock, devicectl: devicectl.client, textRecognizer: RecordingTextRecognizer(lines: lines))
            }
            return (nil, transport.takeEvents())
        } catch {
            return (error, transport.takeEvents())
        }
    }

    private func decodedData(in line: String) throws -> [String: Any] {
        let envelope = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        return try #require(envelope["data"] as? [String: Any])
    }

    @Test("without a prompt, paste --restore-pasteboard saves and restores the pasteboard and says so")
    func restorePasteboardSaysItRestoredThePasteboard() async throws {
        let recorded = RecordedStreams()
        let devicectl = PasteboardDevicectl()

        let run = try await runPaste(["你好", "--restore-pasteboard"], lines: [], devicectl: devicectl, recorded: recorded)

        #expect(run.error == nil)
        #expect(devicectl.pasteboardCommands == [
            ["device", "pasteboard", "transfer", "from"],
            ["device", "pasteboard", "copy", "--device"],
            ["device", "pasteboard", "transfer", "to"],
        ])
        #expect(recorded.standardOutput == ["Pasted 2 characters without a paste prompt and restored the pasteboard on Test iPhone."])
    }

    @Test("paste --restore-pasteboard says it emptied a pasteboard that was empty, in words and in JSON")
    func restorePasteboardSaysItEmptiedAnEmptyPasteboard() async throws {
        let recorded = RecordedStreams()
        let jsonRecorded = RecordedStreams()
        let devicectl = PasteboardDevicectl(deviceHoldsNothing: true)

        let run = try await runPaste(["你好", "--restore-pasteboard"], lines: [], devicectl: devicectl, recorded: recorded)
        try await runPaste(
            ["你好", "--restore-pasteboard", "--json"], lines: [], devicectl: PasteboardDevicectl(deviceHoldsNothing: true), recorded: jsonRecorded)

        #expect(run.error == nil)
        #expect(devicectl.pasteboardCommands == [
            ["device", "pasteboard", "transfer", "from"],
            ["device", "pasteboard", "copy", "--device"],
            ["device", "pasteboard", "copy", "--device"],
        ])
        #expect(recorded.standardOutput == [
            "Pasted 2 characters without a paste prompt and emptied the pasteboard again on Test iPhone. It was empty before; it now holds one empty text item, the closest to empty devicectl can leave it.",
        ])
        let data = try decodedData(in: try #require(jsonRecorded.standardOutput.first))
        let outcome = try #require(data["pasteOutcome"] as? [String: Bool])
        #expect(outcome == ["promptAppeared": false, "promptAllowed": false, "pasteboardRestored": true, "pasteboardWasEmpty": true])
    }

    @Test("with --allow-prompt too, paste allows the prompt, restores the pasteboard and says both")
    func restorePasteboardWithAllowPromptSaysBoth() async throws {
        let recorded = RecordedStreams()

        let run = try await runPaste(
            ["你好", "--allow-prompt", "--restore-pasteboard"], lines: [Self.promptTitle, Self.allowButton], recorded: recorded)

        #expect(run.error == nil)
        #expect(recorded.standardOutput == ["Pasted 2 characters, allowed the paste prompt and restored the pasteboard on Test iPhone."])
    }

    @Test("while the prompt waits, paste --restore-pasteboard taps nothing and says the pasteboard holds the pasted text")
    func restorePasteboardSaysWhenThePromptWaits() async throws {
        let recorded = RecordedStreams()
        let jsonRecorded = RecordedStreams()
        let devicectl = PasteboardDevicectl()
        let lines = [Self.promptTitle, Self.allowButton]

        let run = try await runPaste(["你好", "--restore-pasteboard"], lines: lines, devicectl: devicectl, recorded: recorded)
        try await runPaste(["你好", "--restore-pasteboard", "--json"], lines: lines, recorded: jsonRecorded)

        #expect(run.error == nil)
        #expect(!run.events.contains { event in
            if case .touch = event { true } else { false }
        })
        #expect(!devicectl.pasteboardCommands.contains(["device", "pasteboard", "transfer", "to"]))
        #expect(recorded.standardOutput == [
            "Pasted 2 characters and left the paste prompt waiting without restoring the pasteboard on Test iPhone. The device pasteboard holds the pasted text until it is restored or replaced.",
        ])
        let data = try decodedData(in: try #require(jsonRecorded.standardOutput.first))
        #expect(data["detail"] as? String == "Pasted 2 characters and left the paste prompt waiting without restoring the pasteboard")
        let outcome = try #require(data["pasteOutcome"] as? [String: Bool])
        #expect(outcome == ["promptAppeared": true, "promptAllowed": false, "pasteboardRestored": false])
    }

    @Test("with --json, paste --restore-pasteboard reports that the pasteboard was restored")
    func restorePasteboardJSONReportsTheRestore() async throws {
        let recorded = RecordedStreams()

        try await runPaste(["你好", "--restore-pasteboard", "--json"], lines: [], recorded: recorded)

        let data = try decodedData(in: try #require(recorded.standardOutput.first))
        let outcome = try #require(data["pasteOutcome"] as? [String: Bool])
        #expect(outcome == ["promptAppeared": false, "promptAllowed": false, "pasteboardRestored": true])
    }

    @Test("a script line can paste with --restore-pasteboard")
    func scriptLineCanRestoreThePasteboard() async throws {
        let script = try InputScript(parsing: #"paste "你好" --restore-pasteboard"#)
        guard case .input(let pasteStep) = try #require(script.steps.first).action else {
            Issue.record("paste --restore-pasteboard did not parse as an input step")
            return
        }
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = PasteboardDevicectl()
        let session = InputSession.recording(
            transport: transport, clock: clock, devicectl: devicectl.client, textRecognizer: RecordingTextRecognizer(lines: []))

        let detail = try await pasteStep.perform(on: session)

        #expect(detail == "Pasted 2 characters without a paste prompt and restored the pasteboard")
        #expect(devicectl.pasteboardCommands.last == ["device", "pasteboard", "transfer", "to"])
        #expect(!transport.takeEvents().contains { event in
            if case .touch = event { true } else { false }
        })
    }
}
