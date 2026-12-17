import ArgumentParser
import DeviceUse
import Foundation
import Synchronization
import Testing
@testable import DeviceUseCommand

/// Starts an in-process server when a client asks for the background process, and counts how often.
final class InProcessDaemonStarter: Sendable {
    private let handler: any DaemonRunHandling
    private let starts = Mutex(0)
    private let servers = Mutex<[DaemonServer]>([])
    private let serveErrors = Mutex<[String]>([])

    /// What `serve()` threw, for a test that finds the server never answered.
    var errors: [String] {
        serveErrors.withLock { $0 }
    }

    init(handler: any DaemonRunHandling) {
        self.handler = handler
    }

    var startCount: Int {
        starts.withLock { $0 }
    }

    func start(_ files: DaemonFiles) throws {
        starts.withLock { $0 += 1 }
        let server = DaemonServer(files: files, runHandler: handler)
        servers.withLock { $0.append(server) }
        Task { [self] in
            // Starting takes a moment, as spawning a process does, so a second client has to wait for it.
            try? await Task.sleep(for: .milliseconds(100))
            do {
                try await server.serve()
            } catch {
                self.serveErrors.withLock { $0.append(String(describing: error)) }
            }
        }
    }

    func stopAll() async {
        for server in servers.withLock({ $0 }) {
            await server.stop()
        }
    }
}

@Suite("Background process client")
struct DaemonClientTests {
    private func request(digest: String = TemporaryDaemonFolder.testIdentity.digest) -> DaemonRunRequest {
        DaemonRunRequest(arguments: ["tap", "1", "2"], workingDirectory: "/tmp", standardInput: nil, clientDigest: digest)
    }

    private static var silentStreams: OutputStreams { OutputStreams(standardOutput: { _ in }, standardError: { _ in }) }

    /// A listener at `folder`'s socket that reads each request and answers it with `answer`, then closes.
    private func answeringListener(
        in folder: TemporaryDaemonFolder, answer: [DaemonEvent]
    ) throws -> (listener: DaemonListener, answering: Task<Void, Never>) {
        let listener = try DaemonListener(socketURL: folder.files.socketURL)
        let answering = Task {
            for await channel in listener.connections {
                _ = await channel.nextLine()
                for event in answer {
                    try? channel.write(event)
                }
                channel.close()
            }
        }
        return (listener, answering)
    }

    @Test("a background process that closes the connection before taking the request leaves the command to the client")
    func aConnectionClosedBeforeTheRequestWasTakenFallsBack() async throws {
        let folder = try TemporaryDaemonFolder()
        let (listener, answering) = try answeringListener(in: folder, answer: [])
        let client = DaemonClient(
            files: folder.files, startDaemon: { _ in Issue.record("Nothing should start") }, startTimeout: RunningDaemonServer.patience)

        let outcome = try await client.run(request(), streams: Self.silentStreams)
        listener.close()
        await answering.value

        guard case .unavailable = outcome else {
            Issue.record("Expected the client to run the command itself, got \(outcome)")
            return
        }
    }

    @Test("a background process that never takes the request leaves the command to the client after a while")
    func aBackgroundProcessThatNeverTakesTheRequestFallsBack() async throws {
        let folder = try TemporaryDaemonFolder()
        // Accepts connections and never answers, as a process stopped with SIGSTOP does.
        let listener = try DaemonListener(socketURL: folder.files.socketURL)
        let holding = Task {
            var channels: [DaemonChannel] = []
            for await channel in listener.connections {
                channels.append(channel)
            }
            for channel in channels {
                channel.close()
            }
        }
        let client = DaemonClient(
            files: folder.files, startDaemon: { _ in Issue.record("Nothing should start") },
            startTimeout: RunningDaemonServer.patience, acceptTimeout: .milliseconds(200))
        let runRequest = request()

        let outcome = await withTaskGroup(of: DaemonClient.Outcome?.self) { group in
            group.addTask {
                try? await client.run(runRequest, streams: Self.silentStreams)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(10))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        listener.close()
        await holding.value

        guard case .unavailable? = outcome else {
            Issue.record("Expected the client to run the command itself, got \(String(describing: outcome))")
            return
        }
    }

    @Test("a background process that goes away after taking the request leaves the result unknown")
    func aConnectionClosedAfterTheRequestWasTakenIsResultUnknown() async throws {
        let folder = try TemporaryDaemonFolder()
        let (listener, answering) = try answeringListener(in: folder, answer: [.accepted])
        let client = DaemonClient(
            files: folder.files, startDaemon: { _ in Issue.record("Nothing should start") }, startTimeout: RunningDaemonServer.patience)

        await #expect(throws: DeviceUseError.self) {
            _ = try await client.run(request(), streams: Self.silentStreams)
        }
        listener.close()
        await answering.value
    }

