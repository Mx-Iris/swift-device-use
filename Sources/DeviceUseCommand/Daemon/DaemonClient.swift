import Darwin
import DeviceUse
import Foundation
import FoundationToolbox

/// The command line's side of the background process: finds the one for this executable, starts it when
/// there is none, and runs a command line there.
@Loggable(subsystem: loggingSubsystem)
struct DaemonClient: Sendable {
    /// What became of a request.
    enum Outcome: Equatable, Sendable {
        /// The background process ran the command, which ended with this exit status; its output has been
        /// written.
        case finished(exitCode: Int32)
        /// No background process took the request, so nothing reached a device and the caller can run the
        /// command itself.
        case unavailable(reason: String)
    }

    let files: DaemonFiles
    /// Starts the background process in the background; the live one spawns `device-use daemon serve`.
    let startDaemon: @Sendable (DaemonFiles) throws -> Void
    /// How long a started background process has to answer.
    var startTimeout: Duration = .seconds(5)
    /// How long the client waits for the background process to take a request (``DaemonEvent/accepted``)
    /// before it runs the command itself.
    var acceptTimeout: Duration = .seconds(10)

    /// The message of the error for a request whose result is not known.
    static let resultUnknownMessage = "The background process stopped while running the command, so the input may or may not have been sent. Take a screenshot before sending it again; device-use daemon status shows whether it is running."

    /// The client for the running executable, its background process's files in the default folder.
    static func live(version: String) throws -> DaemonClient {
        let identity = try DaemonIdentity.current(version: version)
        let files = DaemonFiles(folder: try DaemonFiles.preparedFolder(), identity: identity)
        return DaemonClient(files: files, startDaemon: { files in
            try spawnDaemon(executablePath: identity.executablePath, files: files)
        })
    }

    /// Runs `request` in the background process and writes its output to `streams` as it comes.
    ///
    /// - Returns: ``Outcome/finished(exitCode:)`` with the command's exit status, or
    ///   ``Outcome/unavailable(reason:)`` when the request did not reach a background process that would
    ///   run it.
    /// - Throws: `DeviceUseError` with code `.resultUnknown` when the background process went away after
    ///   it took the request (``DaemonEvent/accepted``). The request is never sent twice: a connection that
    ///   ends before the request was taken, as when the process was stopping, returns
    ///   ``Outcome/unavailable(reason:)`` and the command never ran there.
    func run(_ request: DaemonRunRequest, streams: OutputStreams) async throws -> Outcome {
        let connection: DaemonConnection
        do {
            connection = try await connect()
        } catch {
            return .unavailable(reason: String(describing: error))
        }
        defer { connection.close() }
        do {
            try connection.send(.run(request))
        } catch {
            // A line cut short is never run: the background process only runs a whole line.
            return .unavailable(reason: String(describing: error))
        }
        var wasAccepted = false
        while true {
            let event: DaemonEvent?
            if wasAccepted {
                do {
                    event = try await connection.nextEvent()
                } catch {
                    #log(.error, "Unreadable answer from the background process: \(String(describing: error), privacy: .public)")
                    throw DeviceUseError(.resultUnknown, Self.resultUnknownMessage)
                }
            } else {
                // Until the process takes the request, nothing ran there: one that does not answer (stopped
                // with SIGSTOP, stuck) leaves the command to this process instead of holding it up.
                switch await connection.nextEvent(within: acceptTimeout) {
                case .received(let received):
                    event = received
                case .unreadable:
                    return .unavailable(reason: "The background process sent an answer that could not be read.")
                case .timedOut:
                    return .unavailable(reason: "The background process did not take the command within \(acceptTimeout).")
                }
            }
            switch event {
            case nil:
                guard wasAccepted else {
                    return .unavailable(reason: "The background process closed the connection before taking the command.")
                }
                #log(.error, "The background process closed the connection before the command finished")
                throw DeviceUseError(.resultUnknown, Self.resultUnknownMessage)
            case .accepted:
                wasAccepted = true
            case .output(.standardOutput, let line):
                streams.standardOutput(line)
            case .output(.standardError, let line):
                streams.standardError(line)
            case .finished(let exitCode):
                return .finished(exitCode: exitCode)
            case .rejected(let reason):
                return .unavailable(reason: reason)
            case .status:
                continue
            }
        }
    }

