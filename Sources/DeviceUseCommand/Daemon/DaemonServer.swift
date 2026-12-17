import Darwin
import Foundation
import FoundationToolbox

/// Runs the command lines the background process receives.
protocol DaemonRunHandling: Sendable {
    /// Runs `request`, sending each output line through `emit`, and returns the command's exit status.
    /// Runs on a task that is cancelled when the client goes away or the background process stops.
    func run(_ request: DaemonRunRequest, emit: @escaping @Sendable (DaemonEvent) -> Void) async -> Int32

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

    /// Listens at the socket, writes the process identifier file and serves until ``stop()`` or until it
    /// has been idle for its idle timeout. After ``stop()``, running commands are cancelled and awaited;
    /// after an idle timeout, a connection that arrived meanwhile is still answered (its request is
    /// rejected, so its client runs the command itself) for up to five seconds.
    func serve() async throws {
        let listener = try DaemonListener(socketURL: files.socketURL)
        self.listener = listener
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
            if stopReason == .idle {
                await waitForOpenConnections(upTo: .seconds(5))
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

    private func waitForOpenConnections(upTo limit: Duration) async {
        let deadline = ContinuousClock.now + limit
        while openConnectionCount > 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Stops accepting connections, cancels running commands and ends ``serve()``. Calling it again does
    /// nothing.
    func stop() {
        stop(because: .requested)
    }

    private func stop(because reason: StopReason) {
        guard stopReason == nil else {
            return
        }
        stopReason = reason
        listener?.close()
    }

    /// What `device-use daemon status` shows about this process.
    func status() async -> DaemonStatus {
        DaemonStatus(
            processIdentifier: getpid(),
            version: files.identity.version,
            executablePath: files.identity.executablePath,
            startDate: startDate,
            lastRequestEndDate: lastRequestEndDate,
            runningRequestCount: runningRequestCount,
            devices: await runHandler.deviceNames())
    }

    private func handle(_ channel: DaemonChannel) async {
        openConnectionCount += 1
        lastActivity = timeSource.now()
        defer {
            channel.close()
            openConnectionCount -= 1
            lastActivity = timeSource.now()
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
        let runHandler = runHandler
        // Whichever ends first, the command or the client's connection, cancels the other: a client that
        // goes away cancels its command, whose failure path lifts any finger it held down.
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                let exitCode = await runHandler.run(request) { event in
                    try? channel.write(event)
                }
                try? channel.write(DaemonEvent.finished(exitCode: exitCode))
            }
            group.addTask {
                await channel.waitUntilClosed()
            }
            await group.next()
            group.cancelAll()
        }
        runningRequestCount -= 1
        lastRequestEndDate = Date()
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

    func close() {
        channel.close()
    }
}
