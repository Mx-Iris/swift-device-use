import Synchronization
import Testing
import DeviceUse
import TestingSupport
@testable import DeviceUseCommand

@Suite("Script runner")
struct ScriptRunnerTests {
    private let center = NormalizedPoint(horizontal: 0.5, vertical: 0.5)

    /// Runs `script` on a recording session and returns what the runner reported along the way.
    ///
    /// Steps that read coordinates with `--orientation auto` read the display from `devicectl`, which by
    /// default reports a portrait interface.
    private func run(
        _ script: String,
        transport: RecordingInputTransport,
        clock: ImmediateClock,
        devicectl: DevicectlClient = .reportingDisplay()
    ) async throws(ScriptFailure) -> (results: [StepResult], reported: [StepResult]) {
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: devicectl)
        var reported: [StepResult] = []
        let runner = ScriptRunner(session: session, clock: clock, stepFinished: { reported.append($0) })
        let parsedScript: InputScript
        do {
            parsedScript = try InputScript(parsing: script)
        } catch {
            Issue.record("The test script does not parse: \(error)")
            return ([], [])
        }
        let results = try await runner.run(parsedScript)
        return (results, reported)
    }

    private func failure(
        of script: String,
        transport: RecordingInputTransport,
        clock: ImmediateClock
    ) async -> ScriptFailure? {
        do {
            _ = try await run(script, transport: transport, clock: clock)
            return nil
        } catch {
            return error
        }
    }

    @Test("steps run in order on one session, and each is reported as it finishes")
    func stepsRunInOrderOnOneSession() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)

        let (results, reported) = try await run("tap 414 896\n\nkey return\nbutton home", transport: transport, clock: clock)

        #expect(results == [
            StepResult(line: 1, action: "tap", detail: "Tapped pixel (414.0, 896.0)"),
            StepResult(line: 3, action: "key", detail: "Pressed key return"),
            StepResult(line: 4, action: "button", detail: "Pressed home"),
        ])
        #expect(reported == results)
        let events = transport.takeEvents()
        let touches = events.prefix { if case .touch = $0 { true } else { false } }
        #expect(touches.count == 2)
        #expect(events.filter { if case .barrier = $0 { true } else { false } }.count == 3)
        #expect(events.contains { if case .key(usage: 0x28, isDown: true, _) = $0 { true } else { false } })
        #expect(events.contains { if case .button(consumerUsage: 0x40, isDown: true, _) = $0 { true } else { false } })
    }

    @Test("wait sleeps on the clock and sends no input")
    func waitSleepsOnTheClockWithoutSendingInput() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)

        let (results, _) = try await run("wait 1.5", transport: transport, clock: clock)

        #expect(results == [StepResult(line: 1, action: "wait", detail: "Waited 1.5 seconds")])
        #expect(transport.takeEvents().isEmpty)
        #expect(clock.elapsed == .milliseconds(1500))
    }

    @Test("the first failing step stops the run; later steps are not sent")
    func theFirstFailingStepStopsTheRun() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)

        let failure = await failure(of: "tap 414 896\ntap 9000 10\nkey return", transport: transport, clock: clock)

        #expect(failure != nil)
        let events = transport.takeEvents()
        #expect(events == [
            .touch(TouchContacts(primary: center), .start, at: .zero),
            .touch(TouchContacts(primary: center), .end, at: .milliseconds(80)),
            .barrier(at: .milliseconds(80)),
        ])
    }

    @Test("a failure names the failing line, its error and the steps that ran before it")
    func failureReportsTheLineAndTheCompletedSteps() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)

        let failure = try #require(await failure(of: "# comment\ntap 414 896\ntap 9000 10\nkey return", transport: transport, clock: clock))

        _ = transport.takeEvents()
        #expect(failure.lineNumber == 3)
        #expect((failure.underlyingError as? DeviceUseError)?.code == .locationOutOfBounds)
        #expect(failure.completedSteps == [StepResult(line: 2, action: "tap", detail: "Tapped pixel (414.0, 896.0)")])
    }

    @Test("a touch that fails mid-gesture still lifts the finger before the run stops")
    func aFailedTouchStillLiftsTheFinger() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock, failingTouchPhase: .move)

        let failure = try #require(await failure(of: "swipe 414 1500 414 600", transport: transport, clock: clock))

        let start = TouchContacts(primary: NormalizedPoint(horizontal: 0.5, vertical: 1500.0 / 1792.0))
        #expect(failure.lineNumber == 1)
        #expect(failure.completedSteps.isEmpty)
        let events = transport.takeEvents()
        #expect(events.count == 3)
        #expect(events.first == .touch(start, .start, at: .zero))
        guard events.count == 3, case .touch(let liftedContacts, .end, _) = events[1], case .barrier = events[2] else {
            Issue.record("Expected the finger to be lifted and a barrier, got \(events)")
            return
        }
        #expect(liftedContacts == start)
    }

    // MARK: - Reading the orientation

    @Test("every step that reads coordinates with --orientation auto reads the interface's orientation before it acts")
    func scriptReadsTheOrientationBeforeEachAutoCoordinateStep() async throws {
        let devicectl = RecordingDevicectl { _ in DevicectlFixtures.displayListDocument(currentOrientation: "rot0") }
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)

        _ = try await run("tap 414 896\nkey return\nwait 1\nswipe 414 1500 414 600", transport: transport, clock: clock, devicectl: devicectl.client)

        // The key and the wait read nothing; each of the two coordinate steps reads the display once.
        let displaysCommand = DevicectlClient.displaysCommand + ["--device", DeviceDescription.fixture().coreDeviceIdentifier.uuidString]
        #expect(devicectl.commands == [displaysCommand, displaysCommand])
        _ = transport.takeEvents()
    }

    @Test("a step that names its orientation reads nothing from the device")
    func scriptStepWithAFixedOrientationReadsNothing() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)

        // The unimplemented devicectl fails the step if it reads the display.
        let (results, _) = try await run(
            "tap 414 896 --orientation portrait\ntap 896 66 --orientation landscape-left",
            transport: transport,
            clock: clock,
            devicectl: .unimplemented)

        #expect(results.map(\.detail) == ["Tapped pixel (414.0, 896.0)", "Tapped pixel (896.0, 66.0) in landscape-left"])
        _ = transport.takeEvents()
    }

    @Test("a screenshot step reads no orientation: its result has nowhere to put it")
    func scriptScreenshotStepReadsNoOrientation() async throws {
        let folder = try TemporaryFolder()
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        // A display angle that is not a quarter turn would fail the step if it read the orientation.
        let devicectl = RecordingDevicectl.turningInterface(screenshotSizes: [(width: 1792, height: 828)], currentOrientations: ["rot45"])

        let (results, _) = try await run("screenshot \(folder.pngPath)", transport: transport, clock: clock, devicectl: devicectl.client)

        #expect(results.map(\.action) == ["screenshot"])
        #expect(devicectl.commandCount(startingWith: ["device", "capture", "screenshot"]) == 1)
        #expect(devicectl.commandCount(startingWith: DevicectlClient.displaysCommand) == 0)
        #expect(transport.takeEvents().isEmpty)
    }

    @Test("a script follows the interface when it turns between two steps")
    func scriptFollowsARotationBetweenSteps() async throws {
        let reportedRotations = Mutex(["rot0", "rot270"])
        let devicectl = RecordingDevicectl { _ in
            let rotation = reportedRotations.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }
            return DevicectlFixtures.displayListDocument(currentOrientation: rotation)
        }
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)

        let (results, _) = try await run("tap 414 896\ntap 896 66", transport: transport, clock: clock, devicectl: devicectl.client)

        #expect(results.map(\.detail) == ["Tapped pixel (414.0, 896.0)", "Tapped pixel (896.0, 66.0) in landscape-left"])
        // Landscape-left pixel (896, 66) is portrait pixel (828 − 66, 896) = (762, 896).
        let landscapePoint = NormalizedPoint(horizontal: 762.0 / 828, vertical: 896.0 / 1792)
        let touchStarts = transport.takeEvents().compactMap { event -> TouchContacts? in
            if case .touch(let contacts, .start, _) = event { contacts } else { nil }
        }
        #expect(touchStarts == [TouchContacts(primary: center), TouchContacts(primary: landscapePoint)])
    }
}
