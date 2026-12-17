import Darwin
import Foundation
import Synchronization
import Testing
@testable import DeviceUseCommand

/// A background process's files in a folder of their own under `/tmp`, short enough for a socket path, and
/// removed when the test ends.
final class TemporaryDaemonFolder {
    let path: String
    let files: DaemonFiles

    init(identity: DaemonIdentity = TemporaryDaemonFolder.testIdentity) throws {
        path = "/tmp/device-use-test-\(UUID().uuidString.prefix(8))"
        files = DaemonFiles(folder: try DaemonFiles.preparedFolder(atPath: path), identity: identity)
    }

    deinit {
        try? FileManager.default.removeItem(atPath: path)
    }

    static let testIdentity = DaemonIdentity(
        version: "0.0.0-test", executablePath: "/test/device-use", modificationDate: Date(timeIntervalSince1970: 0))
}

/// A run handler that writes the given lines and returns the given exit status, or, with
/// `waitsUntilCancelled`, waits until its task is cancelled and records that it was.
final class ScriptedRunHandler: DaemonRunHandling {
    let outputLines: [String]
    let exitCode: Int32
    let devices: [String]
    let waitsUntilCancelled: Bool
    /// What the command reports besides its exit status: `nil` for an ordinary finish.
    let restartResult: DaemonRunResult?
    private let gate: AsyncStream<Void>?
    private let gateOpener: AsyncStream<Void>.Continuation?
    private let started: AsyncStream<Void>
    private let startedSignal: AsyncStream<Void>.Continuation
    private let recordedRequests = Mutex<[DaemonRunRequest]>([])
    private let cancellations = Mutex(0)

    /// - Parameter waitsForGate: The command runs until ``openGate()``, to keep a request running as long
    ///   as a test needs.
    init(
        outputLines: [String] = [],
        exitCode: Int32 = 0,
        devices: [String] = [],
        waitsUntilCancelled: Bool = false,
        waitsForGate: Bool = false,
        restartResult: DaemonRunResult? = nil
    ) {
        self.outputLines = outputLines
        self.exitCode = exitCode
        self.devices = devices
        self.waitsUntilCancelled = waitsUntilCancelled
        self.restartResult = restartResult
        if waitsForGate {
            let (gate, gateOpener) = AsyncStream.makeStream(of: Void.self)
            self.gate = gate
            self.gateOpener = gateOpener
        } else {
            gate = nil
            gateOpener = nil
        }
        (started, startedSignal) = AsyncStream.makeStream(of: Void.self)
    }

    /// Lets a command waiting for the gate end.
    func openGate() {
        gateOpener?.finish()
    }

    /// Returns once a command has started.
    func waitUntilACommandStarts() async {
        for await _ in started {
            return
        }
    }

    var requests: [DaemonRunRequest] {
        recordedRequests.withLock { $0 }
    }

    var cancellationCount: Int {
        cancellations.withLock { $0 }
    }

    func run(_ request: DaemonRunRequest, emit: @escaping @Sendable (DaemonEvent) -> Void) async -> DaemonRunResult {
        recordedRequests.withLock { $0.append(request) }
        startedSignal.yield()
        for line in outputLines {
            emit(.output(stream: .standardOutput, line: line))
        }
        if waitsUntilCancelled {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
            }
            cancellations.withLock { $0 += 1 }
        }
        if let gate {
            for await _ in gate {}
            if Task.isCancelled {
                cancellations.withLock { $0 += 1 }
            }
        }
        return restartResult ?? .finished(exitCode: exitCode)
    }

    func deviceNames() async -> [String] {
        devices
    }
}

/// A server serving in a task of its own until the test stops it.
struct RunningDaemonServer {
    let server: DaemonServer
    let files: DaemonFiles
    let serving: Task<Void, any Error>

    /// Waits for real time are long: the test process sometimes stalls for several seconds while other
    /// suites start, and a test must not mistake that for a server that never started.
    static let patience: Duration = .seconds(30)

