import ArgumentParser
import Foundation
import Synchronization
import Testing
import DeviceUse
import TestingSupport
@testable import DeviceUseCommand

@Suite("run")
struct RunCommandTests {
    @Test("the help names every step a script accepts")
    func helpNamesEveryStep() {
        let helpWords = Set(RunCommand.configuration.discussion.split { separator in " ,`:\n".contains(separator) })
        for stepName in InputScript.stepNames {
            #expect(helpWords.contains(Substring(stepName)), "run --help does not mention \(stepName)")
        }
    }

    private func runCommand(_ arguments: [String] = []) throws -> RunCommand {
        try #require(try DeviceUseCommandLine.parseAsRoot(["run"] + arguments) as? RunCommand)
    }

    /// Runs `scriptText` on a recording session and returns the error `execute` threw, if any. By default
    /// `devicectl` reports a portrait interface to the steps that read coordinates with `--orientation auto`.
    private func execute(
        _ scriptText: String,
        arguments: [String] = [],
        transport: RecordingInputTransport,
        clock: ImmediateClock,
        devicectl: DevicectlClient = .reportingDisplay(),
        recorded: RecordedStreams
    ) async throws -> (any Error)? {
        let command = try runCommand(arguments)
        do {
            try await command.execute(
                scriptText: scriptText,
                startSession: { InputSession.recording(transport: transport, clock: clock, devicectl: devicectl) },
                clock: clock,
                streams: recorded.streams)
            return nil
        } catch {
            return error
        }
    }

    private func decodedJSONObject(_ line: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }

    /// The `error` object of the first JSON line `recorded` printed.
    private func errorObject(in recorded: RecordedStreams) throws -> [String: Any] {
        let line = try #require(recorded.standardOutput.first)
        return try #require(try decodedJSONObject(line)["error"] as? [String: Any])
    }

    @Test("run takes an optional script path plus --device and --json")
    func runParsesAScriptPathAndSessionOptions() throws {
        #expect(try runCommand().scriptPath == nil)
        #expect(try runCommand(["-"]).scriptPath == "-")

        let command = try runCommand(["steps.txt", "--device", "Lab iPhone", "--json"])
        #expect(command.scriptPath == "steps.txt")
        #expect(command.options.device == "Lab iPhone")
        #expect(command.options.json)
    }

    @Test("run reads the script from a file, and an unreadable file is a usage error")
    func runReadsTheScriptFromAFile() throws {
        let scriptURL = FileManager.default.temporaryDirectory
            .appending(path: "device-use-run-\(UUID().uuidString).txt")
        try "tap 1 2\nkey return\n".write(to: scriptURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: scriptURL) }

        #expect(try runCommand([scriptURL.path(percentEncoded: false)]).readScriptText() == "tap 1 2\nkey return\n")