    /// A connection to the background process, started first when nothing answers. Only one client at a
    /// time starts it: the others wait on the lock file and then find it running.
    private func connect() async throws -> DaemonConnection {
        if let connection = try? DaemonConnection.open(socketURL: files.socketURL) {
            return connection
        }
        let lock = try await FileLock.acquire(url: files.lockURL, timeout: startTimeout + .seconds(1))
        defer { lock.unlock() }
        if let connection = try? DaemonConnection.open(socketURL: files.socketURL) {
            return connection
        }
        // Nothing answers, so a socket file left here is stale: a background process that crashed or was
        // killed. Its pid file goes too; a live but stuck process keeps its own files only while it can.
        unlink(files.socketURL.path(percentEncoded: false))
        unlink(files.processIdentifierURL.path(percentEncoded: false))
        #log(.info, "Starting the background process for \(files.identity.executablePath, privacy: .public)")
        try startDaemon(files)
        let deadline = ContinuousClock.now + startTimeout
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            if let connection = try? DaemonConnection.open(socketURL: files.socketURL) {
                return connection
            }
        }
        throw DaemonError("The background process did not start within \(startTimeout); its log is \(files.logURL.path(percentEncoded: false)).")
    }

    /// Spawns `device-use daemon serve` detached from the caller: its own session, in the root folder,
    /// standard input from `/dev/null`, output appended to the log, and no other file descriptor of the
    /// caller's. An inherited
    /// pipe would keep whoever reads the client's output waiting until the background process exits.
    static func spawnDaemon(executablePath: String, files: DaemonFiles) throws {
        var attributes: posix_spawnattr_t? = nil
        var fileActions: posix_spawn_file_actions_t? = nil
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&fileActions)
        defer {
            posix_spawnattr_destroy(&attributes)
            posix_spawn_file_actions_destroy(&fileActions)
        }
        // Every signal back to its default action and none blocked: a client started from a shell or agent
        // that ignores SIGTERM would otherwise hand that on, and `daemon stop` could not end the process.
        var defaultActionSignals: sigset_t = ~0
        var blockedSignals: sigset_t = 0
        posix_spawnattr_setsigdefault(&attributes, &defaultActionSignals)
        posix_spawnattr_setsigmask(&attributes, &blockedSignals)
        posix_spawnattr_setflags(
            &attributes,
            Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawn_file_actions_addopen(&fileActions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&fileActions, 1, files.logURL.path(percentEncoded: false), O_WRONLY | O_CREAT | O_APPEND, 0o600)
        posix_spawn_file_actions_adddup2(&fileActions, 1, 2)
        // Paths come with each request; staying in the client's folder would only keep its volume busy.
        posix_spawn_file_actions_addchdir_np(&fileActions, "/")
        let argumentStrings = [executablePath, "daemon", "serve"]
        var arguments: [UnsafeMutablePointer<CChar>?] = argumentStrings.map { strdup($0) } + [nil]
        defer {
            for argument in arguments {
                free(argument)
            }
        }
        var processIdentifier: pid_t = 0
        let result = posix_spawn(&processIdentifier, executablePath, &fileActions, &attributes, &arguments, environ)
        guard result == 0 else {
            throw DaemonError.systemCall("Starting \(executablePath) daemon serve", errorNumber: result)
        }
    }
}

/// An exclusive `flock` on a file, held until ``unlock()``.
struct FileLock {
    private let fileDescriptor: Int32

    /// Waits until no other process or client holds the lock on `url`, creating the file if needed. It
    /// polls instead of blocking in `flock`, which would hold a thread of the concurrency pool that the
    /// waiting may itself depend on.
    static func acquire(url: URL, timeout: Duration) async throws -> FileLock {
        let path = url.path(percentEncoded: false)
        let fileDescriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fileDescriptor >= 0 else {
            throw DaemonError.systemCall("Opening \(path)")
        }
        let deadline = ContinuousClock.now + timeout
        while flock(fileDescriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR, ContinuousClock.now < deadline else {
                let error = errno == EWOULDBLOCK
                    ? DaemonError("Another client held \(path) for longer than \(timeout).")
                    : DaemonError.systemCall("Locking \(path)")
                close(fileDescriptor)
                throw error
            }
            do {
                try await Task.sleep(for: .milliseconds(20))
            } catch {
                close(fileDescriptor)
                throw error
            }
        }
        return FileLock(fileDescriptor: fileDescriptor)
    }

    func unlock() {
        flock(fileDescriptor, LOCK_UN)
        close(fileDescriptor)
    }
}