    static func start(
        in folder: TemporaryDaemonFolder,
        handler: any DaemonRunHandling,
        idleTimeout: Duration? = DaemonServer.defaultIdleTimeout,
        timeSource: DaemonTimeSource = .continuous
    ) async throws -> RunningDaemonServer {
        let server = DaemonServer(files: folder.files, runHandler: handler, idleTimeout: idleTimeout, timeSource: timeSource)
        let serving = Task { try await server.serve() }
        let deadline = ContinuousClock.now + patience
        while !FileManager.default.fileExists(atPath: folder.files.processIdentifierURL.path(percentEncoded: false)) {
            guard ContinuousClock.now < deadline else {
                throw DaemonError("The test server did not start within \(patience).")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        return RunningDaemonServer(server: server, files: folder.files, serving: serving)
    }

    /// Sends `request` on a connection of its own and returns every event until the server closes it.
    func events(answering request: DaemonRequest) async throws -> [DaemonEvent] {
        let connection = try DaemonConnection.open(socketURL: files.socketURL)
        defer { connection.close() }
        try connection.send(request)
        var events: [DaemonEvent] = []
        while let event = try await connection.nextEvent() {
            events.append(event)
        }
        return events
    }

    func stopAndWait() async throws {
        await server.stop()
        try await serving.value
    }

    /// Waits until the server returns on its own, failing the test after `limit`.
    func waitUntilItStops(within limit: Duration) async throws {
        let deadline = ContinuousClock.now + limit
        while FileManager.default.fileExists(atPath: files.processIdentifierURL.path(percentEncoded: false)) {
            guard ContinuousClock.now < deadline else {
                Issue.record("The server did not stop within \(limit)")
                try await stopAndWait()
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await serving.value
    }
}

/// Runs commands for the device "Lab iPad" until ``openGate()``; every other command lost its connection.
final class LongCommandBesideALostConnection: DaemonRunHandling {
    private let gate: AsyncStream<Void>
    private let gateOpener: AsyncStream<Void>.Continuation
    private let started: AsyncStream<Void>
    private let startedSignal: AsyncStream<Void>.Continuation
    private let cancellations = Mutex(0)

    init() {
        (gate, gateOpener) = AsyncStream.makeStream(of: Void.self)
        (started, startedSignal) = AsyncStream.makeStream(of: Void.self)
    }

    var cancellationCount: Int {
        cancellations.withLock { $0 }
    }

    func openGate() {
        gateOpener.finish()
    }

    func waitUntilTheLongCommandStarts() async {
        for await _ in started {
            return
        }
    }

    func run(_ request: DaemonRunRequest, emit: @escaping @Sendable (DaemonEvent) -> Void) async -> DaemonRunResult {
        guard request.arguments.contains("Lab iPad") else {
            return .finishedNeedingRestart(exitCode: 1)
        }
        startedSignal.yield()
        for await _ in gate {}
        if Task.isCancelled {
            cancellations.withLock { $0 += 1 }
            return .finished(exitCode: 1)
        }
        return .finished(exitCode: 0)
    }

    func deviceNames() async -> [String] {
        []
    }
}

@Suite("Background process socket")
struct DaemonChannelTests {
    @Test("a write after the peer closed throws, and never reaches a file that took the descriptor's number")
    func aWriteAfterThePeerClosedReachesNothingElse() async throws {
        var ends: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0)
        let channelDescriptor = ends[0]
        let channel = DaemonChannel(fileDescriptor: channelDescriptor)
        defer { channel.close() }
        Darwin.close(ends[1])
        await channel.waitUntilClosed()
        try await Task.sleep(for: .milliseconds(50))

        // Open files until one gets the channel's descriptor number, as a new connection or a screenshot
        // file would once that number is free.
        let path = FileManager.default.temporaryDirectory
            .appending(path: "daemon-channel-\(UUID().uuidString)").path(percentEncoded: false)
        var opened: [Int32] = []
        defer {
            for descriptor in opened {
                Darwin.close(descriptor)
            }
            unlink(path)
        }
        // Each open takes the lowest free number, so the loop ends at the channel's number or past it.
        while true {
            let descriptor = open(path, O_WRONLY | O_CREAT, 0o600)
            try #require(descriptor >= 0)
            opened.append(descriptor)
            if descriptor >= channelDescriptor {
                break
            }
        }

        #expect(throws: (any Error).self) {
            try channel.write(DaemonEvent.finished(exitCode: 1))
        }
        let size = try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int
        #expect(size == 0)
    }

    @Test("a write to a peer that stopped reading gives up after the send timeout instead of blocking for good")
    func aWriteToAPeerThatStoppedReadingGivesUp() async throws {
        var ends: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0)
        let peer = ends[1]
        let channel = DaemonChannel(fileDescriptor: ends[0], sendTimeout: .milliseconds(200))
        let line = String(repeating: "x", count: 64 * 1024)
        let writing = Task.detached { () -> Bool in
            for _ in 0..<1000 {
                do {
                    try channel.write(DaemonEvent.output(stream: .standardOutput, line: line))
                } catch {
                    return true
                }
            }
            return false
        }

        let gaveUp = await withTaskGroup(of: Bool?.self) { group in
            group.addTask {
                await writing.value
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(10))
                // A write still blocked returns once the peer is gone.
                Darwin.close(peer)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        channel.close()

        #expect(gaveUp == true)
    }
}

@Suite("Background process files")
struct DaemonFilesTests {
    @Test("the folder is created for its owner alone, and a folder others can open is narrowed to its owner")
    func theDaemonFolderIsCreatedForItsOwnerOnly() throws {
        let path = "/tmp/device-use-test-\(UUID().uuidString.prefix(8))"
        defer { try? FileManager.default.removeItem(atPath: path) }

        _ = try DaemonFiles.preparedFolder(atPath: path)
        var status = stat()
        #expect(stat(path, &status) == 0)
        #expect(status.st_mode & 0o777 == 0o700)

        #expect(chmod(path, 0o755) == 0)
        _ = try DaemonFiles.preparedFolder(atPath: path)
        #expect(stat(path, &status) == 0)
        #expect(status.st_mode & 0o777 == 0o700)
    }

    @Test("a folder that is a symbolic link, or belongs to another user, is refused")
    func theDaemonFolderRefusesASymbolicLinkAndAnotherOwner() throws {
        let target = "/tmp/device-use-test-\(UUID().uuidString.prefix(8))"
        let link = target + "-link"
        defer {
            try? FileManager.default.removeItem(atPath: link)
            try? FileManager.default.removeItem(atPath: target)
        }
        _ = try DaemonFiles.preparedFolder(atPath: target)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)

        #expect(throws: DaemonError.self) { try DaemonFiles.preparedFolder(atPath: link) }
        #expect(throws: DaemonError.self) { try DaemonFiles.preparedFolder(atPath: target, owner: getuid() + 1) }
    }

    @Test("the identity changes with the version, the executable's path and its modification time")
    func theIdentityChangesWithTheExecutableOrItsVersion() {
        let date = Date(timeIntervalSince1970: 1_000)
        let identity = DaemonIdentity(version: "0.11.0", executablePath: "/a/device-use", modificationDate: date)

        #expect(identity.digest.count == 16)
        #expect(identity.digest.allSatisfy { character in character.isHexDigit })
        #expect(identity == DaemonIdentity(version: "0.11.0", executablePath: "/a/device-use", modificationDate: date))
        #expect(identity.digest != DaemonIdentity(version: "0.11.1", executablePath: "/a/device-use", modificationDate: date).digest)
        #expect(identity.digest != DaemonIdentity(version: "0.11.0", executablePath: "/b/device-use", modificationDate: date).digest)
        #expect(identity.digest != DaemonIdentity(
            version: "0.11.0", executablePath: "/a/device-use", modificationDate: date.addingTimeInterval(1)).digest)
    }

    @Test("every file of one background process is named after its identity's digest")
    func filesAreNamedAfterTheDigest() throws {
        let folder = try TemporaryDaemonFolder()
        let digest = TemporaryDaemonFolder.testIdentity.digest

        #expect(folder.files.socketURL.lastPathComponent == "\(digest).sock")
        #expect(folder.files.processIdentifierURL.lastPathComponent == "\(digest).pid")
        #expect(folder.files.lockURL.lastPathComponent == "\(digest).lock")
        #expect(folder.files.logURL.lastPathComponent == "\(digest).log")
        #expect(folder.files.socketURL.path(percentEncoded: false).utf8.count < 104)
    }
}

