import ArgumentParser
import CoreGraphics
import Foundation
import Testing
import DeviceUse
import TestingSupport
@testable import DeviceUseCommand

@Suite("wait-for-stable-screen")
struct WaitForStableScreenCommandTests {
    private static let blank = Screenshot.drawn()
    private static let changed = Screenshot.drawn(rectangles: [DrawnRectangle(CGRect(x: 60, y: 200, width: 20, height: 20), .black)])

    private func waitForStableScreen(_ arguments: [String]) throws -> WaitForStableScreenCommand {
        try #require(try DeviceUseCommandLine.parseAsRoot(["wait-for-stable-screen"] + arguments) as? WaitForStableScreenCommand)
    }

    /// Runs the command with `arguments` on its own, on a session whose screenshots come from `screenshots`
    /// in turn, timed by `clock`. Returns the error it threw, if any.
    @discardableResult
    private func run(
        _ arguments: [String],
        screenshots: [Screenshot],
        clock: ImmediateClock = ImmediateClock(),
        recorded: RecordedStreams
    ) async throws -> (any Error)? {
        let command = try waitForStableScreen(arguments)
        let transport = RecordingInputTransport(clock: clock)
        defer { #expect(transport.takeEvents().isEmpty, "wait-for-stable-screen sends no input") }
        let devicectl = RecordingDevicectl.capturingScreenshots(screenshots)
        do {
            try await performInput(command, to: recorded.streams, clock: clock) {
                InputSession.recording(transport: transport, clock: clock, devicectl: devicectl.client)
            }
            return nil
        } catch {
            return error
        }
    }

    private func decodedObject(_ key: String, in line: String) throws -> [String: Any] {
        let envelope = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        return try #require(envelope[key] as? [String: Any])
    }

    @Test("the screen has to hold still for 1 second, within 10 seconds, by default")
    func defaultsAreOneSecondAndTenSeconds() throws {
        let command = try waitForStableScreen([])

        #expect(command.stableSeconds == 1)
        #expect(command.timeout == 10)
        #expect(command.region == nil)
        #expect(command.screenshot == nil)
    }

    @Test("a timeout shorter than --for is a usage error")
    func timeoutShorterThanForIsAUsageError() {
        #expect {
            _ = try DeviceUseCommandLine.parseAsRoot(["wait-for-stable-screen", "--for", "1", "--timeout", "0.5"])
        } throws: { error in
            DeviceUseCommandLine.exitCode(for: error) == .validationFailure
                && DeviceUseCommandLine.message(for: error) == "--timeout (0.5) must be at least --for (1.0): the screen has to hold still that long."
        }
    }

