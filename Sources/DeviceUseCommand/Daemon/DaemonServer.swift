import Darwin
import Foundation
import FoundationToolbox
import Synchronization

/// What became of a command line the background process was asked to run.
enum DaemonRunResult: Equatable, Sendable {
    /// The command ran and ended with this exit status.
    case finished(exitCode: Int32)
    /// The command ran and ended with this exit status, but a device connection of this process can no
    /// longer be trusted. CoreDevice keeps one connection per capability for the life of a process, so the
    /// process exits after answering and the next command starts a fresh one.
    case finishedNeedingRestart(exitCode: Int32)
    /// The command did not run, because a device connection of this process went stale: its client runs
    /// it in its own process, and this process exits.
    case declinedNeedingRestart(reason: String)
    /// The command did not run, because this process is stopping: its client runs it in its own process.
    case declined(reason: String)
}

/// Runs the command lines the background process receives.
protocol DaemonRunHandling: Sendable {
    /// Runs `request`, sending each output line through `emit`, and says how it ended. Runs on a task that
    /// is cancelled when the client goes away or the background process stops.
    func run(_ request: DaemonRunRequest, emit: @escaping @Sendable (DaemonEvent) -> Void) async -> DaemonRunResult

    /// The names of the devices it holds a session with, for `device-use daemon status`.
    func deviceNames() async -> [String]
}

/// The time the idle timeout is measured in: real time, unless a test moves it by hand.
struct DaemonTimeSource: Sendable {
    /// The time since an arbitrary origin.
    var now: @Sendable () -> Duration
    /// Suspends for `duration` of this time; throws when the task is cancelled.
    var sleep: @Sendable (_ duration: Duration) async throws -> Void

    static var continuous: DaemonTimeSource {
        let origin = ContinuousClock.now
        return DaemonTimeSource(
            now: { ContinuousClock.now - origin },
            sleep: { duration in try await Task.sleep(for: duration) })
    }
}

