import ArgumentParser
import Foundation
import Synchronization
import Testing
import DeviceUse
import TestingSupport
@testable import DeviceUseCommand

@Suite("Input steps")
struct InputStepTests {
    private func step(_ arguments: [String]) throws -> any InputStep {
        try #require(try DeviceUseCommandLine.parseAsRoot(arguments) as? any InputStep)
    }

    /// A devicectl that accepts every pasteboard write, so `paste` can run on a recording session.
    private static let acceptingDevicectl = DevicectlClient { _, _ in
        Data(#"{"info": {"outcome": "success"}, "result": {}}"#.utf8)
    }

    @Test("a tap step performs a tap on the session it is given")
    func tapStepPerformsATapOnTheGivenSession() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        let detail = try await step(["tap", "414", "896"]).perform(on: session)

        let center = NormalizedPoint(horizontal: 0.5, vertical: 0.5)
        #expect(detail == "Tapped pixel (414.0, 896.0)")
        #expect(transport.takeEvents() == [
            .touch(TouchContacts(primary: center), .start, at: .zero),
            .touch(TouchContacts(primary: center), .end, at: .milliseconds(80)),
            .barrier(at: .milliseconds(80)),
        ])
    }

    @Test("without --orientation a command reads its coordinates in the orientation the session started in, without asking the device again")
    func autoUsesTheSessionOrientationAtStart() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let landscapeLeftScreen = ScreenGeometry(pixelWidth: 828, pixelHeight: 1792, pointScale: 2, rotationFromNativeOrientation: 270)
        // The unimplemented devicectl fails the step if it reads the display.
        let session = InputSession.recording(transport: transport, clock: clock, screen: landscapeLeftScreen, devicectl: .unimplemented)

        let detail = try await step(["tap", "896", "66"]).perform(on: session)

        // Landscape-left pixel (896, 66) is portrait pixel (828 − 66, 896) = (762, 896).
        let portraitPoint = NormalizedPoint(horizontal: 762.0 / 828, vertical: 896.0 / 1792)
        #expect(detail == "Tapped pixel (896.0, 66.0) in landscape-left")
        #expect(transport.takeEvents() == [
            .touch(TouchContacts(primary: portraitPoint), .start, at: .zero),
            .touch(TouchContacts(primary: portraitPoint), .end, at: .milliseconds(80)),
            .barrier(at: .milliseconds(80)),
        ])
    }

    @Test("a fixed --orientation wins over the orientation the session started in")
    func fixedOrientationOverridesAutoOnTheSession() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let landscapeLeftScreen = ScreenGeometry(pixelWidth: 828, pixelHeight: 1792, pointScale: 2, rotationFromNativeOrientation: 270)
        let session = InputSession.recording(transport: transport, clock: clock, screen: landscapeLeftScreen)

        let detail = try await step(["tap", "414", "896", "--orientation", "portrait"]).perform(on: session)

        let center = NormalizedPoint(horizontal: 0.5, vertical: 0.5)
        #expect(detail == "Tapped pixel (414.0, 896.0)")
        #expect(transport.takeEvents().first == .touch(TouchContacts(primary: center), .start, at: .zero))
    }

    @Test("a step asked to read the orientation freshly reads the display instead of using the one at the start")
    func autoReadsTheDisplayWhenAskedToReadFreshly() async throws {
        let devicectl = RecordingDevicectl { _ in DevicectlFixtures.displayListDocument(currentOrientation: "rot270") }
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: devicectl.client)
        let tapStep = try step(["tap", "896", "66"])
        let fixedStep = try step(["tap", "414", "896", "--orientation", "portrait"])

        let detail = try await InputStepContext.$readsScreenOrientationFreshly.withValue(true) {
            try await tapStep.perform(on: session)
        }
        #expect(detail == "Tapped pixel (896.0, 66.0) in landscape-left")
        #expect(devicectl.commands.count == 1)

        _ = try await InputStepContext.$readsScreenOrientationFreshly.withValue(true) {
            try await fixedStep.perform(on: session)
        }
        #expect(devicectl.commands.count == 1)
        _ = transport.takeEvents()
    }

    @Test("every input command sends its input through the session it is given", arguments: [
        ["tap", "100", "100"],
        ["double-tap", "100", "100"],
        ["long-press", "100", "100", "--duration", "0.5"],
        ["swipe", "700", "900", "100", "900"],
        ["drag", "700", "600", "700", "1200", "--hold", "0.2", "--duration", "0.1"],
        ["touch", "300,900+528,900", "0.1", "380,900+448,900", "0"],
        ["pinch", "414", "896", "--scale", "2"],
        ["rotate", "414", "896", "--radians", "1"],
        ["button", "home"],
        ["type", "hello"],
        ["key", "return"],
        ["paste", "hello"],
    ])
    func everyInputCommandPerformsOnTheGivenSession(arguments: [String]) async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: Self.acceptingDevicectl)

        let detail = try await step(arguments).perform(on: session)

        let events = transport.takeEvents()
        #expect(!detail.isEmpty)
        #expect(events.count > 1)
        #expect(events.last == .barrier(at: clock.elapsed - InputSession.Configuration().settleDuration))
    }

    @Test("type and paste read standard input only with --stdin")
    func typeStepReadsStandardInputOnlyWithTheStdinFlag() throws {
        #expect(try step(["type", "hello"]).readsStandardInput == false)
        #expect(try step(["type", "--stdin"]).readsStandardInput == true)
        #expect(try step(["paste", "hello"]).readsStandardInput == false)
        #expect(try step(["paste", "--stdin"]).readsStandardInput == true)
        #expect(try step(["tap", "1", "2"]).readsStandardInput == false)
    }

    @Test("the new gestures describe what they did")
    func newGesturesDescribeTheirInput() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        let details = [
            try await step(["double-tap", "414", "896"]).perform(on: session),
            try await step(["drag", "414", "1500", "414", "400", "--hold", "0.6"]).perform(on: session),
            try await step(["touch", "300,900+528,900", "0.5", "380,900+448,900", "0.2"]).perform(on: session),
            try await step(["touch", "414,896", "0"]).perform(on: session),
        ]

        _ = transport.takeEvents()
        #expect(details == [
            "Double-tapped pixel (414.0, 896.0)",
            "Dragged from pixel (414.0, 1500.0) to pixel (414.0, 400.0) after holding for 0.6 seconds",
            "Touched with 2 fingers through 2 keyframes",
            "Touched with 1 finger through 1 keyframe",
        ])
    }

    @Test("a screenshot step writes the PNG to its path and sends no input")
    func screenshotStepWritesThePNG() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "device-use-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "screen.png").path(percentEncoded: false)
        let pngData = DevicectlClient.pngSignature + Data([1, 2, 3])
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: .capturingScreenshots(pngData))

        let detail = try await step(["screenshot", path]).perform(on: session)

        #expect(detail == "Saved the screenshot (828 × 1792 pixels) to \(path)")
        #expect(try Data(contentsOf: URL(filePath: path)) == pngData)
        #expect(transport.takeEvents().isEmpty)
    }

    @Test("launch and terminate describe what happened to the app")
    func applicationStepsDescribeTheApp() async throws {
        let bundleURL = "file:///private/var/containers/Bundle/Application/52E17A7A-B12D-4F40-84E5-047C723ADFD0/MyApp.app/"
        let devicectl = RecordingDevicectl { arguments in
            switch Array(arguments.prefix(3)) {
            case ["device", "process", "launch"]: DevicectlFixtures.launchedProcessDocument(processIdentifier: 1234)
            case ["device", "info", "apps"]: DevicectlFixtures.applicationListDocument([("com.example.MyApp", bundleURL)])
            case ["device", "info", "processes"]: DevicectlFixtures.processListDocument([(1234, bundleURL + "MyApp")])
            default: DevicectlFixtures.successDocument
            }
        }
        let notRunning = RecordingDevicectl { arguments in
            arguments.starts(with: ["device", "info", "apps"])
                ? DevicectlFixtures.applicationListDocument([("com.example.MyApp", bundleURL)])
                : DevicectlFixtures.processListDocument([])
        }
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: devicectl.client)
        let idleSession = InputSession.recording(transport: transport, clock: clock, devicectl: notRunning.client)

        #expect(try await step(["launch", "com.example.MyApp"]).perform(on: session) == "Launched com.example.MyApp (pid 1234)")
        #expect(try await step(["terminate", "com.example.MyApp"]).perform(on: session) == "Terminated com.example.MyApp")
        #expect(try await step(["terminate", "com.example.MyApp"]).perform(on: idleSession) == "com.example.MyApp was not running")
        #expect(transport.takeEvents().isEmpty)
    }

    @Test("uninstall removes the app and prints its bundle identifier, on its own and as a step")
    func uninstallPrintsTheBundleIdentifier() async throws {
        let bundleURL = "file:///private/var/containers/Bundle/Application/52E17A7A-B12D-4F40-84E5-047C723ADFD0/MyApp.app/"
        let devicectl = RecordingDevicectl { arguments in
            arguments.starts(with: ["device", "info", "apps"])
                ? DevicectlFixtures.applicationListDocument([("com.example.MyApp", bundleURL)])
                : DevicectlFixtures.successDocument
        }
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: devicectl.client)
        let recorded = RecordedStreams()

        #expect(try await step(["uninstall", "com.example.MyApp"]).perform(on: session) == "Uninstalled com.example.MyApp")
        try await runOnItsOwn(
            ["uninstall", "com.example.MyApp"], clock: clock, transport: transport, devicectl: devicectl.client, recorded: recorded)

        #expect(recorded.standardOutput == ["Uninstalled com.example.MyApp on Test iPhone."])
        #expect(devicectl.commands.filter { $0.starts(with: ["device", "uninstall", "app"]) }.count == 2)
        #expect(transport.takeEvents().isEmpty)
    }

    @Test("open-url opens the URL and prints it, sending no touches or keys")
    func openURLPrintsTheURL() async throws {
        let devicectl = RecordingDevicectl { _ in DevicectlFixtures.successDocument }
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recorded = RecordedStreams()

        try await runOnItsOwn(
            ["open-url", "https://www.apple.com/cn/"], clock: clock, transport: transport, devicectl: devicectl.client, recorded: recorded)

        #expect(recorded.standardOutput == ["Opened https://www.apple.com/cn/ on Test iPhone."])
        #expect(devicectl.commands.contains { $0.starts(with: ["device", "process", "openURL"]) && $0.last == "https://www.apple.com/cn/" })
        #expect(transport.takeEvents().isEmpty)
    }

    @Test("orientation prints the current orientation or sets a new one")
    func orientationStepReadsOrSets() async throws {
        let devicectl = RecordingDevicectl { arguments in
            DevicectlFixtures.orientationDocument(arguments.contains("set") ? arguments.last! : "faceUp")
        }
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: devicectl.client)

        #expect(try await step(["orientation"]).perform(on: session) == "The orientation is face up")
        #expect(try await step(["orientation", "landscape-left"]).perform(on: session) == "Set the orientation to landscape left")
        #expect(devicectl.commands.last?.last == "landscapeLeft")
        #expect(transport.takeEvents().isEmpty)
    }

    // MARK: - --screenshot

    /// A devicectl that captures `pngData` at `width` × `height` and records when, on `clock`, each capture
    /// was asked for.
    private final class TimedScreenshotDevicectl: Sendable {
        private let captureTimes = Mutex<[Duration]>([])
        private let clock: ImmediateClock
        private let capturing: DevicectlClient

        init(clock: ImmediateClock, pngData: Data = DevicectlClient.pngSignature, width: Int = 828, height: Int = 1792) {
            self.clock = clock
            capturing = DevicectlClient.capturingScreenshots(pngData, width: width, height: height)
        }

        /// The client to give an `InputSession`.
        var client: DevicectlClient {
            DevicectlClient { [self] arguments, standardInput in
                captureTimes.withLock { $0.append(clock.elapsed) }
                return try await capturing.runJSONCommand(arguments, standardInput)
            }
        }

        /// When each capture was asked for, on the clock the devicectl was made with.
        var times: [Duration] {
            captureTimes.withLock { $0 }
        }
    }

    /// Runs `arguments` as a command on its own on a recording session whose screenshots come from
    /// `devicectl`, with every wait on `clock`.
    private func runOnItsOwn(
        _ arguments: [String],
        clock: ImmediateClock,
        transport: RecordingInputTransport,
        devicectl: DevicectlClient,
        recorded: RecordedStreams
    ) async throws {
        let parsedStep = try step(arguments)
        try await performInput(parsedStep, to: recorded.streams, clock: clock) {
            InputSession.recording(transport: transport, clock: clock, devicectl: devicectl)
        }
    }

    private func decodedData(_ line: String) throws -> [String: Any] {
        let envelope = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        return try #require(envelope["data"] as? [String: Any])
    }

    @Test("--screenshot saves a PNG after the input and reports it after the action")
    func screenshotOptionSavesAPNGAfterTheInput() async throws {
        let folder = try TemporaryFolder()
        let pngData = DevicectlClient.pngSignature + Data([4, 5, 6])
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = TimedScreenshotDevicectl(clock: clock, pngData: pngData)
        let recorded = RecordedStreams()

        try await runOnItsOwn(
            ["tap", "414", "896", "--screenshot", folder.pngPath],
            clock: clock, transport: transport, devicectl: devicectl.client, recorded: recorded)

        let events = transport.takeEvents()
        let barrierTime = try #require(events.last.flatMap { event -> Duration? in
            if case .barrier(let time) = event { time } else { nil }
        })
        #expect(devicectl.times.count == 1)
        #expect(try #require(devicectl.times.first) > barrierTime)
        #expect(try Data(contentsOf: URL(filePath: folder.pngPath)) == pngData)
        #expect(recorded.standardOutput == [
            "Tapped pixel (414.0, 896.0) on Test iPhone. Saved the screenshot (828 × 1792 pixels) to \(folder.pngPath).",
        ])
        #expect(recorded.standardError.isEmpty)
    }

    @Test("the screenshot is taken --screenshot-delay seconds after the input returned, half a second by default", arguments: [
        ([String](), Duration.milliseconds(500)),
        (["--screenshot-delay", "2"], Duration.seconds(2)),
        (["--screenshot-delay", "0"], Duration.zero),
    ])
    func screenshotIsTakenAfterTheDelay(delayArguments: [String], expectedDelay: Duration) async throws {
        let folder = try TemporaryFolder()
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = TimedScreenshotDevicectl(clock: clock)
        let recorded = RecordedStreams()

        try await runOnItsOwn(
            ["tap", "414", "896", "--screenshot", folder.pngPath] + delayArguments,
            clock: clock, transport: transport, devicectl: devicectl.client, recorded: recorded)

        let events = transport.takeEvents()
        guard case .barrier(let barrierTime) = try #require(events.last) else {
            Issue.record("The tap did not end with a barrier: \(events)")
            return
        }
        let inputReturnedTime = barrierTime + InputSession.Configuration().settleDuration
        #expect(devicectl.times == [inputReturnedTime + expectedDelay])
    }

    @Test("with --json, the result has a screenshot object only when one was asked for")
    func jsonIncludesScreenshotOnlyWhenRequested() async throws {
        let folder = try TemporaryFolder()
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = TimedScreenshotDevicectl(clock: clock)
        let withScreenshot = RecordedStreams()
        let withoutScreenshot = RecordedStreams()

        try await runOnItsOwn(
            ["tap", "414", "896", "--json", "--screenshot", folder.pngPath],
            clock: clock, transport: transport, devicectl: devicectl.client, recorded: withScreenshot)
        try await runOnItsOwn(
            ["tap", "414", "896", "--json"],
            clock: clock, transport: transport, devicectl: devicectl.client, recorded: withoutScreenshot)

        let screenshotData = try decodedData(try #require(withScreenshot.standardOutput.first))
        #expect(screenshotData["detail"] as? String == "Tapped pixel (414.0, 896.0)")
        let screenshot = try #require(screenshotData["screenshot"] as? [String: Any])
        #expect(screenshot["path"] as? String == folder.pngPath)
        #expect(screenshot["pixelWidth"] as? Int == 828)
        #expect(screenshot["pixelHeight"] as? Int == 1792)
        #expect(Set(screenshot.keys) == ["path", "pixelWidth", "pixelHeight"])
        #expect(screenshotData["landscape"] as? Bool == false)

        let plainData = try decodedData(try #require(withoutScreenshot.standardOutput.first))
        #expect(plainData["screenshot"] == nil)
        #expect(plainData["landscape"] == nil)
        #expect(devicectl.times.count == 1)
        _ = transport.takeEvents()
    }

    @Test("a landscape screenshot after the input carries the same hint and landscape flag as screenshot")
    func screenshotAfterInputCarriesTheLandscapeHint() async throws {
        let folder = try TemporaryFolder()
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = TimedScreenshotDevicectl(clock: clock, width: 1792, height: 828)
        let humanReadable = RecordedStreams()
        let json = RecordedStreams()

        try await runOnItsOwn(
            ["tap", "414", "896", "--screenshot", folder.pngPath],
            clock: clock, transport: transport, devicectl: devicectl.client, recorded: humanReadable)
        try await runOnItsOwn(
            ["tap", "414", "896", "--screenshot", folder.pngPath, "--json"],
            clock: clock, transport: transport, devicectl: devicectl.client, recorded: json)

        #expect(humanReadable.standardOutput == [
            "Tapped pixel (414.0, 896.0) on Test iPhone. Saved the screenshot (1792 × 828 pixels) to \(folder.pngPath). "
                + "The screenshot is landscape: coordinates read off it are converted to portrait on their own; pass --orientation landscape-left or landscape-right only when the interface has turned since.",
        ])
        #expect(try decodedData(try #require(json.standardOutput.first))["landscape"] as? Bool == true)
        _ = transport.takeEvents()
    }

    @Test("screenshot writes the same file and prints the same result as before --screenshot existed")
    func screenshotCommandStillWritesTheSameFile() async throws {
        let folder = try TemporaryFolder()
        let pngData = DevicectlClient.pngSignature + Data([7, 8, 9])
        let commandPath = folder.path(of: "command.png")
        let optionPath = folder.path(of: "option.png")
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = TimedScreenshotDevicectl(clock: clock, pngData: pngData)
        let command = RecordedStreams()
        let commandJSON = RecordedStreams()
        let option = RecordedStreams()

        try await runOnItsOwn(
            ["screenshot", commandPath],
            clock: clock, transport: transport, devicectl: devicectl.client, recorded: command)
        try await runOnItsOwn(
            ["screenshot", commandPath, "--json"],
            clock: clock, transport: transport, devicectl: devicectl.client, recorded: commandJSON)
        try await runOnItsOwn(
            ["tap", "414", "896", "--screenshot", optionPath],
            clock: clock, transport: transport, devicectl: devicectl.client, recorded: option)

        #expect(command.standardOutput == ["Saved the screenshot (828 × 1792 pixels) to \(commandPath) on Test iPhone."])
        let commandData = try decodedData(try #require(commandJSON.standardOutput.first))
        #expect(commandData["screenshot"] == nil)
        #expect(commandData["landscape"] as? Bool == false)
        #expect(try Data(contentsOf: URL(filePath: commandPath)) == pngData)
        #expect(try Data(contentsOf: URL(filePath: optionPath)) == pngData)
        #expect(devicectl.times.count == 3)
        _ = transport.takeEvents()
    }

    /// A devicectl whose screenshots fail the way a failing devicectl does, recording every command it got.
    private static func failingScreenshots() -> RecordingDevicectl {
        RecordingDevicectl { _ in
            throw DeviceUseError(.devicectlFailed, "devicectl could not capture the screen.")
        }
    }

    @Test("when the screenshot after a delivered input fails, the error says the input was delivered")
    func failedScreenshotSaysTheInputWasDelivered() async throws {
        let folder = try TemporaryFolder()
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = Self.failingScreenshots()
        let recorded = RecordedStreams()

        let error = await #expect(throws: ExitCode.self) {
            try await runOnItsOwn(
                ["tap", "414", "896", "--screenshot", folder.pngPath],
                clock: clock, transport: transport, devicectl: devicectl.client, recorded: recorded)
        }

        #expect(error == .failure)
        #expect(transport.takeEvents().last.map { event in if case .barrier = event { true } else { false } } == true)
        #expect(devicectl.commands.count == 1)
        #expect(recorded.standardOutput.isEmpty)
        #expect(recorded.standardError == [
            "Error: Tapped pixel (414.0, 896.0), but the screenshot failed: devicectl could not capture the screen.",
        ])
        #expect(!FileManager.default.fileExists(atPath: folder.pngPath))
    }

    @Test("with --json, a failed screenshot after a delivered input carries inputDelivered and the screenshot's error code")
    func failedScreenshotJSONHasInputDelivered() async throws {
        let folder = try TemporaryFolder()
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = Self.failingScreenshots()
        let recorded = RecordedStreams()

        let error = await #expect(throws: ExitCode.self) {
            try await runOnItsOwn(
                ["tap", "414", "896", "--screenshot", folder.pngPath, "--json"],
                clock: clock, transport: transport, devicectl: devicectl.client, recorded: recorded)
        }

        _ = transport.takeEvents()
        #expect(error == .failure)
        #expect(recorded.standardError.isEmpty)
        #expect(recorded.standardOutput == [
            #"{"error":{"code":"devicectlFailed","inputDelivered":true,"message":"Tapped pixel (414.0, 896.0), but the screenshot failed: devicectl could not capture the screen."},"ok":false}"#,
        ])
    }

    @Test("an action that fails takes no screenshot and fails exactly as it does without --screenshot")
    func failedActionTakesNoScreenshot() async throws {
        let folder = try TemporaryFolder()
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = TimedScreenshotDevicectl(clock: clock)
        let withScreenshot = RecordedStreams()
        let withoutScreenshot = RecordedStreams()

        await #expect(throws: ExitCode.self) {
            try await runOnItsOwn(
                ["tap", "9000", "10", "--json", "--screenshot", folder.pngPath],
                clock: clock, transport: transport, devicectl: devicectl.client, recorded: withScreenshot)
        }
        await #expect(throws: ExitCode.self) {
            try await runOnItsOwn(
                ["tap", "9000", "10", "--json"],
                clock: clock, transport: transport, devicectl: devicectl.client, recorded: withoutScreenshot)
        }

        _ = transport.takeEvents()
        #expect(devicectl.times.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.pngPath))
        #expect(withScreenshot.standardOutput == withoutScreenshot.standardOutput)
        let line = try #require(withScreenshot.standardOutput.first)
        #expect(line.contains(#""code":"locationOutOfBounds""#))
        #expect(!line.contains("inputDelivered"))
    }

    @Test("a step reports its subcommand's name as its action")
    func actionNameMatchesTheSubcommandName() {
        let actionNames = [
            TapCommand.actionName, DoubleTapCommand.actionName, LongPressCommand.actionName, SwipeCommand.actionName,
            DragCommand.actionName, PinchCommand.actionName, RotateCommand.actionName, TouchCommand.actionName,
            ButtonCommand.actionName, TypeCommand.actionName, KeyCommand.actionName, PasteCommand.actionName,
            OpenURLCommand.actionName, UninstallCommand.actionName,
        ]
        #expect(actionNames == [
            "tap", "double-tap", "long-press", "swipe", "drag", "pinch", "rotate", "touch", "button", "type", "key", "paste",
            "open-url", "uninstall",
        ])
    }
}