    @Test("the background process starts in the root folder, so it holds no volume the client was in")
    func theBackgroundProcessStartsInTheRootFolder() async throws {
        let folder = try TemporaryDaemonFolder()
        // Stands in for device-use: writes the folder it started in, whatever its arguments.
        let scriptURL = folder.files.folder.appending(path: "print-folder")
        let outputPath = folder.files.folder.appending(path: "started-in").path(percentEncoded: false)
        try Data("#!/bin/sh\npwd > '\(outputPath)'\n".utf8).write(to: scriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path(percentEncoded: false))

        try DaemonClient.spawnDaemon(executablePath: scriptURL.path(percentEncoded: false), files: folder.files)

        let deadline = ContinuousClock.now + RunningDaemonServer.patience
        while !FileManager.default.fileExists(atPath: outputPath), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(50))
        let startedIn = try String(contentsOfFile: outputPath, encoding: .utf8)
        #expect(startedIn == "/\n")
    }

    @Test("the first command starts the background process and the second reuses it")
    func theFirstCommandStartsTheDaemonAndTheSecondReusesIt() async throws {
        let folder = try TemporaryDaemonFolder()
        let starter = InProcessDaemonStarter(handler: ScriptedRunHandler(outputLines: ["Tapped"], exitCode: 0))
        let client = DaemonClient(files: folder.files, startDaemon: starter.start, startTimeout: RunningDaemonServer.patience)
        let recorded = RecordedStreams()

        let first = try await client.run(request(), streams: recorded.streams)
        let second = try await client.run(request(), streams: recorded.streams)

        #expect(first == .finished(exitCode: 0), "serve() threw \(starter.errors)")
        #expect(second == .finished(exitCode: 0))
        #expect(starter.startCount == 1)
        #expect(recorded.standardOutput == ["Tapped", "Tapped"])
        await starter.stopAll()
    }

    @Test("two clients that find no background process at once start only one")
    func twoClientsStartingAtOnceStartOneDaemon() async throws {
        let folder = try TemporaryDaemonFolder()
        let starter = InProcessDaemonStarter(handler: ScriptedRunHandler(exitCode: 0))
        let client = DaemonClient(files: folder.files, startDaemon: starter.start, startTimeout: RunningDaemonServer.patience)

        async let first = client.run(request(), streams: RecordedStreams().streams)
        async let second = client.run(request(), streams: RecordedStreams().streams)
        let outcomes = try await [first, second]

        #expect(outcomes == [.finished(exitCode: 0), .finished(exitCode: 0)])
        #expect(starter.startCount == 1)
        await starter.stopAll()
    }

    @Test("when the background process cannot start or never answers, the request is reported unavailable and nothing ran")
    func anUnreachableDaemonIsReportedUnavailable() async throws {
        let folder = try TemporaryDaemonFolder()
        let failing = DaemonClient(files: folder.files, startDaemon: { _ in throw DaemonError("spawn refused") })
        var silent = DaemonClient(files: folder.files, startDaemon: { _ in })
        silent.startTimeout = .milliseconds(200)

        let refused = try await failing.run(request(), streams: RecordedStreams().streams)
        let timedOut = try await silent.run(request(), streams: RecordedStreams().streams)

        #expect(refused == .unavailable(reason: "spawn refused"))
        guard case .unavailable(let reason) = timedOut else {
            Issue.record("Expected the request to be unavailable, got \(timedOut)")
            return
        }
        #expect(reason.contains("did not start"))
        #expect(CommandRouting.fallbackNotice(reason: "spawn refused")
            == "device-use: the background process is unavailable (spawn refused); running this command on its own.")
    }

    @Test("a connection lost after the request reports resultUnknown and the request is not sent again")
    func aConnectionLostAfterTheRequestReportsResultUnknownAndIsNotRetried() async throws {
        let folder = try TemporaryDaemonFolder()
        let listener = try DaemonListener(socketURL: folder.files.socketURL)
        let receivedRequests = Mutex(0)
        let accepting = Task {
            for await channel in listener.connections {
                if await channel.nextLine() != nil {
                    receivedRequests.withLock { $0 += 1 }
                }
                try? channel.write(DaemonEvent.accepted)
                try? channel.write(DaemonEvent.output(stream: .standardOutput, line: "partly done"))
                channel.close()
            }
        }
        let client = DaemonClient(files: folder.files, startDaemon: { _ in Issue.record("Nothing should be started") })
        let recorded = RecordedStreams()

        await #expect {
            try await client.run(request(), streams: recorded.streams)
        } throws: { error in
            DeviceUseError.Code.resultUnknown ~= error
        }

        #expect(receivedRequests.withLock { $0 } == 1)
        #expect(recorded.standardOutput == ["partly done"])
        listener.close()
        await accepting.value
    }

    @Test("a request from another executable is rejected, so the client runs the command itself")
    func aDifferentExecutableGetsItsOwnDaemon() async throws {
        let folder = try TemporaryDaemonFolder()
        let running = try await RunningDaemonServer.start(in: folder, handler: ScriptedRunHandler())
        let otherIdentity = DaemonIdentity(version: "0.0.0-test", executablePath: "/other/device-use", modificationDate: .distantPast)
        let client = DaemonClient(files: folder.files, startDaemon: { _ in })

        let outcome = try await client.run(request(digest: otherIdentity.digest), streams: RecordedStreams().streams)

        guard case .unavailable(let reason) = outcome else {
            Issue.record("Expected a rejection, got \(outcome)")
            return
        }
        #expect(reason.contains("/test/device-use"))
        #expect(DaemonFiles(folder: folder.files.folder, identity: otherIdentity).socketURL != folder.files.socketURL)
        try await running.stopAndWait()
    }
}

