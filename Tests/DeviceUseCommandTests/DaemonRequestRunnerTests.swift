import DeviceUse
import Foundation
import Synchronization
import Testing
import TestingSupport
@testable import DeviceUseCommand

/// A session pool whose devices are fakes: every session records its input on a transport of its own and
/// answers devicectl through `devicectl`. It counts how often a device is looked up and a session started.
final class RecordingSessionPool: Sendable {
    let devicectl: RecordingDevicectl
    private let clock = ImmediateClock()
    private let transports = Mutex<[RecordingInputTransport]>([])
    private let failingTouchPhaseOfFirstSession: TouchPhase?
    private let lookups = Mutex<[String?]>([])
    private let startedDevices = Mutex<[String]>([])
    private let inputServiceCheck: InputServiceCheck?
    private let sessionClock: (any Clock<Duration>)?

    /// - Parameters:
    ///   - inputServiceCheck: How the pool checks the device's remote HID service; `nil` never checks.
    ///   - sessionClock: The clock sessions time their input with; an immediate clock unless given.
    init(
        devicectl: RecordingDevicectl = RecordingSessionPool.displayOnlyDevicectl(),
        failingTouchPhaseOfFirstSession: TouchPhase? = nil,
        inputServiceCheck: InputServiceCheck? = nil,
        sessionClock: (any Clock<Duration>)? = nil
    ) {
        self.devicectl = devicectl
        self.failingTouchPhaseOfFirstSession = failingTouchPhaseOfFirstSession
        self.inputServiceCheck = inputServiceCheck
        self.sessionClock = sessionClock
    }

    /// A devicectl that only answers `device info displays`, for a portrait iPhone 11.
    static func displayOnlyDevicectl() -> RecordingDevicectl {
        RecordingDevicectl { arguments in
            guard arguments.starts(with: DevicectlClient.displaysCommand) else {
                throw DeviceUseError(.devicectlFailed, "The test did not expect devicectl \(arguments.joined(separator: " ")).")
            }
            return DevicectlFixtures.displayListDocument(currentOrientation: "rot0")
        }
    }

    /// The `--device` arguments looked up, in order.
    var deviceLookups: [String?] {
        lookups.withLock { $0 }
    }

    /// The names of the devices a session was started with, in order.
    var sessionStarts: [String] {
        startedDevices.withLock { $0 }
    }

