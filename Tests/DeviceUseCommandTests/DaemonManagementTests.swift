import Darwin
import Foundation
import Synchronization
import Testing
@testable import DeviceUseCommand

@Suite("daemon status and daemon stop")
struct DaemonManagementTests {
    private static let otherIdentity = DaemonIdentity(
        version: "0.0.0-test", executablePath: "/other/device-use", modificationDate: Date(timeIntervalSince1970: 0))

    /// Starts a server for `identity` in `folder`, as a second executable's background process would be.
    private func startServer(in folder: TemporaryDaemonFolder, identity: DaemonIdentity, devices: [String] = []) async throws -> (DaemonServer, Task<Void, any Error>) {
        let files = DaemonFiles(folder: folder.files.folder, identity: identity)
        let server = DaemonServer(files: files, runHandler: ScriptedRunHandler(devices: devices), idleTimeout: nil)
        let serving = Task { try await server.serve() }
        let deadline = ContinuousClock.now + RunningDaemonServer.patience
        while await DaemonManagement.status(at: files.socketURL) == nil {
            guard ContinuousClock.now < deadline else {
                throw DaemonError("The test server did not start.")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        return (server, serving)
    }

    @Test("status lists every background process of this user that answers, and skips a socket left by one that died")
    func statusListsEveryRunningDaemonOfThisUser() async throws {
        let folder = try TemporaryDaemonFolder()
        let (first, firstServing) = try await startServer(in: folder, identity: TemporaryDaemonFolder.testIdentity, devices: ["Lab iPhone"])
        let (second, secondServing) = try await startServer(in: folder, identity: Self.otherIdentity)
        try Data().write(to: folder.files.folder.appending(path: "deadbeefdeadbeef.sock"))

        let statuses = await DaemonManagement.statuses(in: folder.files.folder)

        #expect(statuses.map(\.executablePath).sorted() == ["/other/device-use", "/test/device-use"])
        #expect(statuses.first { $0.executablePath == "/test/device-use" }?.devices == ["Lab iPhone"])
        await first.stop()
        await second.stop()
        try await firstServing.value
        try await secondServing.value
    }

    @Test("status with --json gives each process's identifier, version, executable and sessions")
    func statusJSONHasTheProcessVersionAndSessions() throws {
        let status = DaemonStatus(
            processIdentifier: 48211, version: "0.11.0", executablePath: "/usr/local/bin/device-use",
            startDate: Date(timeIntervalSince1970: 1_000), lastRequestEndDate: nil, runningRequestCount: 0,
            devices: ["Lab iPhone"])

        let line = CommandOutput.render(success: DaemonStatusResult(processes: [status]), humanReadable: "", json: true)

        let envelope = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        let data = try #require(envelope["data"] as? [String: Any])
        let process = try #require((data["processes"] as? [[String: Any]])?.first)
        #expect(process["processIdentifier"] as? Int == 48211)
        #expect(process["version"] as? String == "0.11.0")
        #expect(process["executablePath"] as? String == "/usr/local/bin/device-use")
        #expect(process["devices"] as? [String] == ["Lab iPhone"])
        // Dates a caller can read, not seconds since 2001.
        #expect(process["startDate"] as? String == "1970-01-01T00:16:40Z")
    }

    @Test("a status line says what runs, for how long, whether it is idle and which devices it holds")
    func statusLinesReadNaturally() {
        let now = Date(timeIntervalSince1970: 10_000)
        let idle = DaemonStatus(
            processIdentifier: 48211, version: "0.11.0", executablePath: "/usr/local/bin/device-use",
            startDate: now.addingTimeInterval(-23 * 60), lastRequestEndDate: now.addingTimeInterval(-61), runningRequestCount: 0,
            devices: ["Lab iPhone", "Lab iPad"])
        let busy = DaemonStatus(
            processIdentifier: 7, version: "0.11.0", executablePath: "/a/device-use",
            startDate: now.addingTimeInterval(-40), lastRequestEndDate: nil, runningRequestCount: 1, devices: [])

        #expect(DaemonStatusCommand.report(for: [idle, busy], now: now) == """
            pid 48211, device-use 0.11.0 at /usr/local/bin/device-use, running 23 minutes, idle 1 minute; sessions: Lab iPhone, Lab iPad
            pid 7, device-use 0.11.0 at /a/device-use, running 40 seconds, running a command; no sessions
            """)
        #expect(DaemonStatusCommand.report(for: []) == "No background process is running.")
    }

    @Test("stop stops this executable's background process and leaves another executable's running")
    func stopStopsThisExecutablesDaemon() async throws {
        let folder = try TemporaryDaemonFolder()
        let (_, firstServing) = try await startServer(in: folder, identity: TemporaryDaemonFolder.testIdentity)
        let (second, secondServing) = try await startServer(in: folder, identity: Self.otherIdentity)
        let terminated = Mutex<[Int32]>([])

        let stopped = await DaemonManagement.stop(
            in: folder.files.folder, digest: TemporaryDaemonFolder.testIdentity.digest,
            terminate: { processIdentifier in terminated.withLock { $0.append(processIdentifier) } })
        try await firstServing.value

        #expect(stopped == [getpid()])
        #expect(terminated.withLock { $0 }.isEmpty)
        #expect(await DaemonManagement.status(at: DaemonFiles(folder: folder.files.folder, identity: Self.otherIdentity).socketURL) != nil)
        await second.stop()
        try await secondServing.value
    }

    @Test("stop --all stops every background process")
    func stopAllStopsEveryDaemon() async throws {
        let folder = try TemporaryDaemonFolder()
        let (_, firstServing) = try await startServer(in: folder, identity: TemporaryDaemonFolder.testIdentity)
        let (_, secondServing) = try await startServer(in: folder, identity: Self.otherIdentity)

        let stopped = await DaemonManagement.stop(in: folder.files.folder, digest: nil, terminate: { _ in Issue.record("Nothing should need SIGTERM") })
        try await firstServing.value
        try await secondServing.value

        #expect(stopped.count == 2)
        #expect(await DaemonManagement.statuses(in: folder.files.folder).isEmpty)
    }

    @Test("stop with nothing running says so")
    func stopWithNothingRunningSaysSo() async throws {
        let folder = try TemporaryDaemonFolder()

        let stopped = await DaemonManagement.stop(in: folder.files.folder, digest: nil, terminate: { _ in Issue.record("Nothing runs") })

        #expect(stopped.isEmpty)
        #expect(DaemonStopCommand.report(forStopped: stopped) == "No background process is running.")
        #expect(DaemonStopCommand.report(forStopped: [48211]) == "Stopped the background process 48211.")
    }
}
