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

    func run() async throws {
        let identity = try DaemonIdentity.current(version: DeviceUseCommandLine.configuration.version)
        let files = DaemonFiles(folder: try DaemonFiles.preparedFolder(), identity: identity)
        let server = DaemonServer(files: files, runHandler: DaemonRequestRunner(sessionPool: .live()))
        try await server.serve()
    }
}