    /// Returns once a session has sent something to its device, so a test cancels a command that runs.
    func waitUntilSomethingIsSent() async throws {
        let deadline = ContinuousClock.now + RunningDaemonServer.patience
        while transports.withLock({ transports in transports.allSatisfy { $0.pendingEventCount == 0 } }) {
            guard ContinuousClock.now < deadline else {
                throw DaemonError("Nothing was sent within \(RunningDaemonServer.patience).")
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Every event the sessions recorded, taken so the transports end empty.
    func takeEvents() -> [RecordingInputTransport.Event] {
        transports.withLock { transports in transports.flatMap { $0.takeEvents() } }
    }

    func pool() -> DeviceSessionPool {
        DeviceSessionPool(
            resolveDevice: { [self] deviceArgument in
                lookups.withLock { $0.append(deviceArgument) }
                return DeviceDescription.fixture(name: deviceArgument ?? "Test iPhone")
                    .withIdentifier(named: deviceArgument ?? "Test iPhone")
            },
            startSession: { [self] device, configuration in
                let isFirst = startedDevices.withLock { started in
                    started.append(device.name)
                    return started.count == 1
                }
                let transport = RecordingInputTransport(
                    clock: clock, failingTouchPhase: isFirst ? failingTouchPhaseOfFirstSession : nil)
                transports.withLock { $0.append(transport) }
                return InputSession(
                    device: device,
                    screen: .iPhone11,
                    transport: transport,
                    devicectl: devicectl.client,
                    textRecognizer: RecordingTextRecognizer(lines: []),
                    configuration: configuration,
                    clock: sessionClock ?? clock)
            },
            inputServiceCheck: inputServiceCheck)
    }
}

/// Answers the pool's checks of the remote HID service with process identifiers in turn (the last one
/// repeats; `nil` throws), and counts the checks.
final class ScriptedInputService: Sendable {
    /// What one check reads.
    enum Reading: Sendable {
        case running(Int32)
        case notRunning
        case fails
    }

    private let remaining: Mutex<[Reading]>
    private let checks = Mutex(0)

    init(readings: [Reading]) {
        remaining = Mutex(readings)
    }

    /// `nil` stands for a reading that fails.
    convenience init(processIdentifiers: [Int32?]) {
        self.init(readings: processIdentifiers.map { identifier in identifier.map(Reading.running) ?? .fails })
    }

    var checkCount: Int {
        checks.withLock { $0 }
    }

    func check(recheckInterval: Duration) -> InputServiceCheck {
        InputServiceCheck(
            processIdentifier: { [self] _ in
                checks.withLock { $0 += 1 }
                let next = remaining.withLock { values in values.count > 1 ? values.removeFirst() : values[0] }
                switch next {
                case .running(let processIdentifier):
                    return processIdentifier
                case .notRunning:
                    return nil
                case .fails:
                    throw DeviceUseError(.devicectlFailed, "devicectl exited with status 1.")
                }
            },
            recheckInterval: recheckInterval)
    }
}

extension DeviceDescription {
    /// The fixture with a CoreDevice identifier of its own for each name, so two names are two devices.
    func withIdentifier(named name: String) -> DeviceDescription {
        var description = self
        let digest = Array(name.utf8).reduce(into: [UInt8](repeating: 0, count: 16)) { bytes, byte in
            bytes[Int(byte) % 16] &+= byte
        }
        description.coreDeviceIdentifier = UUID(uuid: (
            digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
            digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]))
        return description
    }
}

extension DaemonRequestRunner {
    /// Runs `arguments` as a client in `workingDirectory` would ask, and returns the exit status and every
    /// event the run emitted.
    func runCollecting(
        _ arguments: [String],
        workingDirectory: String = "/tmp",
        standardInput: Data? = nil
    ) async -> (result: DaemonRunResult, events: [DaemonEvent]) {
        let events = Mutex<[DaemonEvent]>([])
        let result = await run(
            DaemonRunRequest(arguments: arguments, workingDirectory: workingDirectory, standardInput: standardInput, clientDigest: ""),
            emit: { event in events.withLock { $0.append(event) } })
        return (result, events.withLock { $0 })
    }
}

@Suite("Background process runs commands")
struct DaemonRequestRunnerTests {
    @Test("relative paths are resolved against the client's working directory, not the background process's")
    func relativePathsResolveAgainstTheRequestsWorkingDirectory() async throws {
        let folder = try TemporaryFolder()
        try FileManager.default.createDirectory(at: folder.url.appending(path: "pictures"), withIntermediateDirectories: true)
        let recorder = RecordingSessionPool(devicectl: RecordingDevicectl.capturingScreenshots([
            Screenshot(pngRepresentation: DevicectlClient.pngSignature, pixelWidth: 828, pixelHeight: 1792),
        ]))
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())

        let run = await runner.runCollecting(["screenshot", "pictures/shot.png"], workingDirectory: folder.url.path(percentEncoded: false))

        #expect(run.result == .finished(exitCode: 0))
        #expect(FileManager.default.fileExists(atPath: folder.path(of: "pictures/shot.png")))
        #expect(run.events.count == 1)
        guard case .output(.standardOutput, let line) = try #require(run.events.first) else {
            Issue.record("Expected one output line, got \(run.events)")
            return
        }
        #expect(line.contains("pictures/shot.png"))
        _ = recorder.takeEvents()
    }

