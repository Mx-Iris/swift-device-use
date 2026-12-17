import ArgumentParser
import DeviceUse
import Foundation

/// `device-use daemon`: the background process that keeps one connection per device for every command.
struct DaemonCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "daemon",
        abstract: "Manage the background process that keeps the connection to each device between commands.",
        shouldDisplay: false,
        subcommands: [DaemonServeCommand.self])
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