@Suite("Background process wire format")
struct DaemonProtocolTests {
    @Test("a status from another version that lacks later fields is still read")
    func aStatusWithoutLaterFieldsIsRead() throws {
        let line = Data(#"{"processIdentifier":42,"version":"0.11.0","executablePath":"/a/device-use","startDate":0}"#.utf8)

        let status = try DaemonLine.decode(DaemonStatus.self, from: line)

        #expect(status.processIdentifier == 42)
        #expect(!status.stopping)
        #expect(status.devices.isEmpty)
        #expect(status.runningRequestCount == 0)
    }

    @Test("a request and every kind of event round-trip as one JSON object on one line")
    func aRequestAndItsEventsRoundTripAsOneJSONObjectPerLine() throws {
        let run = DaemonRequest.run(DaemonRunRequest(
            arguments: ["type", "line one\nline two"],
            workingDirectory: "/Users/someone/project",
            standardInput: Data("from stdin\n".utf8),
            clientDigest: "0123456789abcdef"))
        let status = DaemonStatus(
            processIdentifier: 42, version: "0.11.0", executablePath: "/a/device-use",
            startDate: Date(timeIntervalSince1970: 1_000), lastRequestEndDate: nil, runningRequestCount: 1,
            devices: ["Lab iPhone"])
        let events: [DaemonEvent] = [
            .output(stream: .standardError, line: "Error: \"quoted\"\twith a tab"),
            .finished(exitCode: 64),
            .rejected(reason: "another executable"),
            .status(status),
        ]

        for request in [run, .status, .stop] {
            let line = try DaemonLine.encode(request)
            #expect(line.last == UInt8(ascii: "\n"))
            #expect(line.dropLast().contains(UInt8(ascii: "\n")) == false)
            #expect(try DaemonLine.decode(DaemonRequest.self, from: line) == request)
        }
        for event in events {
            let line = try DaemonLine.encode(event)
            #expect(line.dropLast().contains(UInt8(ascii: "\n")) == false)
            #expect(try DaemonLine.decode(DaemonEvent.self, from: line) == event)
        }
    }
}

@Suite("Background process server")
struct DaemonServerTests {
    private func runRequest(arguments: [String], digest: String = TemporaryDaemonFolder.testIdentity.digest) -> DaemonRequest {
        .run(DaemonRunRequest(arguments: arguments, workingDirectory: "/tmp", standardInput: nil, clientDigest: digest))
    }