    @Test("standard input comes from the request, never from the background process's own")
    func standardInputComesFromTheRequest() async throws {
        let written = Mutex<[String]>([])
        let devicectl = DevicectlClient { arguments, standardInput in
            if arguments.starts(with: ["device", "pasteboard", "copy"]) {
                written.withLock { $0.append(String(decoding: standardInput ?? Data(), as: UTF8.self)) }
            }
            return DevicectlFixtures.successDocument
        }
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let pool = DeviceSessionPool(
            resolveDevice: { _ in .fixture() },
            startSession: { device, configuration in
                InputSession(
                    device: device, screen: .iPhone11, transport: transport, devicectl: devicectl,
                    configuration: configuration, clock: clock)
            })
        let runner = DaemonRequestRunner(sessionPool: pool)

        let run = await runner.runCollecting(["paste", "--stdin"], standardInput: Data("你好".utf8))

        #expect(run.result == .finished(exitCode: 0))
        #expect(written.withLock { $0 } == ["你好"])
        #expect(run.events == [.output(stream: .standardOutput, line: "Pasted 2 characters on Test iPhone.")])
        _ = transport.takeEvents()
    }

    @Test("output lines come in order, a failure goes to standard error, and the exit status is the command's")
    func outputLinesArriveInOrderAndTheExitCodeLast() async throws {
        let recorder = RecordingSessionPool()
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())

        let tap = await runner.runCollecting(["tap", "1", "2"])
        let offScreen = await runner.runCollecting(["tap", "9999", "9999"])
        let usageError = await runner.runCollecting(["tap"])