        let missingPath = scriptURL.path(percentEncoded: false) + ".missing"
        let error = #expect(throws: ValidationError.self) {
            try runCommand([missingPath]).readScriptText()
        }
        #expect(error?.message.hasPrefix("Cannot read the script at \(missingPath)") == true)
        #expect(DeviceUseCommandLine.exitCode(for: try #require(error)) == .validationFailure)
    }

    @Test("a script error is a usage error, exits with status 64 and never connects")
    func scriptErrorsExitWith64BeforeConnecting() async throws {
        let command = try runCommand()
        var connectionAttempts = 0

        let error = await #expect(throws: ValidationError.self) {
            try await command.execute(
                scriptText: "tap 1 2\ntap 1",
                startSession: {
                    connectionAttempts += 1
                    throw DeviceUseError(.deviceNotFound, "The test did not expect a connection.")
                },
                clock: ImmediateClock(),
                streams: RecordedStreams().streams)
        }

        #expect(error?.message.hasPrefix("line 2: ") == true)
        #expect(DeviceUseCommandLine.exitCode(for: try #require(error)) == .validationFailure)
        #expect(connectionAttempts == 0)
    }

    @Test("a script without steps is a usage error")
    func anEmptyScriptIsAUsageError() async throws {
        let command = try runCommand()

        let error = await #expect(throws: ValidationError.self) {
            try await command.execute(
                scriptText: "# nothing yet\n\n",
                startSession: { throw DeviceUseError(.deviceNotFound, "The test did not expect a connection.") },
                clock: ImmediateClock(),
                streams: RecordedStreams().streams)
        }

        #expect(error?.message == "The script has no steps.")
    }

    @Test("without --json, each step prints one line as it finishes, then a summary")
    func humanOutputPrintsOneLinePerStepAndASummary() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recorded = RecordedStreams()

        let error = try await execute("tap 414 896\nwait 0.5", transport: transport, clock: clock, recorded: recorded)

        _ = transport.takeEvents()
        #expect(error == nil)
        #expect(recorded.standardOutput == [
            "line 1: Tapped pixel (414.0, 896.0)",
            "line 2: Waited 0.5 seconds",
            "Ran 2 steps on Test iPhone.",
        ])
        #expect(recorded.standardError.isEmpty)
    }

    @Test("with --json, success is one envelope listing every step")
    func jsonSuccessListsEveryStep() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recorded = RecordedStreams()

        let error = try await execute("tap 414 896\nwait 1.5", arguments: ["--json"], transport: transport, clock: clock, recorded: recorded)

        _ = transport.takeEvents()
        #expect(error == nil)
        #expect(recorded.standardOutput == [
            #"{"data":{"device":"Test iPhone","steps":[{"action":"tap","detail":"Tapped pixel (414.0, 896.0)","line":1},{"action":"wait","detail":"Waited 1.5 seconds","line":2}]},"ok":true}"#,
        ])
        #expect(recorded.standardError.isEmpty)
    }

    @Test("with --json, a failed step reports its line and how many steps completed")
    func jsonFailureCarriesLineAndCompletedSteps() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recorded = RecordedStreams()

        let error = try await execute("tap 414 896\ntap 9000 10\nkey return", arguments: ["--json"], transport: transport, clock: clock, recorded: recorded)

        _ = transport.takeEvents()
        #expect((error as? ExitCode) == .failure)
        #expect(recorded.standardOutput.count == 1)
        let envelope = try decodedJSONObject(try #require(recorded.standardOutput.first))
        #expect(envelope["ok"] as? Bool == false)
        #expect(envelope["data"] == nil)
        let failure = try #require(envelope["error"] as? [String: Any])
        #expect(failure["code"] as? String == "locationOutOfBounds")
        #expect(failure["line"] as? Int == 2)
        #expect(failure["completedSteps"] as? Int == 1)
        #expect((failure["message"] as? String)?.contains("pixel (9000.0, 10.0)") == true)
    }

    @Test("without --json, a failed step prints the steps before it, then the error with its line on standard error")
    func humanFailureNamesTheLineOnStandardError() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let recorded = RecordedStreams()

        let error = try await execute("tap 414 896\ntap 9000 10", transport: transport, clock: clock, recorded: recorded)

        _ = transport.takeEvents()
        #expect((error as? ExitCode) == .failure)
        #expect(recorded.standardOutput == ["line 1: Tapped pixel (414.0, 896.0)"])
        #expect(recorded.standardError == [
            "Error: line 2: pixel (9000.0, 10.0) is outside the 828 × 1792 pixel screen. (1 of 2 steps ran.)",
        ])
    }

    @Test("a failure to connect looks exactly like a single command's failure")
    func connectionFailureMatchesASingleCommand() async throws {
        let command = try runCommand(["--json"])
        let recorded = RecordedStreams()

        let error = await #expect(throws: ExitCode.self) {
            try await command.execute(
                scriptText: "tap 1 2",
                startSession: { throw DeviceUseError(.deviceNotFound, #"No physical device matches "Lab iPhone"."#) },
                clock: ImmediateClock(),
                streams: recorded.streams)
        }

        #expect(error == .failure)
        #expect(recorded.standardOutput == [
            #"{"error":{"code":"deviceNotFound","message":"No physical device matches \"Lab iPhone\"."},"ok":false}"#,
        ])
    }

    // MARK: - --screenshot on script lines

    @Test("a script step with --screenshot saves its screenshot after its delay and reports it in its result")
    func scriptStepSavesItsScreenshot() async throws {
        let folder = try TemporaryFolder()
        let firstPath = folder.path(of: "first.png")
        let secondPath = folder.path(of: "second.png")
        let pngData = DevicectlClient.pngSignature + Data([1, 2, 3])
        let script = "tap 414 896 --screenshot '\(firstPath)'\nkey return\ntap 414 896 --screenshot '\(secondPath)' --screenshot-delay 0"
        let plainScript = "tap 414 896\nkey return\ntap 414 896"
        let plainClock = ImmediateClock()
        let plainTransport = RecordingInputTransport(clock: plainClock)
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let jsonClock = ImmediateClock()
        let jsonTransport = RecordingInputTransport(clock: jsonClock)
        let plain = RecordedStreams()
        let humanReadable = RecordedStreams()
        let json = RecordedStreams()

        #expect(try await execute(plainScript, transport: plainTransport, clock: plainClock, recorded: plain) == nil)
        #expect(try await execute(
            script, transport: transport, clock: clock, devicectl: .capturingScreenshots(pngData), recorded: humanReadable) == nil)
        #expect(try await execute(
            script, arguments: ["--json"], transport: jsonTransport, clock: jsonClock,
            devicectl: .capturingScreenshots(pngData), recorded: json) == nil)

        _ = plainTransport.takeEvents()
        _ = transport.takeEvents()
        _ = jsonTransport.takeEvents()
        #expect(clock.elapsed == plainClock.elapsed + .milliseconds(500))
        #expect(try Data(contentsOf: URL(filePath: firstPath)) == pngData)
        #expect(try Data(contentsOf: URL(filePath: secondPath)) == pngData)
        #expect(humanReadable.standardOutput == [
            "line 1: Tapped pixel (414.0, 896.0). Saved the screenshot (828 × 1792 pixels) to \(firstPath)",
            "line 2: Pressed key return",
            "line 3: Tapped pixel (414.0, 896.0). Saved the screenshot (828 × 1792 pixels) to \(secondPath)",
            "Ran 3 steps on Test iPhone.",
        ])

        let envelope = try decodedJSONObject(try #require(json.standardOutput.first))
        let data = try #require(envelope["data"] as? [String: Any])
        let steps = try #require(data["steps"] as? [[String: Any]])
        #expect(steps.count == 3)
        let firstScreenshot = try #require(steps.first?["screenshot"] as? [String: Any])
        #expect(firstScreenshot["path"] as? String == firstPath)
        #expect(firstScreenshot["pixelWidth"] as? Int == 828)
        #expect(firstScreenshot["pixelHeight"] as? Int == 1792)
        #expect(steps[1]["screenshot"] == nil)
        #expect((steps[2]["screenshot"] as? [String: Any])?["path"] as? String == secondPath)
    }

    @Test("a script line whose screenshot folder is missing is a usage error naming that line, before connecting")
    func scriptChecksScreenshotFoldersBeforeConnecting() async throws {
        let command = try runCommand()
        var connectionAttempts = 0

        let error = await #expect(throws: ValidationError.self) {
            try await command.execute(
                scriptText: "tap 1 2\ntap 1 2 --screenshot /nonexistent-device-use-folder/a.png",
                startSession: {
                    connectionAttempts += 1
                    throw DeviceUseError(.deviceNotFound, "The test did not expect a connection.")
                },
                clock: ImmediateClock(),
                streams: RecordedStreams().streams)
        }

        #expect(error?.message.hasPrefix("line 2: ") == true)
        #expect(error?.message.contains("/nonexistent-device-use-folder/a.png") == true)
        #expect(DeviceUseCommandLine.exitCode(for: try #require(error)) == .validationFailure)
        #expect(connectionAttempts == 0)
    }

    @Test("a script step whose screenshot fails stops the run and says its input was delivered")
    func scriptScreenshotFailureSaysTheInputWasDelivered() async throws {
        let folder = try TemporaryFolder()
        // The tap reads the display before it acts; only the screenshot after it fails.
        let failingScreenshots = DevicectlClient { arguments, _ in
            guard arguments.starts(with: DevicectlClient.displaysCommand) else {
                throw DeviceUseError(.devicectlFailed, "devicectl could not capture the screen.")
            }
            return DevicectlFixtures.displayListDocument()
        }
        let script = "key return\ntap 414 896 --screenshot '\(folder.pngPath)'\nkey return"
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let humanReadable = RecordedStreams()
        let json = RecordedStreams()

        let humanError = try await execute(
            script, transport: transport, clock: clock, devicectl: failingScreenshots, recorded: humanReadable)
        let jsonError = try await execute(
            script, arguments: ["--json"], transport: transport, clock: clock, devicectl: failingScreenshots, recorded: json)

        _ = transport.takeEvents()
        #expect((humanError as? ExitCode) == .failure)
        #expect((jsonError as? ExitCode) == .failure)
        #expect(humanReadable.standardOutput == ["line 1: Pressed key return"])
        #expect(humanReadable.standardError == [
            "Error: line 2: Tapped pixel (414.0, 896.0), but the screenshot failed: devicectl could not capture the screen. (1 of 3 steps ran.)",
        ])
        let envelope = try decodedJSONObject(try #require(json.standardOutput.first))
        let failure = try #require(envelope["error"] as? [String: Any])
        #expect(failure["code"] as? String == "devicectlFailed")
        #expect(failure["inputDelivered"] as? Bool == true)
        #expect(failure["line"] as? Int == 2)
        #expect(failure["completedSteps"] as? Int == 1)
    }

    // MARK: - --screenshot-each and --screenshot-on-failure

    @Test("a missing --screenshot-each folder or --screenshot-on-failure folder is a usage error")
    func missingEachFolderIsAUsageError() {
        let eachError = #expect(throws: (any Error).self) {
            _ = try DeviceUseCommandLine.parseAsRoot(["run", "--screenshot-each", "/nonexistent-device-use-folder"])
        }
        let failureError = #expect(throws: (any Error).self) {
            _ = try DeviceUseCommandLine.parseAsRoot(["run", "--screenshot-on-failure", "/nonexistent-device-use-folder/failed.png"])
        }

        #expect(DeviceUseCommandLine.exitCode(for: eachError!) == .validationFailure)
        #expect(DeviceUseCommandLine.message(for: eachError!)
            == "The folder /nonexistent-device-use-folder for --screenshot-each does not exist.")
        #expect(DeviceUseCommandLine.exitCode(for: failureError!) == .validationFailure)
    }

    @Test("step screenshots are named by line number, padded to the last step's digits")
    func stepScreenshotsAreNamedByPaddedLineNumber() async throws {
        #expect(ScriptRunner.screenshotPath(in: "/tmp/trace", lineNumber: 3, lastLineNumber: 14) == "/tmp/trace/line-03.png")
        #expect(ScriptRunner.screenshotPath(in: "/tmp/trace", lineNumber: 3, lastLineNumber: 9) == "/tmp/trace/line-3.png")
        #expect(ScriptRunner.screenshotPath(in: "/tmp/trace", lineNumber: 7, lastLineNumber: 120, failed: true) == "/tmp/trace/line-007-failed.png")

        let folder = try TemporaryFolder()
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let script = "key return\n" + String(repeating: "# comment\n", count: 10) + "key return"

        let error = try await execute(
            script, arguments: ["--screenshot-each", folder.url.path(percentEncoded: false)], transport: transport, clock: clock,
            devicectl: .capturingScreenshots(), recorded: RecordedStreams())

        _ = transport.takeEvents()
        #expect(error == nil)
        #expect(FileManager.default.fileExists(atPath: folder.path(of: "line-01.png")))
        #expect(FileManager.default.fileExists(atPath: folder.path(of: "line-12.png")))
    }

    @Test("a step with its own --screenshot has that screenshot copied, not taken again")
    func lineWithOwnScreenshotIsCopiedNotRetaken() async throws {
        let folder = try TemporaryFolder()
        let ownPath = folder.path(of: "own.png")
        let pngData = DevicectlClient.pngSignature + Data([4, 5, 6])
        let devicectl = RecordingDevicectl.capturingScreenshots([Screenshot(pngRepresentation: pngData, pixelWidth: 828, pixelHeight: 1792)])
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)

        let error = try await execute(
            "tap 414 896 --screenshot '\(ownPath)'", arguments: ["--screenshot-each", folder.url.path(percentEncoded: false)],
            transport: transport, clock: clock, devicectl: devicectl.client, recorded: RecordedStreams())

        _ = transport.takeEvents()
        #expect(error == nil)
        #expect(devicectl.commandCount(startingWith: ["device", "capture", "screenshot"]) == 1)
        #expect(try Data(contentsOf: URL(filePath: folder.path(of: "line-1.png"))) == pngData)
    }

    @Test("a step that sends input is pictured half a second later; one that only reads the screen, at once; wait not at all")
    func stepScreenshotTiming() async throws {
        let folder = try TemporaryFolder()
        let plainClock = ImmediateClock()
        let plainTransport = RecordingInputTransport(clock: plainClock)
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = RecordingDevicectl.capturingScreenshots([
            Screenshot(pngRepresentation: DevicectlClient.pngSignature, pixelWidth: 828, pixelHeight: 1792),
        ])
        let script = "key return\nwait 1\nscreenshot '\(folder.path(of: "own.png"))'"

        #expect(try await execute(
            script, transport: plainTransport, clock: plainClock, devicectl: .capturingScreenshots(), recorded: RecordedStreams()) == nil)
        #expect(try await execute(
            script, arguments: ["--screenshot-each", folder.url.path(percentEncoded: false)], transport: transport, clock: clock,
            devicectl: devicectl.client, recorded: RecordedStreams()) == nil)

        _ = plainTransport.takeEvents()
        _ = transport.takeEvents()
        #expect(clock.elapsed == plainClock.elapsed + .milliseconds(500))
        #expect(FileManager.default.fileExists(atPath: folder.path(of: "line-1.png")))
        #expect(!FileManager.default.fileExists(atPath: folder.path(of: "line-2.png")))
        #expect(FileManager.default.fileExists(atPath: folder.path(of: "line-3.png")))
        // One after key return, and the screenshot step's own, which the folder gets a copy of.
        #expect(devicectl.commandCount(startingWith: ["device", "capture", "screenshot"]) == 2)
    }

    @Test("a step that saved a screenshot of its own has it copied", arguments: [
        "screenshot '<own>'",
        "find-text --screenshot '<own>'",
        "wait-for-stable-screen --screenshot '<own>'",
    ])
    func stepsThatSaveTheirOwnScreenshotAreCopied(line: String) async throws {
        let folder = try TemporaryFolder()
        let ownPath = folder.path(of: "own.png")
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let plainClock = ImmediateClock()
        let plainTransport = RecordingInputTransport(clock: plainClock)
        let screenshot = Screenshot.drawn()
        let devicectl = RecordingDevicectl.capturingScreenshots([screenshot])
        let plainDevicectl = RecordingDevicectl.capturingScreenshots([screenshot])
        let script = line.replacingOccurrences(of: "<own>", with: ownPath)

        #expect(try await execute(
            script, transport: plainTransport, clock: plainClock, devicectl: plainDevicectl.client, recorded: RecordedStreams()) == nil)
        #expect(try await execute(
            script, arguments: ["--screenshot-each", folder.url.path(percentEncoded: false)], transport: transport, clock: clock,
            devicectl: devicectl.client, recorded: RecordedStreams()) == nil)

        _ = plainTransport.takeEvents()
        _ = transport.takeEvents()
        let capture = ["device", "capture", "screenshot"]
        #expect(devicectl.commandCount(startingWith: capture) == plainDevicectl.commandCount(startingWith: capture))
        #expect(try Data(contentsOf: URL(filePath: folder.path(of: "line-1.png"))) == Data(contentsOf: URL(filePath: ownPath)))
    }

    @Test("a region screenshot step is pictured whole, not copied")
    func regionScreenshotStepIsNotCopied() async throws {
        let folder = try TemporaryFolder()
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = RecordingDevicectl.capturingScreenshots([Screenshot.drawn()])

        #expect(try await execute(
            "screenshot '\(folder.path(of: "part.png"))' --region 0,0,10,10",
            arguments: ["--screenshot-each", folder.url.path(percentEncoded: false)], transport: transport, clock: clock,
            devicectl: devicectl.client, recorded: RecordedStreams()) == nil)

        _ = transport.takeEvents()
        #expect(devicectl.commandCount(startingWith: ["device", "capture", "screenshot"]) == 2)
    }

    @Test("a step that only reads the screen does not claim delivered input when its step screenshot fails")
    func readingStepScreenshotFailureDoesNotClaimDeliveredInput() async throws {
        let folder = try TemporaryFolder()
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let json = RecordedStreams()
        // find-text's own screenshot succeeds; the step screenshot after it fails.
        let screenshots = RecordingDevicectl.capturingScreenshots([Screenshot.drawn()])
        let captureCount = Mutex(0)
        let devicectl = DevicectlClient { arguments, standardInput in
            if arguments.starts(with: ["device", "capture", "screenshot"]) {
                let count = captureCount.withLock { count in
                    count += 1
                    return count
                }
                if count > 1 {
                    throw DeviceUseError(.devicectlFailed, "devicectl could not capture the screen.")
                }
            }
            return try await screenshots.client.runJSONCommand(arguments, standardInput)
        }

        _ = try await execute(
            "find-text", arguments: ["--screenshot-each", folder.url.path(percentEncoded: false), "--json"],
            transport: transport, clock: clock, devicectl: devicectl, recorded: json)

        _ = transport.takeEvents()
        let failure = try errorObject(in: json)
        #expect((failure["message"] as? String)?.hasPrefix("Found no text, but the screenshot failed: devicectl could not capture the screen.") == true)
        #expect(failure["inputDelivered"] == nil)
        #expect(failure["completedSteps"] as? Int == 0)
    }

    @Test("each step's line and JSON name the step screenshot")
    func stepScreenshotIsReported() async throws {
        let folder = try TemporaryFolder()
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let humanReadable = RecordedStreams()
        let json = RecordedStreams()
        let folderPath = folder.url.path(percentEncoded: false)

        _ = try await execute(
            "key return", arguments: ["--screenshot-each", folderPath], transport: transport, clock: clock,
            devicectl: .capturingScreenshots(), recorded: humanReadable)
        _ = try await execute(
            "key return", arguments: ["--screenshot-each", folderPath, "--json"], transport: transport, clock: clock,
            devicectl: .capturingScreenshots(), recorded: json)

        _ = transport.takeEvents()
        #expect(humanReadable.standardOutput == [
            "line 1: Pressed key return. Saved the step screenshot to \(folder.path(of: "line-1.png"))",
            "Ran 1 step on Test iPhone.",
        ])
        let envelope = try decodedJSONObject(try #require(json.standardOutput.first))
        let steps = try #require((envelope["data"] as? [String: Any])?["steps"] as? [[String: Any]])
        let stepScreenshot = try #require(steps.first?["stepScreenshot"] as? [String: Any])
        #expect(stepScreenshot["path"] as? String == folder.path(of: "line-1.png"))
        #expect(steps.first?["screenshot"] == nil)
    }

    @Test("a failing step leaves a screenshot at --screenshot-on-failure, named in the error and its JSON")
    func failureScreenshotGoesToItsPath() async throws {
        let folder = try TemporaryFolder()
        let failedPath = folder.path(of: "failed.png")
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let humanReadable = RecordedStreams()
        let json = RecordedStreams()
        let script = "key return\nwait-for-text 完成 --timeout 0\nkey return"

        let humanError = try await execute(
            script, arguments: ["--screenshot-on-failure", failedPath], transport: transport, clock: clock,
            devicectl: .capturingScreenshots(), recorded: humanReadable)
        let jsonError = try await execute(
            script, arguments: ["--screenshot-on-failure", failedPath, "--json"], transport: transport, clock: clock,
            devicectl: .capturingScreenshots(), recorded: json)

        _ = transport.takeEvents()
        #expect((humanError as? ExitCode) == .failure)
        #expect((jsonError as? ExitCode) == .failure)
        #expect(FileManager.default.fileExists(atPath: failedPath))
        #expect(humanReadable.standardError == [
            "Error: line 2: \"完成\" did not appear on the screen of Test iPhone within 0.0 seconds. (1 of 3 steps ran.) Saved a screenshot taken after the failure to \(failedPath).",
        ])
        let failure = try errorObject(in: json)
        #expect(failure["code"] as? String == "textNotFound")
        #expect((failure["failureScreenshot"] as? [String: Any])?["path"] as? String == failedPath)
    }

    @Test("with only --screenshot-each, the screenshot after a failure goes into its folder")
    func failureScreenshotFallsBackToTheEachFolder() async throws {
        let folder = try TemporaryFolder()
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let humanReadable = RecordedStreams()

        _ = try await execute(
            "key return\nwait-for-text 完成 --timeout 0", arguments: ["--screenshot-each", folder.url.path(percentEncoded: false)],
            transport: transport, clock: clock, devicectl: .capturingScreenshots(), recorded: humanReadable)

        _ = transport.takeEvents()
        #expect(FileManager.default.fileExists(atPath: folder.path(of: "line-1.png")))
        #expect(FileManager.default.fileExists(atPath: folder.path(of: "line-2-failed.png")))
        #expect(!FileManager.default.fileExists(atPath: folder.path(of: "line-2.png")))
        #expect(humanReadable.standardError.first?.hasSuffix(
            "Saved a screenshot taken after the failure to \(folder.path(of: "line-2-failed.png")).") == true)
    }

    @Test("with both options, the screenshot after a failure goes only to --screenshot-on-failure")
    func failureScreenshotPrefersItsPathOverTheEachFolder() async throws {
        let folder = try TemporaryFolder()
        let failedPath = folder.path(of: "failed.png")
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)

        _ = try await execute(
            "key return\nwait-for-text 完成 --timeout 0",
            arguments: ["--screenshot-each", folder.url.path(percentEncoded: false), "--screenshot-on-failure", failedPath],
            transport: transport, clock: clock, devicectl: .capturingScreenshots(), recorded: RecordedStreams())

        _ = transport.takeEvents()
        #expect(FileManager.default.fileExists(atPath: failedPath))
        #expect(FileManager.default.fileExists(atPath: folder.path(of: "line-1.png")))
        #expect(!FileManager.default.fileExists(atPath: folder.path(of: "line-2-failed.png")))
    }

    @Test("when the screenshot after a failure fails too, the step's own error code stays")
    func failedFailureScreenshotKeepsTheOriginalCode() async throws {
        let folder = try TemporaryFolder()
        let failedPath = folder.path(of: "failed.png")
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let humanReadable = RecordedStreams()
        let json = RecordedStreams()

        // The display answers; screenshots fail. The tap is off the screen.
        _ = try await execute(
            "tap 5000 5000", arguments: ["--screenshot-on-failure", failedPath], transport: transport, clock: clock,
            devicectl: .reportingDisplay(), recorded: humanReadable)
        _ = try await execute(
            "tap 5000 5000", arguments: ["--screenshot-on-failure", failedPath, "--json"], transport: transport, clock: clock,
            devicectl: .reportingDisplay(), recorded: json)

        #expect(transport.takeEvents().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: failedPath))
        let message = try #require(humanReadable.standardError.first)
        #expect(message.contains("(0 of 1 steps ran.) The screenshot after the failure failed too: The test did not expect devicectl device capture screenshot"))
        let failure = try errorObject(in: json)
        #expect(failure["code"] as? String == "locationOutOfBounds")
        #expect(failure["failureScreenshot"] == nil)
        #expect((failure["message"] as? String)?.contains("The screenshot after the failure failed too:") == true)
    }

    @Test("a failure to connect takes no screenshot")
    func connectionFailureTakesNoScreenshot() async throws {
        let folder = try TemporaryFolder()
        let failedPath = folder.path(of: "failed.png")
        let command = try runCommand(["--screenshot-on-failure", failedPath])

        await #expect(throws: ExitCode.failure) {
            try await command.execute(
                scriptText: "key return",
                startSession: { throw DeviceUseError(.deviceNotConnected, "The device is not connected.") },
                clock: ImmediateClock(),
                streams: RecordedStreams().streams)
        }

        #expect(!FileManager.default.fileExists(atPath: failedPath))
    }

    @Test("a step screenshot that fails stops the run and says the step's input was delivered")
    func stepScreenshotFailureCountsAsDeliveredInput() async throws {
        let folder = try TemporaryFolder()
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let humanReadable = RecordedStreams()
        let json = RecordedStreams()
        let folderPath = folder.url.path(percentEncoded: false)

        _ = try await execute(
            "key return\nkey return", arguments: ["--screenshot-each", folderPath], transport: transport, clock: clock,
            devicectl: .reportingDisplay(), recorded: humanReadable)
        _ = try await execute(
            "key return\nkey return", arguments: ["--screenshot-each", folderPath, "--json"], transport: transport, clock: clock,
            devicectl: .reportingDisplay(), recorded: json)

        _ = transport.takeEvents()
        #expect(humanReadable.standardError.first?.hasPrefix(
            "Error: line 1: Pressed key return, but the screenshot failed: The test did not expect devicectl device capture screenshot") == true)
        let failure = try errorObject(in: json)
        #expect(failure["inputDelivered"] as? Bool == true)
        #expect(failure["completedSteps"] as? Int == 0)
    }

    @Test("run is a subcommand of the current version")
    func runIsRegisteredInTheCurrentVersion() {
        #expect(DeviceUseCommandLine.configuration.subcommands.contains { $0 == RunCommand.self })
        #expect(DeviceUseCommandLine.configuration.version == "0.10.0")
    }
}