    @Test("a run that is taken is accepted before its output")
    func aRunIsAcceptedBeforeItsOutput() async throws {
        let folder = try TemporaryDaemonFolder()
        let running = try await RunningDaemonServer.start(in: folder, handler: ScriptedRunHandler(outputLines: ["Tapped"]))

        let events = try await running.events(answering: runRequest(arguments: ["tap", "1", "2"]))

        #expect(events.first == .accepted)
        try await running.stopAndWait()
    }

    @Test("restarting for one device's stale connection lets a long command on another device finish")
    func restartingLetsALongCommandOnAnotherDeviceFinish() async throws {
        let folder = try TemporaryDaemonFolder()
        let time = ManualDaemonTime()
        let handler = LongCommandBesideALostConnection()
        let running = try await RunningDaemonServer.start(in: folder, handler: handler, idleTimeout: nil, timeSource: time.source)
        let longCommand = Task {
            try await running.events(answering: runRequest(arguments: ["run", "--device", "Lab iPad"]))
        }
        await handler.waitUntilTheLongCommandStarts()

        let lost = try await running.events(answering: runRequest(arguments: ["tap", "1", "2", "--device", "Lab iPhone"]))
        #expect(lost.last == .finished(exitCode: 1))
        // The server is stopping once its socket is gone; then far more time passes than the five seconds it
        // gives a connection that has not sent its request.
        let deadline = ContinuousClock.now + RunningDaemonServer.patience
        while FileManager.default.fileExists(atPath: folder.files.socketURL.path(percentEncoded: false)), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(100))
        time.advance(by: .seconds(60))
        try await Task.sleep(for: .milliseconds(200))

        #expect(handler.cancellationCount == 0)
        handler.openGate()
        let longEvents = try await longCommand.value
        #expect(longEvents.last == .finished(exitCode: 0))
        try await running.waitUntilItStops(within: RunningDaemonServer.patience)
    }

    @Test("a server that waits for a command on another device before exiting still answers status and stop")
    func aServerFinishingCommandsStillAnswersStatusAndStop() async throws {
        let folder = try TemporaryDaemonFolder()
        let handler = LongCommandBesideALostConnection()
        let running = try await RunningDaemonServer.start(in: folder, handler: handler, idleTimeout: nil)
        let longCommand = Task {
            try await running.events(answering: runRequest(arguments: ["run", "--device", "Lab iPad"]))
        }
        await handler.waitUntilTheLongCommandStarts()
        _ = try await running.events(answering: runRequest(arguments: ["tap", "1", "2", "--device", "Lab iPhone"]))

        // Its main socket goes, for a successor; it must stay reachable for status and stop.
        let deadline = ContinuousClock.now + RunningDaemonServer.patience
        var statuses = await DaemonManagement.statuses(in: folder.files.folder)
        while statuses.isEmpty || FileManager.default.fileExists(atPath: folder.files.socketURL.path(percentEncoded: false)),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            statuses = await DaemonManagement.statuses(in: folder.files.folder)
        }
        #expect(statuses.map(\.stopping) == [true])