        #expect(tap.result == .finished(exitCode: 0))
        #expect(tap.events == [.output(stream: .standardOutput, line: "Tapped pixel (1.0, 2.0) on Test iPhone.")])
        #expect(offScreen.result == .finished(exitCode: 1))
        #expect(offScreen.events.count == 1)
        if case .output(.standardError, let line) = offScreen.events.first {
            #expect(line.hasPrefix("Error: "))
        } else {
            Issue.record("Expected one line on standard error, got \(offScreen.events)")
        }
        #expect(usageError.result == .finished(exitCode: 64))
        #expect(usageError.events.allSatisfy { event in
            if case .output(.standardError, _) = event { true } else { false }
        })
        _ = recorder.takeEvents()
    }

    @Test("run reports each step as it finishes, then the summary")
    func runReportsEachStepAsItFinishes() async throws {
        let recorder = RecordingSessionPool()
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())

        let run = await runner.runCollecting(["run"], standardInput: Data("tap 1 2\nkey return\n".utf8))

        #expect(run.result == .finished(exitCode: 0))
        #expect(run.events == [
            .output(stream: .standardOutput, line: "line 1: Tapped pixel (1.0, 2.0)"),
            .output(stream: .standardOutput, line: "line 2: Pressed key return"),
            .output(stream: .standardOutput, line: "Ran 2 steps on Test iPhone."),
        ])
        _ = recorder.takeEvents()
    }

    @Test("a session is kept between requests and every command reads the interface's orientation afresh")
    func aCachedSessionReadsTheOrientationFresh() async throws {
        let recorder = RecordingSessionPool()
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())

        _ = await runner.runCollecting(["tap", "1", "2", "--device", "Lab iPhone"])
        _ = await runner.runCollecting(["tap", "3", "4", "--device", "Lab iPhone"])
        _ = await runner.runCollecting(["tap", "5", "6"])
        _ = await runner.runCollecting(["tap", "7", "8"])

        #expect(recorder.sessionStarts == ["Lab iPhone", "Test iPhone"])
        // A named device is looked up once; the automatic choice every time, since what is connected changes.
        #expect(recorder.deviceLookups == ["Lab iPhone", nil, nil])
        #expect(recorder.devicectl.commandCount(startingWith: DevicectlClient.displaysCommand) == 4)
        _ = recorder.takeEvents()
    }

    @Test("a command that loses the connection is answered and asks for a restart; later requests for that device are declined")
    func aLostConnectionAsksForARestartAfterAnswering() async throws {
        let recorder = RecordingSessionPool(failingTouchPhaseOfFirstSession: .start)
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())

        let failed = await runner.runCollecting(["tap", "1", "2", "--device", "Lab iPhone"])
        let next = await runner.runCollecting(["tap", "1", "2", "--device", "Lab iPhone"])
        let otherDevice = await runner.runCollecting(["tap", "1", "2", "--device", "Lab iPad"])

        #expect(failed.result == .finishedNeedingRestart(exitCode: 1))
        guard case .declinedNeedingRestart(let reason) = next.result else {
            Issue.record("Expected the next request to be declined, got \(next.result)")
            return
        }
        #expect(reason.contains("Lab iPhone"))
        #expect(next.events.isEmpty)
        #expect(otherDevice.result == .finished(exitCode: 0))
        // CoreDevice would hand a new session in this process the same dead connection, so none is started.
        #expect(recorder.sessionStarts == ["Lab iPhone", "Lab iPad"])
        _ = recorder.takeEvents()
    }

    @Test("a command cancelled while it runs, as daemon stop does, reports resultUnknown")
    func aCommandCancelledWhileItRunsReportsResultUnknown() async throws {
        let recorder = RecordingSessionPool(sessionClock: ContinuousClock())
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())
        let running = Task {
            await runner.runCollecting(["long-press", "1", "2", "--duration", "5", "--json"])
        }
        try await recorder.waitUntilSomethingIsSent()

        running.cancel()
        let run = await running.value

        #expect(run.result == .finished(exitCode: 1))
        let output = run.events.compactMap { event -> String? in
            if case .output(_, let line) = event { line } else { nil }
        }.joined()
        #expect(output.contains(#""code":"resultUnknown""#))
        _ = recorder.takeEvents()
    }

    @Test("a screenshot reads the orientation only for --json, and a failed reading does not fail it")
    func aScreenshotReadsTheOrientationOnlyForJSON() async throws {
        let screenshot = Screenshot(pngRepresentation: DevicectlClient.pngSignature, pixelWidth: 828, pixelHeight: 1792)
        let devicectl = RecordingDevicectl { arguments in
            if arguments.starts(with: DevicectlClient.displaysCommand) {
                throw DeviceUseError(.devicectlFailed, "The tunnel connection failed.")
            }
            guard let destinationIndex = arguments.firstIndex(of: "--destination") else {
                throw DeviceUseError(.devicectlFailed, "The test did not expect devicectl \(arguments.joined(separator: " ")).")
            }
            try screenshot.pngRepresentation.write(to: URL(filePath: arguments[destinationIndex + 1]))
            let result: [String: Any] = ["width": screenshot.pixelWidth, "height": screenshot.pixelHeight, "imageFormat": "png"]
            return try JSONSerialization.data(withJSONObject: ["info": ["outcome": "success"], "result": result])
        }
        let recorder = RecordingSessionPool(devicectl: devicectl)
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())
        let folder = try TemporaryFolder()

        let plain = await runner.runCollecting(["screenshot", folder.pngPath])
        let json = await runner.runCollecting(["screenshot", folder.pngPath, "--json"])

        #expect(plain.result == .finished(exitCode: 0))
        #expect(json.result == .finished(exitCode: 0))
        #expect(devicectl.commandCount(startingWith: DevicectlClient.displaysCommand) == 1)
        _ = recorder.takeEvents()
    }

    @Test("an ordinary failure, such as a point off the screen, keeps the session")
    func anOrdinaryFailureKeepsTheSession() async throws {
        let recorder = RecordingSessionPool()
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())

        let offScreen = await runner.runCollecting(["tap", "9999", "9999", "--device", "Lab iPhone"])
        let next = await runner.runCollecting(["tap", "1", "2", "--device", "Lab iPhone"])

        #expect(offScreen.result == .finished(exitCode: 1))
        #expect(next.result == .finished(exitCode: 0))
        #expect(recorder.sessionStarts == ["Lab iPhone"])
        _ = recorder.takeEvents()
    }
}

/// Lines appended from several tasks, in the order they came.
final class EventLog: Sendable {
    private let entries = Mutex<[String]>([])

    func append(_ entry: String) {
        entries.withLock { $0.append(entry) }
    }

    var all: [String] {
        entries.withLock { $0 }
    }
}

