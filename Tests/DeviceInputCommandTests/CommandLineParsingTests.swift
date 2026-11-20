import ArgumentParser
import Testing
import DeviceInput
import TestingSupport
@testable import DeviceInputCommand

@Suite("Command-line parsing")
struct CommandLineParsingTests {
    private func parse<Command: ParsableCommand>(_ arguments: [String], as commandType: Command.Type) throws -> Command {
        let command = try DeviceInputCommandLine.parseAsRoot(arguments)
        return try #require(command as? Command)
    }

    private func exitCodeOfParsing(_ arguments: [String]) -> ExitCode? {
        do {
            _ = try DeviceInputCommandLine.parseAsRoot(arguments)
            return nil
        } catch {
            return DeviceInputCommandLine.exitCode(for: error)
        }
    }

    @Test("coordinates are pixels unless --space says otherwise")
    func parsesCoordinatesInPixelsByDefault() throws {
        let tap = try parse(["tap", "509", "818"], as: TapCommand.self)
        #expect(tap.location.location == .pixels(x: 509, y: 818))

        let normalizedTap = try parse(["tap", "0.5", "0.25", "--space", "normalized"], as: TapCommand.self)
        #expect(normalizedTap.location.location == .normalized(x: 0.5, y: 0.25))
    }

    @Test("a swipe reads four coordinates in one space")
    func parsesSwipeCoordinates() throws {
        let swipe = try parse(["swipe", "700", "900", "100", "900", "--space", "points", "--device", "Lab iPhone"], as: SwipeCommand.self)
        #expect(swipe.space.location(x: swipe.fromX, y: swipe.fromY) == .points(x: 700, y: 900))
        #expect(swipe.space.location(x: swipe.toX, y: swipe.toY) == .points(x: 100, y: 900))
        #expect(swipe.options.device == "Lab iPhone")
    }

    @Test("an unknown button name is a usage error with exit status 64")
    func rejectsUnknownButtonNames() {
        #expect(exitCodeOfParsing(["button", "power"]) == .validationFailure)
        #expect(ExitCode.validationFailure.rawValue == 64)
    }

    @Test("a non-positive duration is a usage error", arguments: [
        ["long-press", "10", "10", "--duration", "0"],
        ["swipe", "0", "0", "1", "1", "--duration", "-1"],
        ["button", "home", "--duration", "0"],
        ["pinch", "10", "10", "--scale", "0"],
    ])
    func rejectsNonPositiveDurations(arguments: [String]) {
        #expect(exitCodeOfParsing(arguments) == .validationFailure)
    }

    @Test("type and paste need the text either as an argument or from standard input")
    func requiresTextFromExactlyOneSource() throws {
        #expect(exitCodeOfParsing(["type"]) == .validationFailure)
        #expect(exitCodeOfParsing(["paste", "hello", "--stdin"]) == .validationFailure)
        let paste = try parse(["paste", "--", "-starts with a hyphen"], as: PasteCommand.self)
        #expect(paste.text == "-starts with a hyphen")
    }

    @Test("a key is a key name or one character typed without Shift")
    func parsesKeys() throws {
        let returnKey = try parse(["key", "return"], as: KeyCommand.self)
        #expect(returnKey.key.key == .return)

        let shortcut = try parse(["key", "v", "--modifiers", "command,shift"], as: KeyCommand.self)
        #expect(shortcut.key.key == KeyboardKey(usage: 0x19))
        #expect(shortcut.modifiers?.flags == [.command, .shift])

        #expect(exitCodeOfParsing(["key", "V"]) == .validationFailure)
        #expect(exitCodeOfParsing(["key", "v", "--modifiers", "command,hyper"]) == .validationFailure)
    }
}

@Suite("Command-line output")
struct CommandLineOutputTests {
    @Test("--json wraps a result in the ok envelope")
    func jsonFlagWrapsResultsInTheOkEnvelope() {
        let output = CommandOutput.render(
            success: ActionResult(action: "tap", device: "Test iPhone", detail: "Tapped pixel (1.0, 2.0)"),
            humanReadable: "unused",
            json: true)
        #expect(output == #"{"data":{"action":"tap","detail":"Tapped pixel (1.0, 2.0)","device":"Test iPhone"},"ok":true}"#)
    }

    @Test("--json reports a failure with its error code")
    func jsonReportsFailures() {
        let error = DeviceInputError(.deviceNotFound, #"No physical device matches "Lab iPhone"."#)
        let output = CommandOutput.render(failure: error, json: true)
        #expect(output == #"{"error":{"code":"deviceNotFound","message":"No physical device matches \"Lab iPhone\"."},"ok":false}"#)
    }

    @Test("without --json a failure is one readable line")
    func humanReadableFailure() {
        let error = DeviceInputError(.deviceNotConnected, "Test iPhone is paired but not connected.")
        #expect(CommandOutput.render(failure: error, json: false) == "Error: Test iPhone is paired but not connected.")
    }

    @Test("the device list tells ready, connected and absent devices apart")
    func devicesListsInputAvailabilityPerDevice() {
        var connectedWithoutInput = DeviceDescription.fixture(name: "Locked iPhone")
        connectedWithoutInput.offersRemoteInput = false
        var idleOnCable = DeviceDescription.fixture(name: "Idle iPhone")
        idleOnCable.isConnected = false
        idleOnCable.wasLastConnectedByCable = true
        idleOnCable.offersRemoteInput = false
        var absent = DeviceDescription.fixture(name: "Away iPad")
        absent.isConnected = false
        absent.offersRemoteInput = false

        let lines = DevicesCommand.table([.fixture(name: "Desk iPhone"), connectedWithoutInput, idleOnCable, absent])
            .split(separator: "\n")

        #expect(lines.count == 4)
        #expect(lines[0].hasPrefix("ready") && lines[0].contains("Desk iPhone"))
        #expect(lines[1].hasPrefix("connected, no remote input") && lines[1].contains("Locked iPhone"))
        #expect(lines[2].hasPrefix("not connected (last via cable)") && lines[2].contains("Idle iPhone"))
        #expect(lines[3].hasPrefix("not connected (last via network)") && lines[3].contains("Away iPad"))
    }
}