        let stopped = await DaemonManagement.stop(
            in: folder.files.folder, digest: TemporaryDaemonFolder.testIdentity.digest, processIsRunning: { _ in false })
        #expect(stopped.count == 1)
        if stopped.isEmpty {
            // Unreachable: let the long command end, so the server does not wait ten minutes for it.
            handler.openGate()
        }
        let longEvents = try await longCommand.value
        #expect(longEvents.last == .finished(exitCode: 1))
        #expect(handler.cancellationCount == 1)
        try await running.waitUntilItStops(within: RunningDaemonServer.patience)
    }

    @Test("a connection that says nothing at the draining socket does not keep the server from exiting")
    func aSilentConnectionAtTheDrainingSocketDoesNotKeepTheServerAlive() async throws {
        let folder = try TemporaryDaemonFolder()
        let handler = LongCommandBesideALostConnection()
        let running = try await RunningDaemonServer.start(in: folder, handler: handler, idleTimeout: nil)
        let longCommand = Task {
            try await running.events(answering: runRequest(arguments: ["run", "--device", "Lab iPad"]))
        }
        await handler.waitUntilTheLongCommandStarts()
        _ = try await running.events(answering: runRequest(arguments: ["tap", "1", "2", "--device", "Lab iPhone"]))
        let drainingPath = folder.files.drainingSocketURL(processIdentifier: getpid()).path(percentEncoded: false)
        var deadline = ContinuousClock.now + RunningDaemonServer.patience
        while !FileManager.default.fileExists(atPath: drainingPath), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let silent = try DaemonConnection.open(socketURL: URL(filePath: drainingPath))

        handler.openGate()
        _ = try await longCommand.value
        let processIdentifierPath = folder.files.processIdentifierURL.path(percentEncoded: false)
        deadline = ContinuousClock.now + .seconds(15)
        while FileManager.default.fileExists(atPath: processIdentifierPath), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let stoppedWhileConnected = !FileManager.default.fileExists(atPath: processIdentifierPath)
        silent.close()
        try await running.serving.value

        #expect(stoppedWhileConnected)
    }

    @Test("a server asked to stop before it listens returns at once instead of rejecting every request")
    func aServerStoppedBeforeItListensReturns() async throws {
        let folder = try TemporaryDaemonFolder()
        let server = DaemonServer(files: folder.files, runHandler: ScriptedRunHandler(), idleTimeout: .seconds(600))
        await server.stop()
        let (served, servedSignal) = AsyncStream.makeStream(of: Void.self)
        Task {
            try? await server.serve()
            servedSignal.yield()
        }

        let returned = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in served {
                    return true
                }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(10))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }

        #expect(returned)
    }

    @Test("a command that lost its connection restarts the server even when its client left before the answer")
    func aLostConnectionRestartsEvenWhenTheClientLeftFirst() async throws {
        let folder = try TemporaryDaemonFolder()
        let handler = ScriptedRunHandler(waitsForGate: true, restartResult: .finishedNeedingRestart(exitCode: 1))
        let running = try await RunningDaemonServer.start(in: folder, handler: handler)
        let connection = try DaemonConnection.open(socketURL: running.files.socketURL)
        try connection.send(runRequest(arguments: ["tap", "1", "2"]))
        await handler.waitUntilACommandStarts()

        // The server sees the client go before the command ends, and cancels it; the command still reports
        // the connection it lost.
        connection.close()

        try await running.waitUntilItStops(within: RunningDaemonServer.patience)
    }

    @Test("a run sends its output lines in order and ends with the command's exit status")
    func aRunStreamsItsOutputAndEndsWithTheExitCode() async throws {
        let folder = try TemporaryDaemonFolder()
        let handler = ScriptedRunHandler(outputLines: ["first", "second"], exitCode: 1)
        let running = try await RunningDaemonServer.start(in: folder, handler: handler)

        let events = try await running.events(answering: runRequest(arguments: ["tap", "1", "2"]))

        #expect(events == [
            .accepted,
            .output(stream: .standardOutput, line: "first"),
            .output(stream: .standardOutput, line: "second"),
            .finished(exitCode: 1),
        ])
        #expect(handler.requests.map(\.arguments) == [["tap", "1", "2"]])
        try await running.stopAndWait()
    }

    @Test("a request from another executable is rejected and never run")
    func aRequestFromAnotherExecutableIsRejected() async throws {
        let folder = try TemporaryDaemonFolder()
        let handler = ScriptedRunHandler(outputLines: ["should not appear"])
        let running = try await RunningDaemonServer.start(in: folder, handler: handler)

        let events = try await running.events(answering: runRequest(arguments: ["tap", "1", "2"], digest: "ffffffffffffffff"))

        #expect(events.count == 1)
        if case .rejected(let reason) = events.first {
            #expect(reason.contains("/test/device-use"))
        } else {
            Issue.record("Expected a rejection, got \(events)")
        }
        #expect(handler.requests.isEmpty)
        try await running.stopAndWait()
    }

    @Test("status answers with the process, its version and executable, and the devices it holds sessions with")
    func statusAnswersWithTheProcessAndItsSessions() async throws {
        let folder = try TemporaryDaemonFolder()
        let running = try await RunningDaemonServer.start(in: folder, handler: ScriptedRunHandler(devices: ["Lab iPhone"]))
        _ = try await running.events(answering: runRequest(arguments: ["tap", "1", "2"]))

        let events = try await running.events(answering: .status)

        guard case .status(let status) = try #require(events.first) else {
            Issue.record("Expected a status, got \(events)")
            return
        }
        #expect(status.processIdentifier == getpid())
        #expect(status.version == "0.0.0-test")
        #expect(status.executablePath == "/test/device-use")
        #expect(status.devices == ["Lab iPhone"])
        #expect(status.runningRequestCount == 0)
        #expect(status.lastRequestEndDate != nil)
        try await running.stopAndWait()
    }

    @Test("stop ends the server and removes its socket and process identifier files")
    func stopEndsTheServerAndRemovesItsOwnFiles() async throws {
        let folder = try TemporaryDaemonFolder()
        let running = try await RunningDaemonServer.start(in: folder, handler: ScriptedRunHandler())
        #expect(FileManager.default.fileExists(atPath: folder.files.socketURL.path(percentEncoded: false)))

        let events = try await running.events(answering: .stop)
        try await running.serving.value

        #expect(events == [.finished(exitCode: 0)])
        #expect(!FileManager.default.fileExists(atPath: folder.files.socketURL.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: folder.files.processIdentifierURL.path(percentEncoded: false)))
        #expect(throws: DaemonError.self) { try DaemonConnection.open(socketURL: folder.files.socketURL) }
    }

    @Test("a client that goes away cancels the command it asked for")
    func aClientThatGoesAwayCancelsItsRequest() async throws {
        let folder = try TemporaryDaemonFolder()
        let handler = ScriptedRunHandler(outputLines: ["started"], waitsUntilCancelled: true)
        let running = try await RunningDaemonServer.start(in: folder, handler: handler)
        let connection = try DaemonConnection.open(socketURL: folder.files.socketURL)
        try connection.send(runRequest(arguments: ["long-press", "1", "2"]))

        #expect(try await connection.nextEvent() == .accepted)
        #expect(try await connection.nextEvent() == .output(stream: .standardOutput, line: "started"))
        connection.close()

        let deadline = ContinuousClock.now + .seconds(5)
        while handler.cancellationCount == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(handler.cancellationCount == 1)
        try await running.stopAndWait()
    }

    @Test("a command that lost a device connection is answered, then the server stops so a fresh process takes over")
    func aCommandThatLostTheConnectionIsAnsweredThenTheServerStops() async throws {
        let folder = try TemporaryDaemonFolder()
        let running = try await RunningDaemonServer.start(
            in: folder, handler: ScriptedRunHandler(outputLines: ["Error: lost"], restartResult: .finishedNeedingRestart(exitCode: 1)))

        let events = try await running.events(answering: runRequest(arguments: ["tap", "1", "2"]))

        #expect(events == [.accepted, .output(stream: .standardOutput, line: "Error: lost"), .finished(exitCode: 1)])
        try await running.waitUntilItStops(within: RunningDaemonServer.patience)
    }

    @Test("a command declined because a connection went stale is rejected, so its client runs it, and the server stops")
    func aDeclinedCommandIsRejectedThenTheServerStops() async throws {
        let folder = try TemporaryDaemonFolder()
        let running = try await RunningDaemonServer.start(
            in: folder, handler: ScriptedRunHandler(restartResult: .declinedNeedingRestart(reason: "dtuhidd restarted")))

        let events = try await running.events(answering: runRequest(arguments: ["tap", "1", "2"]))

        #expect(events == [.accepted, .rejected(reason: "dtuhidd restarted")])
        try await running.waitUntilItStops(within: RunningDaemonServer.patience)
    }

    @Test("stopping cancels a command that is still running before the server returns")
    func stoppingCancelsARunningCommand() async throws {
        let folder = try TemporaryDaemonFolder()
        let handler = ScriptedRunHandler(outputLines: ["started"], waitsUntilCancelled: true)
        let running = try await RunningDaemonServer.start(in: folder, handler: handler)
        let connection = try DaemonConnection.open(socketURL: folder.files.socketURL)
        defer { connection.close() }
        try connection.send(runRequest(arguments: ["long-press", "1", "2"]))
        #expect(try await connection.nextEvent() == .accepted)
        #expect(try await connection.nextEvent() == .output(stream: .standardOutput, line: "started"))

        try await running.stopAndWait()

        #expect(handler.cancellationCount == 1)
    }
}

