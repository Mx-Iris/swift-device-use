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
    private let remaining: Mutex<[Int32?]>
    private let checks = Mutex(0)

    init(processIdentifiers: [Int32?]) {
        remaining = Mutex(processIdentifiers)
    }

    var checkCount: Int {
        checks.withLock { $0 }
    }

    func check(recheckInterval: Duration) -> InputServiceCheck {
        InputServiceCheck(
            processIdentifier: { [self] _ in
                checks.withLock { $0 += 1 }
                let next = remaining.withLock { values in values.count > 1 ? values.removeFirst() : values[0] }
                guard let next else {
                    throw DeviceUseError(.devicectlFailed, "devicectl exited with status 1.")
                }
                return next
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
    ) async -> (exitCode: Int32, events: [DaemonEvent]) {
        let events = Mutex<[DaemonEvent]>([])
        let exitCode = await run(
            DaemonRunRequest(arguments: arguments, workingDirectory: workingDirectory, standardInput: standardInput, clientDigest: ""),
            emit: { event in events.withLock { $0.append(event) } })
        return (exitCode, events.withLock { $0 })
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

        #expect(run.exitCode == 0)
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

        #expect(run.exitCode == 0)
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

        #expect(tap.exitCode == 0)
        #expect(tap.events == [.output(stream: .standardOutput, line: "Tapped pixel (1.0, 2.0) on Test iPhone.")])
        #expect(offScreen.exitCode == 1)
        #expect(offScreen.events.count == 1)
        if case .output(.standardError, let line) = offScreen.events.first {
            #expect(line.hasPrefix("Error: "))
        } else {
            Issue.record("Expected one line on standard error, got \(offScreen.events)")
        }
        #expect(usageError.exitCode == 64)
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

        #expect(run.exitCode == 0)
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

    @Test("a command that loses the connection drops the session, and the next request starts a new one")
    func aFailedConnectionDropsTheSessionAndTheNextRequestStartsANewOne() async throws {
        let recorder = RecordingSessionPool(failingTouchPhaseOfFirstSession: .start)
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())

        let failed = await runner.runCollecting(["tap", "1", "2", "--device", "Lab iPhone"])
        let retried = await runner.runCollecting(["tap", "1", "2", "--device", "Lab iPhone"])
        let kept = await runner.runCollecting(["tap", "9999", "9999", "--device", "Lab iPhone"])
        let reused = await runner.runCollecting(["tap", "1", "2", "--device", "Lab iPhone"])

        #expect(failed.exitCode == 1)
        #expect(retried.exitCode == 0)
        #expect(kept.exitCode == 1)
        #expect(reused.exitCode == 0)
        // A coordinate off the screen is an ordinary failure: the session stays.
        #expect(recorder.sessionStarts == ["Lab iPhone", "Lab iPhone"])
        #expect(recorder.deviceLookups == ["Lab iPhone", "Lab iPhone"])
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
        of device: String, in pool: DeviceSessionPool, log: EventLog, holding: Duration
    ) async throws {
        try await pool.withSession(device: device, configuration: .init(), sendsInput: true, failureRecorder: CommandFailureRecorder()) { startSession in
            _ = try await startSession()
            log.append("start \(device)")
            try await Task.sleep(for: holding)
            log.append("end \(device)")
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

    @Test("requests for two devices run at the same time")
    func requestsForTwoDevicesRunTogether() async throws {
        let recorder = RecordingSessionPool()
        let pool = recorder.pool()
        let (iPadStarted, iPadStartedContinuation) = AsyncStream.makeStream(of: Void.self)

        // The iPhone request holds its session until the iPad request has started, which can only happen
        // if the two devices do not wait for each other; a timeout means they did.
        async let iPhoneSawTheIPad: Bool = pool.withSession(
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
        async let iPad: Void = pool.withSession(
            device: "Lab iPad", configuration: .init(), sendsInput: true, failureRecorder: CommandFailureRecorder()
        ) { startSession in
            _ = try await startSession()
            iPadStartedContinuation.yield()
        }
        let (sawTheIPad, _) = try await (iPhoneSawTheIPad, iPad)

        #expect(sawTheIPad)
        #expect(await pool.deviceNames() == ["Lab iPad", "Lab iPhone"])
    }
}

@Suite("Background process notices a restarted input service")
struct InputServiceCheckTests {
    @Test("a session whose remote HID service has since been restarted is replaced before the input is sent")
    func aChangedInputServiceProcessReplacesTheSessionBeforeTheInputIsSent() async throws {
        let inputService = ScriptedInputService(processIdentifiers: [647, 647, 900, 900])
        let recorder = RecordingSessionPool(inputServiceCheck: inputService.check(recheckInterval: .zero))
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())

        let first = await runner.runCollecting(["tap", "1", "2"])
        let second = await runner.runCollecting(["tap", "1", "2"])
        let third = await runner.runCollecting(["tap", "1", "2"])
        let fourth = await runner.runCollecting(["tap", "1", "2"])

        #expect([first, second, third, fourth].map(\.exitCode) == [0, 0, 0, 0])
        // 647 when the first session started and again before the second tap; 900 before the third, which
        // gets a new session; 900 again before the fourth, which keeps it.
        #expect(recorder.sessionStarts == ["Test iPhone", "Test iPhone"])
        #expect(inputService.checkCount == 4)
        _ = recorder.takeEvents()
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

    @Test("a check that fails drops the session, and the command still runs on a new one")
    func aFailedInputServiceCheckDropsTheSession() async throws {
        let inputService = ScriptedInputService(processIdentifiers: [647, nil, 647])
        let recorder = RecordingSessionPool(inputServiceCheck: inputService.check(recheckInterval: .zero))
        let runner = DaemonRequestRunner(sessionPool: recorder.pool())

        let first = await runner.runCollecting(["tap", "1", "2"])
        let second = await runner.runCollecting(["tap", "1", "2"])

        #expect(first.exitCode == 0)
        #expect(second.exitCode == 0)
        #expect(recorder.sessionStarts == ["Test iPhone", "Test iPhone"])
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
        try await Task.sleep(for: .milliseconds(300))
        pressing.cancel()
        let run = await pressing.value

        #expect(run.exitCode == 1)
        let phases = recorder.takeEvents().compactMap { event -> TouchPhase? in
            if case .touch(_, let phase, _) = event { phase } else { nil }
        }
        #expect(phases.first == .start)
        #expect(phases.last == .end)
    }
}