/// The background process: listens on its socket and answers each connection's one request until it is
/// stopped or has been idle for its idle timeout, then removes the files that are still its own.
@Loggable(subsystem: loggingSubsystem)
actor DaemonServer {
    /// How long the background process waits after its last request before it exits by default.
    static let defaultIdleTimeout: Duration = .seconds(600)

    private enum StopReason {
        /// `daemon stop`, SIGTERM or SIGINT: running commands are cancelled.
        case requested
        /// Nobody connected for the idle timeout: connections that arrive meanwhile are still answered.
        case idle
        /// A device connection went stale: other open connections are still answered, new requests rejected.
        case restarting
    }

    private let files: DaemonFiles
    private let runHandler: any DaemonRunHandling
    /// How long after the last connection closed the process exits; `nil` keeps it running until stopped.
    private let idleTimeout: Duration?
    private let timeSource: DaemonTimeSource
    private let startDate: Date
    private var lastRequestEndDate: Date?
    private var lastActivity: Duration = .zero
    private var openConnectionCount = 0
    private var runningRequestCount = 0
    private var listener: DaemonListener?
    private var stopReason: StopReason?

    init(
        files: DaemonFiles,
        runHandler: any DaemonRunHandling,
        idleTimeout: Duration? = DaemonServer.defaultIdleTimeout,
        timeSource: DaemonTimeSource = .continuous,
        startDate: Date = Date()
    ) {
        self.files = files
        self.runHandler = runHandler
        self.idleTimeout = idleTimeout
        self.timeSource = timeSource
        self.startDate = startDate
    }

    /// The longest a stopping process waits for commands still running, other than after ``stop()``.
    static let longestWaitForRunningCommands: Duration = .seconds(600)

    /// Listens at the socket, writes the process identifier file and serves until ``stop()`` or until it
    /// has been idle for its idle timeout or a command found a device connection stale. After ``stop()``,
    /// running commands are cancelled and awaited. Otherwise commands still running, on other devices, are
    /// let finish (for up to ten minutes), and connections still open are answered for up to five seconds;
    /// a request that arrives meanwhile is rejected, so its client runs the command itself. The main socket
    /// goes at once, for a successor; meanwhile `status` and `stop` reach this process at its draining
    /// socket (see ``DaemonFiles/drainingSocketURL(processIdentifier:)``).
    func serve() async throws {
        let listener = try DaemonListener(socketURL: files.socketURL)
        self.listener = listener
        if stopReason != nil {
            // Stopped (SIGTERM) before it listened: there was nothing to close then.
            listener.close()
        }
        lastActivity = timeSource.now()
        try Data("\(getpid())\n".utf8).write(to: files.processIdentifierURL, options: .atomic)
        #log(.info, "Serving at \(self.files.socketURL.path(percentEncoded: false), privacy: .public)")
        await withDiscardingTaskGroup { group in
            if let idleTimeout {
                group.addTask {
                    await self.stopWhenIdle(for: idleTimeout)
                }
            }
            for await channel in listener.connections {
                group.addTask {
                    await self.handle(channel)
                }
            }
            if stopReason != .requested {
                await whileDraining {
                    await waitForRunningRequests(upTo: Self.longestWaitForRunningCommands)
                    await waitForOpenConnections(upTo: .seconds(5))
                }
            }
            group.cancelAll()
        }
        removeProcessIdentifierFileIfOwn()
        #log(.info, "Stopped")
    }

    /// Stops once no connection has been open for `idleTimeout`. An open connection counts as activity
    /// until it closes, whether its command runs or its client has not sent the request yet.
    private func stopWhenIdle(for idleTimeout: Duration) async {
        while stopReason == nil, !Task.isCancelled {
            let remaining = lastActivity + idleTimeout - timeSource.now()
            if remaining > .zero {
                do {
                    try await timeSource.sleep(remaining)
                } catch {
                    return
                }
                continue
            }
            if openConnectionCount == 0 {
                #log(.info, "Idle for \(idleTimeout, privacy: .public); stopping")
                stop(because: .idle)
                return
            }
            // A connection is open: it updates the last activity when it closes; look again after that.
            do {
                try await timeSource.sleep(idleTimeout)
            } catch {
                return
            }
        }
    }

    /// Runs `body` while answering at the draining socket: `status` shows the process as stopping, `stop`
    /// cancels what still runs, and a command is rejected.
    private func whileDraining(_ body: () async -> Void) async {
        let drainingListener: DaemonListener
        do {
            drainingListener = try DaemonListener(socketURL: files.drainingSocketURL(processIdentifier: getpid()))
        } catch {
            #log(.error, "Could not listen at the draining socket: \(String(describing: error), privacy: .public)")
            await body()
            return
        }
        await withDiscardingTaskGroup { drainingGroup in
            drainingGroup.addTask {
                await withDiscardingTaskGroup { connectionGroup in
                    for await channel in drainingListener.connections {
                        connectionGroup.addTask {
                            await self.handle(channel, countsAsActivity: false)
                        }
                    }
                }
            }
            await body()
            drainingListener.close()
            // A connection that has not sent its request is not waited for.
            drainingGroup.cancelAll()
        }
    }

    private func waitForRunningRequests(upTo limit: Duration) async {
        let deadline = timeSource.now() + limit
        while runningRequestCount > 0, stopReason != .requested, timeSource.now() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func waitForOpenConnections(upTo limit: Duration) async {
        let deadline = timeSource.now() + limit
        while openConnectionCount > 0, stopReason != .requested, timeSource.now() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Stops accepting connections, cancels running commands and ends ``serve()``. Calling it again does
    /// nothing.
    func stop() {
        stop(because: .requested)
    }

    private func stop(because reason: StopReason) {
        // A stop asked for while the process already stops on its own still cancels running commands.
        guard stopReason == nil || (reason == .requested && stopReason != .requested) else {
            return
        }
        let wasStopping = stopReason != nil
        stopReason = reason
        if !wasStopping {
            listener?.close()
        }
    }

    /// What `device-use daemon status` shows about this process.
    func status() async -> DaemonStatus {
        DaemonStatus(
            processIdentifier: getpid(),
            stopping: stopReason != nil,
            version: files.identity.version,
            executablePath: files.identity.executablePath,
            startDate: startDate,
            lastRequestEndDate: lastRequestEndDate,
            runningRequestCount: runningRequestCount,
            devices: await runHandler.deviceNames())
    }

    /// Answers the one request `channel` carries. A connection that `countsAsActivity` keeps the process
    /// from going idle and is waited for while it stops; one at the draining socket is not.
    private func handle(_ channel: DaemonChannel, countsAsActivity: Bool = true) async {
        if countsAsActivity {
            openConnectionCount += 1
            lastActivity = timeSource.now()
        }
        defer {
            channel.close()
            if countsAsActivity {
                openConnectionCount -= 1
                lastActivity = timeSource.now()
            }
        }
        guard let line = await channel.nextLine() else {
            return
        }
        let request: DaemonRequest
        do {
            request = try DaemonLine.decode(DaemonRequest.self, from: line)
        } catch {
            try? channel.write(DaemonEvent.rejected(reason: "The request could not be read: \(error)"))
            return
        }
        switch request {
        case .status:
            try? channel.write(DaemonEvent.status(await status()))
        case .stop:
            #log(.info, "Asked to stop")
            try? channel.write(DaemonEvent.finished(exitCode: 0))
            stop()
        case .run(let runRequest):
            await run(runRequest, on: channel)
        }
    }

    private func run(_ request: DaemonRunRequest, on channel: DaemonChannel) async {
        guard request.clientDigest == files.identity.digest else {
            try? channel.write(DaemonEvent.rejected(
                reason: "This background process runs another device-use executable (\(files.identity.executablePath), \(files.identity.version))."))
            return
        }
        guard stopReason == nil else {
            try? channel.write(DaemonEvent.rejected(reason: "The background process is stopping."))
            return
        }
        runningRequestCount += 1
        try? channel.write(DaemonEvent.accepted)
        let runHandler = runHandler
        // The command always ends before the group does, so what it reported is known here even when its
        // client went away first.
        let recordedResult = Synchronization.Mutex<DaemonRunResult?>(nil)
        // Whichever ends first, the command or the client's connection, cancels the other: a client that
        // goes away cancels its command, whose failure path lifts any finger it held down.
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                let result = await runHandler.run(request) { event in
                    try? channel.write(event)
                }
                recordedResult.withLock { $0 = result }
                switch result {
                case .finished(let exitCode), .finishedNeedingRestart(let exitCode):
                    try? channel.write(DaemonEvent.finished(exitCode: exitCode))
                case .declinedNeedingRestart(let reason), .declined(let reason):
                    try? channel.write(DaemonEvent.rejected(reason: reason))
                }
            }
            group.addTask {
                await channel.waitUntilClosed()
            }
            await group.next()
            group.cancelAll()
        }
        let result = recordedResult.withLock { $0 }
        runningRequestCount -= 1
        lastRequestEndDate = Date()
        switch result {
        case .finishedNeedingRestart?, .declinedNeedingRestart?:
            #log(.info, "A device connection went stale; exiting so the next command starts afresh")
            stop(because: .restarting)
        case .finished?, .declined?, nil:
            break
        }
    }

    private func removeProcessIdentifierFileIfOwn() {
        let url = files.processIdentifierURL
        guard let contents = try? String(contentsOf: url, encoding: .utf8),
              Int32(contents.trimmingCharacters(in: .whitespacesAndNewlines)) == getpid()
        else {
            return
        }
        try? FileManager.default.removeItem(at: url)
    }
}