@Suite("Where commands run")
struct CommandRoutingTests {
    private func command(_ arguments: [String]) throws -> any ParsableCommand {
        try DeviceUseCommandLine.parseAsRoot(arguments)
    }

    @Test("input, screen and script commands go to the background process; devices, daemon and help stay here")
    func inputAndScreenCommandsUseTheDaemon() throws {
        for arguments in [["tap", "1", "2"], ["screenshot", "/tmp/screen.png"], ["find-text"], ["run", "-"], ["launch", "com.example.app"]] {
            #expect(CommandRouting.usesDaemon(try command(arguments), environment: [:]), "\(arguments)")
        }
        for arguments in [["devices"], ["daemon", "serve"]] {
            #expect(!CommandRouting.usesDaemon(try command(arguments), environment: [:]), "\(arguments)")
        }
    }

    @Test("DEVICE_USE_NO_DAEMON set to anything but empty or 0 keeps every command in its own process")
    func noDaemonEnvironmentVariableRunsInProcess() throws {
        let tap = try command(["tap", "1", "2"])

        #expect(!CommandRouting.usesDaemon(tap, environment: ["DEVICE_USE_NO_DAEMON": "1"]))
        #expect(!CommandRouting.usesDaemon(tap, environment: ["DEVICE_USE_NO_DAEMON": "yes"]))
        #expect(CommandRouting.usesDaemon(tap, environment: ["DEVICE_USE_NO_DAEMON": "0"]))
        #expect(CommandRouting.usesDaemon(tap, environment: ["DEVICE_USE_NO_DAEMON": ""]))
    }

    @Test("usage errors are found while parsing here, before anything is routed")
    func usageErrorsStayLocalWithExitStatus64() {
        for arguments in [["tap"], ["tap", "1", "2", "--orientation", "face-up"], ["run", "/no/such/script", "--screenshot-each", "/no/such/folder"]] {
            do {
                _ = try DeviceUseCommandLine.parseAsRoot(arguments)
                Issue.record("\(arguments) parsed")
            } catch {
                #expect(DeviceUseCommandLine.exitCode(for: error) == .validationFailure, "\(arguments)")
            }
        }
    }

    @Test("the client reads standard input only for the commands that take it")
    func standardInputIsReadOnlyWhenTheCommandTakesIt() throws {
        #expect(CommandRouting.readsStandardInput(try command(["paste", "--stdin"])))
        #expect(CommandRouting.readsStandardInput(try command(["type", "--stdin"])))
        #expect(CommandRouting.readsStandardInput(try command(["run"])))
        #expect(CommandRouting.readsStandardInput(try command(["run", "-"])))
        #expect(!CommandRouting.readsStandardInput(try command(["paste", "hello"])))
        #expect(!CommandRouting.readsStandardInput(try command(["tap", "1", "2"])))
    }

    @Test("a failure the client reports itself follows --json")
    func clientFailuresFollowJSON() throws {
        #expect(CommandRouting.writesJSON(try command(["tap", "1", "2", "--json"])))
        #expect(CommandRouting.writesJSON(try command(["run", "--json"])))
        #expect(!CommandRouting.writesJSON(try command(["tap", "1", "2"])))
    }
}
