import ArgumentParser
import Foundation
import Testing
import DeviceInput
import TestingSupport
@testable import DeviceInputCommand

@Suite("Input steps")
struct InputStepTests {
    private func step(_ arguments: [String]) throws -> any InputStep {
        try #require(try DeviceInputCommandLine.parseAsRoot(arguments) as? any InputStep)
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
        let folder = FileManager.default.temporaryDirectory.appending(path: "device-input-\(UUID().uuidString)")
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

    @Test("a step reports its subcommand's name as its action")
    func actionNameMatchesTheSubcommandName() {
        let actionNames = [
            TapCommand.actionName, DoubleTapCommand.actionName, LongPressCommand.actionName, SwipeCommand.actionName,
            DragCommand.actionName, PinchCommand.actionName, RotateCommand.actionName, TouchCommand.actionName,
            ButtonCommand.actionName, TypeCommand.actionName, KeyCommand.actionName, PasteCommand.actionName,
        ]
        #expect(actionNames == [
            "tap", "double-tap", "long-press", "swipe", "drag", "pinch", "rotate", "touch", "button", "type", "key", "paste",
        ])
    }
}
