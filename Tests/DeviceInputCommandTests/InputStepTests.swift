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
        ["long-press", "100", "100", "--duration", "0.5"],
        ["swipe", "700", "900", "100", "900"],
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

    @Test("a step reports its subcommand's name as its action")
    func actionNameMatchesTheSubcommandName() {
        let actionNames = [
            TapCommand.actionName, LongPressCommand.actionName, SwipeCommand.actionName, PinchCommand.actionName,
            RotateCommand.actionName, ButtonCommand.actionName, TypeCommand.actionName, KeyCommand.actionName,
            PasteCommand.actionName,
        ]
        #expect(actionNames == ["tap", "long-press", "swipe", "pinch", "rotate", "button", "type", "key", "paste"])
    }
}