    @Test("--for and --timeout must be positive numbers of seconds", arguments: [
        ["--for", "0"], ["--for", "-1"], ["--timeout", "0"], ["--for", "nan"], ["--timeout", "100000"],
    ])
    func nonPositiveDurationsAreUsageErrors(arguments: [String]) {
        #expect {
            _ = try DeviceUseCommandLine.parseAsRoot(["wait-for-stable-screen"] + arguments)
        } throws: { error in
            DeviceUseCommandLine.exitCode(for: error) == .validationFailure
        }
    }

    @Test("a malformed --region or a missing --screenshot folder is a usage error")
    func malformedRegionAndMissingFolderAreUsageErrors() {
        for arguments in [["--region=0,0,0,5"], ["--screenshot", "/no/such/folder/screen.png"]] {
            #expect {
                _ = try DeviceUseCommandLine.parseAsRoot(["wait-for-stable-screen"] + arguments)
            } throws: { error in
                DeviceUseCommandLine.exitCode(for: error) == .validationFailure
            }
        }
    }

    @Test("once the screen holds still, the result says for how long and how long the wait took")
    func successSaysHowLongItHeldAndWaited() async throws {
        let clock = ImmediateClock()
        let recorded = RecordedStreams()
        let jsonRecorded = RecordedStreams()

        let error = try await run([], screenshots: [Self.blank, Self.changed], clock: clock, recorded: recorded)
        try await run(["--json"], screenshots: [Self.blank], recorded: jsonRecorded)

        #expect(error == nil)
        #expect(recorded.standardOutput == ["The screen held still for 1.0 seconds after 1.25 seconds on Test iPhone."])
        #expect(recorded.standardError.isEmpty)
        let data = try decodedObject("data", in: try #require(jsonRecorded.standardOutput.first))
        #expect(data["action"] as? String == "wait-for-stable-screen")
        #expect(data["detail"] as? String == "The screen held still for 1.0 seconds after 1.0 seconds")
        #expect(data["screenshot"] == nil)
    }

    @Test("--screenshot saves the last screenshot, the one that held still")
    func screenshotOptionSavesTheLastScreenshot() async throws {
        let folder = try TemporaryFolder()
        let recorded = RecordedStreams()
        let jsonRecorded = RecordedStreams()

        try await run(["--screenshot", folder.pngPath], screenshots: [Self.blank, Self.changed], recorded: recorded)
        let saved = try Data(contentsOf: URL(filePath: folder.pngPath))
        try await run(["--screenshot", folder.path(of: "json.png"), "--json"], screenshots: [Self.blank], recorded: jsonRecorded)

        #expect(saved == Self.changed.pngRepresentation)
        #expect(recorded.standardOutput == [
            "The screen held still for 1.0 seconds after 1.25 seconds on Test iPhone. Saved the screenshot (200 × 400 pixels) to \(folder.pngPath).",
        ])
        let data = try decodedObject("data", in: try #require(jsonRecorded.standardOutput.first))
        let screenshot = try #require(data["screenshot"] as? [String: Any])
        #expect(screenshot["path"] as? String == folder.path(of: "json.png"))
    }

    @Test("a screen that keeps changing fails with screenNotStable, exit status 1, and saves nothing")
    func failureReportsScreenNotStable() async throws {
        let folder = try TemporaryFolder()
        let recorded = RecordedStreams()
        let jsonRecorded = RecordedStreams()
        let blinking = Array(repeating: [Self.blank, Self.changed], count: 20).flatMap { $0 }

        let error = try await run(["--timeout", "2", "--screenshot", folder.pngPath], screenshots: blinking, recorded: recorded)
        try await run(["--timeout", "2", "--json"], screenshots: blinking, recorded: jsonRecorded)

        #expect(error as? ExitCode == .failure)
        #expect(recorded.standardError == [
            "Error: The screen of Test iPhone kept changing for 2.0 seconds; the last change was inside pixels 60,200,20,20 (x, y, width, height). Watch only the region that matters, or wait longer.",
        ])
        #expect(!FileManager.default.fileExists(atPath: folder.pngPath))
        let failure = try decodedObject("error", in: try #require(jsonRecorded.standardOutput.first))
        #expect(failure["code"] as? String == "screenNotStable")
    }

    @Test("--region watches only that part of the screen")
    func regionLimitsWhatIsWatched() async throws {
        let clock = ImmediateClock()
        let recorded = RecordedStreams()
        let blinking = Array(repeating: [Self.blank, Self.changed], count: 20).flatMap { $0 }

        let error = try await run(["--region", "0,300,200,100"], screenshots: blinking, clock: clock, recorded: recorded)

        #expect(error == nil)
        #expect(clock.elapsed == .seconds(1))
    }

    @Test("it works as a script step, and a step that fails stops the script")
    func worksAsAScriptStep() async throws {
        let folder = try TemporaryFolder()
        let clock = ImmediateClock()
        let session = InputSession.recording(
            transport: RecordingInputTransport(clock: clock), clock: clock,
            devicectl: RecordingDevicectl.capturingScreenshots([Self.blank]).client)
        let script = try InputScript(parsing: "wait-for-stable-screen --for 0.5 --timeout 3 --screenshot \(folder.pngPath)")

        let results = try await ScriptRunner(session: session, clock: clock).run(script)

        #expect(results.map(\.action) == ["wait-for-stable-screen"])
        #expect(results.map(\.detail) == [
            "The screen held still for 0.5 seconds after 0.5 seconds. Saved the screenshot (200 × 400 pixels) to \(folder.pngPath)",
        ])

        // A screen that keeps changing fails the step, and the key after it is never sent.
        let failingClock = ImmediateClock()
        let failingTransport = RecordingInputTransport(clock: failingClock)
        let failingSession = InputSession.recording(
            transport: failingTransport, clock: failingClock,
            devicectl: RecordingDevicectl.capturingScreenshots(Array(repeating: [Self.blank, Self.changed], count: 20).flatMap { $0 }).client)
        let failingScript = try InputScript(parsing: "wait-for-stable-screen --timeout 1\nkey return")

        await #expect {
            _ = try await ScriptRunner(session: failingSession, clock: failingClock).run(failingScript)
        } throws: { error in
            let failure = error as? ScriptFailure
            return failure?.lineNumber == 1 && failure?.completedSteps.isEmpty == true
                && (failure?.underlyingError as? DeviceUseError)?.code == .screenNotStable
        }
        #expect(failingTransport.takeEvents().isEmpty)
    }
}