/// Time for a server that moves only when a test says so; a sleep ends once the test has moved past it.
final class ManualDaemonTime: Sendable {
    private struct Sleeper {
        var deadline: Duration
        var continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now: Duration = .zero
        var sleepers: [Int: Sleeper] = [:]
        var nextSleeperNumber = 0
    }

    private let state = Mutex(State())

    var source: DaemonTimeSource {
        DaemonTimeSource(
            now: { [self] in state.withLock { $0.now } },
            sleep: { [self] duration in try await sleep(for: duration) })
    }

    /// How many sleeps are waiting for the time to move.
    var sleeperCount: Int {
        state.withLock { $0.sleepers.count }
    }

    func advance(by duration: Duration) {
        let due = state.withLock { state -> [CheckedContinuation<Void, any Error>] in
            state.now += duration
            let now = state.now
            let dueNumbers = state.sleepers.filter { _, sleeper in sleeper.deadline <= now }.map(\.key)
            return dueNumbers.compactMap { number in state.sleepers.removeValue(forKey: number)?.continuation }
        }
        for continuation in due {
            continuation.resume()
        }
    }

    /// Returns once something sleeps on this time, so moving it is not lost on a sleep that starts later.
    func waitForASleeper() async throws {
        let deadline = ContinuousClock.now + RunningDaemonServer.patience
        while sleeperCount == 0 {
            guard ContinuousClock.now < deadline else {
                throw DaemonError("Nothing slept on the manual time.")
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func sleep(for duration: Duration) async throws {
        let number = state.withLock { state in
            defer { state.nextSleeperNumber += 1 }
            return state.nextSleeperNumber
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let outcome = state.withLock { state -> Bool? in
                    if Task.isCancelled {
                        return false
                    }
                    if duration <= .zero {
                        return true
                    }
                    state.sleepers[number] = Sleeper(deadline: state.now + duration, continuation: continuation)
                    return nil
                }
                switch outcome {
                case true?: continuation.resume()
                case false?: continuation.resume(throwing: CancellationError())
                case nil: break
                }
            }
        } onCancel: {
            let continuation = state.withLock { $0.sleepers.removeValue(forKey: number)?.continuation }
            continuation?.resume(throwing: CancellationError())
        }
    }
}

@Suite("Background process lifetime")
struct DaemonLifetimeTests {
    private func runRequest() -> DaemonRequest {
        .run(DaemonRunRequest(arguments: ["tap", "1", "2"], workingDirectory: "/tmp", standardInput: nil, clientDigest: TemporaryDaemonFolder.testIdentity.digest))
    }

    private func isServing(_ folder: TemporaryDaemonFolder) -> Bool {
        FileManager.default.fileExists(atPath: folder.files.processIdentifierURL.path(percentEncoded: false))
    }

    @Test("the background process exits once its idle timeout has passed since the last connection closed")
    func theDaemonExitsAfterTheIdleTimeoutSinceTheLastRequest() async throws {
        let folder = try TemporaryDaemonFolder()
        let time = ManualDaemonTime()
        let running = try await RunningDaemonServer.start(
            in: folder, handler: ScriptedRunHandler(), idleTimeout: .seconds(600), timeSource: time.source)
        time.advance(by: .seconds(300))
        _ = try await running.events(answering: runRequest())

        try await time.waitForASleeper()
        time.advance(by: .seconds(599))
        try await Task.sleep(for: .milliseconds(100))
        #expect(isServing(folder), "600 seconds after the start but 599 after the request")

        time.advance(by: .seconds(1))
        try await running.waitUntilItStops(within: RunningDaemonServer.patience)
        #expect(!FileManager.default.fileExists(atPath: folder.files.socketURL.path(percentEncoded: false)))
    }

    @Test("a running command keeps the background process alive past the idle timeout, which counts from its end")
    func aRunningRequestKeepsTheDaemonAlive() async throws {
        let folder = try TemporaryDaemonFolder()
        let time = ManualDaemonTime()
        let handler = ScriptedRunHandler(exitCode: 0, waitsForGate: true)
        let running = try await RunningDaemonServer.start(
            in: folder, handler: handler, idleTimeout: .seconds(600), timeSource: time.source)
        let request = Task { try await running.events(answering: runRequest()) }
        await handler.waitUntilACommandStarts()

        time.advance(by: .seconds(3_600))
        try await Task.sleep(for: .milliseconds(100))
        #expect(isServing(folder))
        handler.openGate()
        #expect(try await request.value == [.accepted, .finished(exitCode: 0)])
        #expect(handler.cancellationCount == 0)

        try await time.waitForASleeper()
        time.advance(by: .seconds(600))
        try await running.waitUntilItStops(within: RunningDaemonServer.patience)
    }

    @Test("a client that connected but has not sent its request yet keeps the background process alive")
    func anOpenConnectionKeepsTheDaemonAlive() async throws {
        let folder = try TemporaryDaemonFolder()
        let time = ManualDaemonTime()
        let running = try await RunningDaemonServer.start(
            in: folder, handler: ScriptedRunHandler(exitCode: 0), idleTimeout: .seconds(600), timeSource: time.source)
        let connection = try DaemonConnection.open(socketURL: folder.files.socketURL)
        try await Task.sleep(for: .milliseconds(100))

        time.advance(by: .seconds(3_600))
        try await Task.sleep(for: .milliseconds(100))
        #expect(isServing(folder))
        try connection.send(runRequest())
        #expect(try await connection.nextEvent() == .accepted)
        #expect(try await connection.nextEvent() == .finished(exitCode: 0))
        connection.close()

        try await time.waitForASleeper()
        time.advance(by: .seconds(600))
        try await running.waitUntilItStops(within: RunningDaemonServer.patience)
    }

    @Test("without an idle timeout the background process keeps running until it is stopped")
    func noIdleTimeoutKeepsTheDaemonRunning() async throws {
        let folder = try TemporaryDaemonFolder()
        let time = ManualDaemonTime()
        let running = try await RunningDaemonServer.start(
            in: folder, handler: ScriptedRunHandler(), idleTimeout: nil, timeSource: time.source)

        time.advance(by: .seconds(86_400))
        try await Task.sleep(for: .milliseconds(100))

        #expect(isServing(folder))
        #expect(time.sleeperCount == 0)
        try await running.stopAndWait()
    }

    @Test("a socket and process identifier file left by a background process that died are cleared before a new one starts")
    func staleSocketAndProcessFilesAreClearedBeforeStarting() async throws {
        let folder = try TemporaryDaemonFolder()
        try Data("99999\n".utf8).write(to: folder.files.processIdentifierURL)
        try Data().write(to: folder.files.socketURL)
        let starter = InProcessDaemonStarter(handler: ScriptedRunHandler(exitCode: 0))
        let client = DaemonClient(files: folder.files, startDaemon: starter.start, startTimeout: RunningDaemonServer.patience)

        let outcome = try await client.run(
            DaemonRunRequest(arguments: ["tap", "1", "2"], workingDirectory: "/tmp", standardInput: nil, clientDigest: TemporaryDaemonFolder.testIdentity.digest),
            streams: RecordedStreams().streams)

        #expect(outcome == .finished(exitCode: 0), "serve() threw \(starter.errors)")
        #expect(starter.startCount == 1)
        let processIdentifier = try String(contentsOf: folder.files.processIdentifierURL, encoding: .utf8)
        #expect(processIdentifier.trimmingCharacters(in: .whitespacesAndNewlines) == "\(getpid())")
        await starter.stopAll()
    }

    @Test("a background process that exits leaves the socket and process identifier file of its successor alone")
    func anExitingDaemonLeavesItsSuccessorsFilesAlone() async throws {
        let folder = try TemporaryDaemonFolder()
        let running = try await RunningDaemonServer.start(in: folder, handler: ScriptedRunHandler(), idleTimeout: nil)
        // A successor took over the same files: it bound the socket path again and wrote its own pid.
        let successor = try DaemonListener(socketURL: folder.files.socketURL)
        try Data("99999\n".utf8).write(to: folder.files.processIdentifierURL, options: .atomic)

        try await running.stopAndWait()

        #expect(FileManager.default.fileExists(atPath: folder.files.socketURL.path(percentEncoded: false)))
        #expect(try String(contentsOf: folder.files.processIdentifierURL, encoding: .utf8) == "99999\n")
        successor.close()
        #expect(!FileManager.default.fileExists(atPath: folder.files.socketURL.path(percentEncoded: false)))
    }
}
