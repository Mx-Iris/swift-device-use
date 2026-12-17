import Darwin
import Foundation

/// A background process `daemon stop` stopped.
struct StoppedDaemon: Encodable, Equatable, Sendable {
    var processIdentifier: Int32
    /// It had not ended when the timeout passed after it was asked to stop, so it was killed.
    var killed: Bool
}

/// Finds, describes and stops the background processes whose files are in a folder.
enum DaemonManagement {
    /// The sockets in `folder` with their digests: `<digest>.sock`, and `<digest>.<pid>.draining.sock` of a
    /// process finishing its commands before it exits.
    static func sockets(in folder: URL) -> [(digest: String, url: URL)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names
            .filter { name in name.hasSuffix(".sock") }
            .sorted()
            .map { name in (String(name.prefix { $0 != "." }), folder.appending(path: name)) }
    }

    /// The status of every background process in `folder` that answers, oldest first. A socket nothing
    /// answers at within two seconds is skipped: it is left over from a process that died, or its process
    /// does not answer (stopped with SIGSTOP, or stuck).
    static func statuses(in folder: URL) async -> [DaemonStatus] {
        var statuses: [DaemonStatus] = []
        for socket in sockets(in: folder) {
            if let status = await status(at: socket.url) {
                statuses.append(status)
            }
        }
        return statuses.sorted { first, second in first.startDate < second.startDate }
    }

    /// Stops the background process of `digest` in `folder`, or every one when `digest` is `nil`, and
    /// returns those that were running.
    ///
    /// Each is asked to stop, which cancels a running command and removes its files; one whose process has
    /// not ended `timeout` after that (a command that does not respond to cancelling, such as a `devicectl`
    /// install) is killed. Only a process that answered just before is killed, so its identifier is its own.
    static func stop(
        in folder: URL,
        digest: String?,
        timeout: Duration = .seconds(5),
        processIsRunning: @Sendable (Int32) async -> Bool = { processIdentifier in DaemonManagement.isRunning(processIdentifier) },
        kill terminate: (Int32) -> Void = { processIdentifier in Darwin.kill(processIdentifier, SIGKILL) }
    ) async -> [StoppedDaemon] {
        var stopped: [StoppedDaemon] = []
        for socket in sockets(in: folder) where digest == nil || socket.digest == digest {
            guard let runningStatus = await status(at: socket.url) else {
                continue
            }
            let processIdentifier = runningStatus.processIdentifier
            if let connection = try? DaemonConnection.open(socketURL: socket.url) {
                try? connection.send(.stop)
                _ = await nextEvent(of: connection, within: timeout)
                connection.close()
            }
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline, await processIsRunning(processIdentifier) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            var killed = false
            if await processIsRunning(processIdentifier) {
                terminate(processIdentifier)
                killed = true
            }
            stopped.append(StoppedDaemon(processIdentifier: runningStatus.processIdentifier, killed: killed))
        }
        return stopped
    }

    /// What the background process listening at `socketURL` says about itself; `nil` when nothing answers
    /// within `timeout`.
    static func status(at socketURL: URL, timeout: Duration = .seconds(2)) async -> DaemonStatus? {
        guard let connection = try? DaemonConnection.open(socketURL: socketURL) else {
            return nil
        }
        defer { connection.close() }
        guard (try? connection.send(.status)) != nil,
              case .status(let status)? = await nextEvent(of: connection, within: timeout)
        else {
            return nil
        }
        return status
    }

    /// The next event on `connection`; `nil` when there is none within `timeout`, or it cannot be read.
    private static func nextEvent(of connection: DaemonConnection, within timeout: Duration) async -> DaemonEvent? {
        await withTaskGroup(of: DaemonEvent?.self) { group in
            group.addTask {
                try? await connection.nextEvent()
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Whether a process with `processIdentifier` exists.
    static func isRunning(_ processIdentifier: Int32) -> Bool {
        Darwin.kill(processIdentifier, 0) == 0 || errno == EPERM
    }

    /// One line describing `status` at `now`, such as `pid 48211, device-use 0.11.0 at /usr/local/bin/device-use,
    /// running 23 minutes, idle 2 minutes; sessions: Lab iPhone`.
    static func humanReadable(_ status: DaemonStatus, now: Date = Date()) -> String {
        let running = spokenDuration(now.timeIntervalSince(status.startDate))
        let activity = status.runningRequestCount > 0
            ? "running \(status.runningRequestCount == 1 ? "a command" : "\(status.runningRequestCount) commands")"
            : "idle \(spokenDuration(now.timeIntervalSince(status.lastRequestEndDate ?? status.startDate)))"
        let sessions = status.devices.isEmpty ? "no sessions" : "sessions: \(status.devices.joined(separator: ", "))"
        let stopping = status.stopping ? ", exiting once its commands end" : ""
        return "pid \(status.processIdentifier), device-use \(status.version) at \(status.executablePath), running \(running), \(activity)\(stopping); \(sessions)"
    }

    /// `seconds` in whole seconds, minutes or hours, such as `40 seconds` or `1 minute`.
    static func spokenDuration(_ seconds: TimeInterval) -> String {
        let wholeSeconds = max(0, Int(seconds))
        let (amount, unit) = switch wholeSeconds {
        case ..<60: (wholeSeconds, "second")
        case ..<3600: (wholeSeconds / 60, "minute")
        default: (wholeSeconds / 3600, "hour")
        }
        return "\(amount) \(unit)\(amount == 1 ? "" : "s")"
    }
}
