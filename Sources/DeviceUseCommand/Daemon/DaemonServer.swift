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

/// The background process: listens on its socket and answers each connection's one request until it is
/// stopped, then removes the files that are still its own.
@Loggable(subsystem: loggingSubsystem)
actor DaemonServer {
    private let files: DaemonFiles
    private let runHandler: any DaemonRunHandling
    private let startDate: Date
    private var lastRequestEndDate: Date?
    private var runningRequestCount = 0
    private var listener: DaemonListener?
    private var isStopping = false

    init(files: DaemonFiles, runHandler: any DaemonRunHandling, startDate: Date = Date()) {
        self.files = files
        self.runHandler = runHandler
        self.startDate = startDate
    }

    /// Listens at the socket, writes the process identifier file and serves until ``stop()``. Requests
    /// still running then are cancelled and awaited before it returns.
    func serve() async throws {
        let listener = try DaemonListener(socketURL: files.socketURL)
        self.listener = listener
        try Data("\(getpid())\n".utf8).write(to: files.processIdentifierURL, options: .atomic)
        #log(.info, "Serving at \(self.files.socketURL.path(percentEncoded: false), privacy: .public)")
        await withDiscardingTaskGroup { group in
            for await channel in listener.connections {
                group.addTask {
                    await self.handle(channel)
                }
            }
            group.cancelAll()
        }
        removeProcessIdentifierFileIfOwn()
        #log(.info, "Stopped")
    }

    /// Stops accepting connections and ends ``serve()``. Calling it again does nothing.
    func stop() {
        guard !isStopping else {
            return
        }
        isStopping = true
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
        defer { channel.close() }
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
        guard !isStopping else {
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