@Suite("Background process session queue")
struct DeviceSessionPoolTests {
    /// Runs a request for `device` that holds its session for a moment and logs when it starts and ends.
    private func holdSession(
        of device: String,
        in pool: DeviceSessionPool,
        log: EventLog,
        holding: Duration,
        configuration: InputSession.Configuration = .init()
    ) async throws {
        _ = try await pool.withSession(device: device, configuration: configuration, sendsInput: true, failureRecorder: CommandFailureRecorder()) { startSession in
            _ = try await startSession()
            log.append("start \(device)")
            try await Task.sleep(for: holding)
            log.append("end \(device)")
            return true
        }
    }

    @Test("two requests for one device run one after the other")
    func twoRequestsForOneDeviceRunOneAfterTheOther() async throws {
        let recorder = RecordingSessionPool()
        let pool = recorder.pool()
        let log = EventLog()

        async let first: Void = holdSession(of: "Lab iPhone", in: pool, log: log, holding: .milliseconds(100))
        try await Task.sleep(for: .milliseconds(20))
        async let second: Void = holdSession(of: "Lab iPhone", in: pool, log: log, holding: .milliseconds(10))
        _ = try await (first, second)

        #expect(log.all == ["start Lab iPhone", "end Lab iPhone", "start Lab iPhone", "end Lab iPhone"])
        #expect(recorder.sessionStarts == ["Lab iPhone"])
    }

    @Test("requests with different settings for one device still run one after the other")
    func requestsWithDifferentSettingsForOneDeviceRunOneAfterTheOther() async throws {
        let recorder = RecordingSessionPool()
        let pool = recorder.pool()
        var slower = InputSession.Configuration()
        slower.settleDuration = .milliseconds(300)
        let (gate, gateOpener) = AsyncStream.makeStream(of: Void.self)
        let (firstStarted, firstStartedSignal) = AsyncStream.makeStream(of: Void.self)
        let (secondStarted, secondStartedSignal) = AsyncStream.makeStream(of: Void.self)
        let first = Task {
            try await pool.withSession(
                device: "Lab iPhone", configuration: .init(), sendsInput: true, failureRecorder: CommandFailureRecorder()
            ) { startSession in
                _ = try await startSession()
                firstStartedSignal.yield()
                for await _ in gate {}
                return true
            }
        }
        for await _ in firstStarted {
            break
        }
        let second = Task {
            try await pool.withSession(
                device: "Lab iPhone", configuration: slower, sendsInput: true, failureRecorder: CommandFailureRecorder()
            ) { startSession in
                _ = try await startSession()
                secondStartedSignal.yield()
                return true
            }
        }

        // While the first request holds the device, the second must not start, however long it is given.
        let secondStartedEarly = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in secondStarted {
                    return true
                }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return false
            }
            let answer = await group.next() ?? false
            group.cancelAll()
            return answer
        }
        gateOpener.finish()
        _ = try await (first.value, second.value)

        #expect(!secondStartedEarly)
    }

    @Test("a request cancelled while it waits for the device sends nothing and says it did not run")
    func aRequestCancelledWhileWaitingSendsNothing() async throws {
        let recorder = RecordingSessionPool()
        let pool = recorder.pool()
        let (gate, gateOpener) = AsyncStream.makeStream(of: Void.self)
        let (firstStarted, firstStartedSignal) = AsyncStream.makeStream(of: Void.self)
        let first = Task {
            try await pool.withSession(
                device: "Lab iPhone", configuration: .init(), sendsInput: true, failureRecorder: CommandFailureRecorder()
            ) { startSession in
                _ = try await startSession()
                firstStartedSignal.yield()
                for await _ in gate {}
                return true
            }
        }
        for await _ in firstStarted {
            break
        }
        let second = Task {
            try await pool.withSession(
                device: "Lab iPhone", configuration: .init(), sendsInput: true, failureRecorder: CommandFailureRecorder()
            ) { startSession in
                try await startSession().tap(at: .pixels(x: 1, y: 2))
                return true
            }
        }
        try await Task.sleep(for: .milliseconds(50))

        second.cancel()
        gateOpener.finish()
        _ = try await first.value
        let outcome = try await second.value

        guard case .cancelledBeforeRunning = outcome else {
            Issue.record("Expected the cancelled request not to run, got \(outcome)")
            return
        }
        #expect(recorder.takeEvents().isEmpty)
    }

    @Test("requests for two devices run at the same time")
    func requestsForTwoDevicesRunTogether() async throws {
        let recorder = RecordingSessionPool()
        let pool = recorder.pool()
        let (iPadStarted, iPadStartedContinuation) = AsyncStream.makeStream(of: Void.self)

        // The iPhone request holds its session until the iPad request has started, which can only happen
        // if the two devices do not wait for each other; a timeout means they did.
        async let iPhoneOutcome = pool.withSession(
            device: "Lab iPhone", configuration: .init(), sendsInput: true, failureRecorder: CommandFailureRecorder()
        ) { startSession in
            _ = try await startSession()
            return await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    for await _ in iPadStarted {
                        return true
                    }
                    return false
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(2))
                    return false
                }
                let sawTheIPad = await group.next() ?? false
                group.cancelAll()
                return sawTheIPad
            }
        }
        async let iPadOutcome = pool.withSession(
            device: "Lab iPad", configuration: .init(), sendsInput: true, failureRecorder: CommandFailureRecorder()
        ) { startSession in
            _ = try await startSession()
            iPadStartedContinuation.yield()
            return true
        }
        let (iPhone, _) = try await (iPhoneOutcome, iPadOutcome)

        guard case .ran(let sawTheIPad, _) = iPhone else {
            Issue.record("The iPhone request did not run: \(iPhone)")
            return
        }
        #expect(sawTheIPad)
        #expect(await pool.deviceNames() == ["Lab iPad", "Lab iPhone"])
    }
}