/// A client's connection to the background process for one request.
struct DaemonConnection: Sendable {
    let channel: DaemonChannel

    /// Connects to the background process listening at `socketURL`.
    static func open(socketURL: URL) throws -> DaemonConnection {
        DaemonConnection(channel: try DaemonChannel.connect(toSocketAt: socketURL))
    }

    /// Sends the one request this connection carries.
    func send(_ request: DaemonRequest) throws {
        try channel.write(request)
    }

    /// The next event the background process sent; `nil` once it closed the connection.
    func nextEvent() async throws -> DaemonEvent? {
        guard let line = await channel.nextLine() else {
            return nil
        }
        return try DaemonLine.decode(DaemonEvent.self, from: line)
    }

    /// What ``nextEvent(within:)`` found.
    enum TimedEvent: Sendable {
        /// An event, or `nil` when the background process closed the connection.
        case received(DaemonEvent?)
        case unreadable
        case timedOut
    }

    /// The next event, waiting at most `timeout` for it. An event that arrives just as the time runs out is
    /// still returned, so none is read and then dropped.
    func nextEvent(within timeout: Duration) async -> TimedEvent {
        await withTaskGroup(of: TimedEvent.self) { group in
            group.addTask {
                do {
                    return .received(try await nextEvent())
                } catch {
                    return .unreadable
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return .timedOut
            }
            let first = await group.next() ?? .timedOut
            group.cancelAll()
            let second = await group.next() ?? .timedOut
            if case .received(let event?) = second, case .timedOut = first {
                return .received(event)
            }
            return first
        }
    }

    func close() {
        channel.close()
    }
}
