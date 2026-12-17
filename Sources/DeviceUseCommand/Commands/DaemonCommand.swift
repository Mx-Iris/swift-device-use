import ArgumentParser
import DeviceUse
import Foundation

/// `device-use daemon`: the background process that keeps one connection per device for every command.
struct DaemonCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "daemon",
        abstract: "Look at or stop the background process that keeps the connection to each device between commands.",
        discussion: """
            The first command that sends input or reads the screen starts a background process for the \
            device-use executable it runs, and every command after it runs there, on one connection per \
            device. It exits ten minutes after its last command, and when a device connection goes stale \
            (the next command then starts a new one). Set DEVICE_USE_NO_DAEMON=1 to run every command in \
            its own process instead.
            """,
        subcommands: [DaemonStatusCommand.self, DaemonStopCommand.self, DaemonServeCommand.self])
}

/// What `daemon status --json` reports.
struct DaemonStatusResult: Encodable {
    var processes: [DaemonStatus]
}

/// `device-use daemon status`: the background processes running for this user.
struct DaemonStatusCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "List the background processes running for this user: which device-use each runs, for how long, and the devices it holds a connection to.")

    @Flag(help: "Print the result as a JSON object.")
    var json = false

    /// What the command prints for `statuses`, one line per background process.
    static func report(for statuses: [DaemonStatus], now: Date = Date()) -> String {
        guard !statuses.isEmpty else {
            return "No background process is running."
        }
        return statuses.map { status in DaemonManagement.humanReadable(status, now: now) }.joined(separator: "\n")
    }

    func run() async throws {
        let statuses = await DaemonManagement.statuses(in: try DaemonFiles.preparedFolder())
        OutputStreams.process.standardOutput(CommandOutput.render(
            success: DaemonStatusResult(processes: statuses), humanReadable: Self.report(for: statuses), json: json))
    }
}

/// What `daemon stop --json` reports.
struct DaemonStopResult: Encodable {
    var stopped: [StoppedDaemon]
}

/// `device-use daemon stop`: stops the background process of this executable, or every one.
struct DaemonStopCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "stop",
        abstract: "Stop the background process of this device-use executable; a command running in it is cancelled. The next command starts a new one.")

    @Flag(help: "Stop the background processes of every device-use executable, not only this one.")
    var all = false

    @Flag(help: "Print the result as a JSON object.")
    var json = false

    /// What the command prints for the background processes it stopped.
    static func report(forStopped stopped: [StoppedDaemon]) -> String {
        guard !stopped.isEmpty else {
            return "No background process is running."
        }
        return stopped.map { daemon in
            daemon.killed
                ? "Killed the background process \(daemon.processIdentifier): it had not ended 5 seconds after it was asked to stop."
                : "Stopped the background process \(daemon.processIdentifier)."
        }.joined(separator: "\n")
    }

    func run() async throws {
        let folder = try DaemonFiles.preparedFolder()
        let digest = all ? nil : try DaemonIdentity.current(version: DeviceUseCommandLine.configuration.version).digest
        let stopped = await DaemonManagement.stop(in: folder, digest: digest)
        OutputStreams.process.standardOutput(CommandOutput.render(
            success: DaemonStopResult(stopped: stopped), humanReadable: Self.report(forStopped: stopped), json: json))
    }
}

/// `device-use daemon serve`: the background process itself. The first command that needs it starts it;
/// nobody types this.
struct DaemonServeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "serve",
        abstract: "Run the background process in the foreground. Commands start it on their own.",
        shouldDisplay: false)

    @Option(
        parsing: .unconditional,
        help: ArgumentHelp("Exit this many seconds after the last command ended; 0 never exits.", valueName: "seconds"))
    var idleTimeout: Double = 600

    func validate() throws {
        if idleTimeout != 0 {
            _ = try secondsDuration(idleTimeout, optionName: "--idle-timeout")
        }
    }

    func run() async throws {
        let identity = try DaemonIdentity.current(version: DeviceUseCommandLine.configuration.version)
        let files = DaemonFiles(folder: try DaemonFiles.preparedFolder(), identity: identity)
        let server = DaemonServer(
            files: files,
            runHandler: DaemonRequestRunner(sessionPool: .live()),
            idleTimeout: idleTimeout == 0 ? nil : .seconds(idleTimeout))
        // SIGTERM (daemon stop, logout) and SIGINT (Ctrl-C in the foreground) stop the server the orderly
        // way: the running command is cancelled, lifts any finger it held, and the files are removed.
        let signalSources = [SIGTERM, SIGINT].map { signalNumber in
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global())
            source.setEventHandler {
                Task { await server.stop() }
            }
            source.resume()
            return source
        }
        defer {
            for source in signalSources {
                source.cancel()
            }
        }
        try await server.serve()
    }
}