@Suite("Background process notices a restarted input service")
struct InputServiceCheckTests {
    @Test("a request after the remote HID service restarted is declined before any input, and so are the ones after it")
    func aChangedInputServiceProcessDeclinesTheRequestBeforeAnyInput() async throws {
        let inputService = ScriptedInputService(processIdentifiers: [647, 647, 900])
        let recorder = RecordingSessionPool(inputServiceCheck: inputService.check(recheckInterval: .zero))
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())

        let first = await runner.runCollecting(["tap", "1", "2"])
        let second = await runner.runCollecting(["tap", "1", "2"])
        let third = await runner.runCollecting(["tap", "1", "2"])
        let fourth = await runner.runCollecting(["tap", "1", "2"])

        #expect(first.result == .finished(exitCode: 0))
        #expect(second.result == .finished(exitCode: 0))
        guard case .declinedNeedingRestart(let reason) = third.result else {
            Issue.record("Expected the third request to be declined, got \(third.result)")
            return
        }
        #expect(reason.contains("647 → 900"))
        #expect(third.events.isEmpty)
        #expect(fourth.result == third.result)
        // 647 when the session started and before the second tap, 900 before the third; the fourth is
        // declined without reading it again, and no new session is started in this process.
        #expect(inputService.checkCount == 3)
        #expect(recorder.sessionStarts == ["Test iPhone"])
        #expect(recorder.takeEvents().filter { event in if case .touch = event { true } else { false } }.count == 4)
    }

    @Test("the input service is checked at most once per recheck interval")
    func theInputServiceIsRecheckedAtMostEveryThirtySeconds() async throws {
        let inputService = ScriptedInputService(processIdentifiers: [647])
        let recorder = RecordingSessionPool(inputServiceCheck: inputService.check(recheckInterval: .seconds(30)))
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())

        for _ in 0..<3 {
            _ = await runner.runCollecting(["tap", "1", "2"])
        }

        // Read once when the session started; the next two taps come within 30 seconds.
        #expect(inputService.checkCount == 1)
        #expect(recorder.sessionStarts == ["Test iPhone"])
        _ = recorder.takeEvents()
    }

    @Test("a session started with other settings after the input service restarted is still caught")
    func aSessionWithOtherSettingsAfterARestartIsCaught() async throws {
        let inputService = ScriptedInputService(processIdentifiers: [647, 900])
        let recorder = RecordingSessionPool(inputServiceCheck: inputService.check(recheckInterval: .zero))
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())

        let first = await runner.runCollecting(["tap", "1", "2"])
        let second = await runner.runCollecting(["tap", "1", "2", "--settle-duration", "0.2"])

        #expect(first.result == .finished(exitCode: 0))
        guard case .declinedNeedingRestart(let reason) = second.result else {
            Issue.record("Expected the request to be declined, got \(second.result)")
            return
        }
        #expect(reason.contains("647 → 900"))
        _ = recorder.takeEvents()
    }

    @Test(
        "when dtuhidd is not running as the session starts, or the reading fails, it is read after the first input, so a later restart is caught",
        arguments: [ScriptedInputService.Reading.notRunning, .fails])
    func anUnknownStartingProcessIsReadAfterTheFirstInput(startingReading: ScriptedInputService.Reading) async throws {
        // Not running or unreadable as the session starts; 900 once the first tap started it; 950 after a restart.
        let inputService = ScriptedInputService(readings: [startingReading, .running(900), .running(950)])
        let recorder = RecordingSessionPool(inputServiceCheck: inputService.check(recheckInterval: .zero))
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())

        let first = await runner.runCollecting(["tap", "1", "2"])
        let second = await runner.runCollecting(["tap", "1", "2"])

        #expect(first.result == .finished(exitCode: 0))
        guard case .declinedNeedingRestart(let reason) = second.result else {
            Issue.record("Expected the second request to be declined, got \(second.result)")
            return
        }
        #expect(reason.contains("900 → 950"))
        _ = recorder.takeEvents()
    }

    @Test("a check that fails declines the request, since the connection cannot be vouched for")
    func aFailedInputServiceCheckDropsTheSession() async throws {
        let inputService = ScriptedInputService(processIdentifiers: [647, nil, 647])
        let recorder = RecordingSessionPool(inputServiceCheck: inputService.check(recheckInterval: .zero))
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())

        let first = await runner.runCollecting(["tap", "1", "2"])
        let second = await runner.runCollecting(["tap", "1", "2"])

        #expect(first.result == .finished(exitCode: 0))
        guard case .declinedNeedingRestart = second.result else {
            Issue.record("Expected the second request to be declined, got \(second.result)")
            return
        }
        #expect(recorder.sessionStarts == ["Test iPhone"])
        _ = recorder.takeEvents()
    }

    @Test("commands that send no input skip the check")
    func requestsThatSendNoInputSkipTheCheck() async throws {
        let inputService = ScriptedInputService(processIdentifiers: [647])
        let recorder = RecordingSessionPool(
            devicectl: RecordingDevicectl.capturingScreenshots([
                Screenshot(pngRepresentation: DevicectlClient.pngSignature, pixelWidth: 828, pixelHeight: 1792),
            ]),
            inputServiceCheck: inputService.check(recheckInterval: .zero))
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())
        let folder = try TemporaryFolder()

        _ = await runner.runCollecting(["screenshot", folder.pngPath])
        _ = await runner.runCollecting(["screenshot", folder.pngPath])

        #expect(inputService.checkCount == 0)
        _ = recorder.takeEvents()
    }

    @Test("a client that goes away cancels its command, which lifts the finger it was holding down")
    func aClientThatGoesAwayCancelsItsRequestAndLiftsTheFinger() async throws {
        let recorder = RecordingSessionPool(sessionClock: ContinuousClock())
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())

        let pressing = Task { await runner.runCollecting(["long-press", "1", "2", "--duration", "5"]) }
        try await recorder.waitUntilSomethingIsSent()
        pressing.cancel()
        let run = await pressing.value

        #expect(run.result == .finished(exitCode: 1))
        let phases = recorder.takeEvents().compactMap { event -> TouchPhase? in
            if case .touch(_, let phase, _) = event { phase } else { nil }
        }
        #expect(phases.first == .start)
        #expect(phases.last == .end)
    }
}
