import ArgumentParser
import Foundation
import Testing
import DeviceUse
import TestingSupport
@testable import DeviceUseCommand

@Suite("Command-line parsing")
struct CommandLineParsingTests {
    private func parse<Command: ParsableCommand>(_ arguments: [String], as commandType: Command.Type) throws -> Command {
        let command = try DeviceUseCommandLine.parseAsRoot(arguments)
        return try #require(command as? Command)
    }

    /// The message a failed parse of `arguments` prints, or `nil` when they parse.
    private func messageOfParsing(_ arguments: [String]) -> String? {
        do {
            _ = try DeviceUseCommandLine.parseAsRoot(arguments)
            return nil
        } catch {
            return DeviceUseCommandLine.message(for: error)
        }
    }

    private func exitCodeOfParsing(_ arguments: [String]) -> ExitCode? {
        do {
            _ = try DeviceUseCommandLine.parseAsRoot(arguments)
            return nil
        } catch {
            return DeviceUseCommandLine.exitCode(for: error)
        }
    }

    @Test("a first word that names no subcommand is a usage error that says so, whatever follows it", arguments: [
        ["screenshotx", "/tmp/screen.png", "--device", "Lab iPhone"],
        ["screenshotx", "/tmp/screen.png"],
        ["screenshotx", "--json"],
        ["screenshotx"],
    ])
    func reportsUnknownSubcommands(arguments: [String]) throws {
        let error = try #require(DeviceUseCommandLine.unknownSubcommandError(in: arguments))
        #expect(DeviceUseCommandLine.exitCode(for: error) == .validationFailure)
        #expect(error.message.hasPrefix("Unknown subcommand 'screenshotx'; the subcommands are devices, tap, double-tap, "))
        #expect(error.message.hasSuffix(", run."))
    }

    @Test("every subcommand, help, a leading option and no arguments at all are left to the parser")
    func leavesKnownSubcommandsToTheParser() {
        let subcommands = DeviceUseCommandLine.configuration.subcommands
        let subcommandNames = subcommands.compactMap { $0.configuration.commandName }
        #expect(subcommandNames.count == subcommands.count)
        for name in subcommandNames {
            #expect(DeviceUseCommandLine.unknownSubcommandError(in: [name, "--device", "Lab iPhone"]) == nil)
        }
        for arguments in [["help", "tap"], ["--help"], ["--version"], ["--device", "Lab iPhone", "tap", "1", "2"], []] {
            #expect(DeviceUseCommandLine.unknownSubcommandError(in: arguments) == nil)
        }
    }

    /// The locations each coordinate command would touch, in the order its coordinates are written, when the
    /// interface is turned `interfaceOrientation`.
    private func locations(parsing arguments: [String], interfaceOrientation: ScreenOrientation = .portrait) throws -> [ScreenLocation] {
        func orientation(_ coordinateFrame: CoordinateFrameOptions) throws -> ScreenOrientation {
            try coordinateFrame.screenOrientation(interfaceOrientation: interfaceOrientation)
        }
        return switch try DeviceUseCommandLine.parseAsRoot(arguments) {
        case let tap as TapCommand:
            [try #require(tap.target.location(in: try orientation(tap.target.coordinateFrame)))]
        case let doubleTap as DoubleTapCommand:
            [try #require(doubleTap.target.location(in: try orientation(doubleTap.target.coordinateFrame)))]
        case let longPress as LongPressCommand:
            [try #require(longPress.target.location(in: try orientation(longPress.target.coordinateFrame)))]
        case let pinch as PinchCommand:
            [pinch.center.location(in: try orientation(pinch.center.coordinateFrame))]
        case let rotate as RotateCommand:
            [rotate.center.location(in: try orientation(rotate.center.coordinateFrame))]
        case let swipe as SwipeCommand:
            [swipe.startLocation(in: try orientation(swipe.coordinateFrame)), swipe.endLocation(in: try orientation(swipe.coordinateFrame))]
        case let drag as DragCommand:
            [drag.startLocation(in: try orientation(drag.coordinateFrame)), drag.endLocation(in: try orientation(drag.coordinateFrame))]
        case let touch as TouchCommand:
            try touch.keyframes(in: try orientation(touch.coordinateFrame)).flatMap(\.locations)
        case let command:
            throw ValidationError("\(type(of: command)) is not a coordinate command")
        }
    }

    /// One invocation of each of the eight commands that take coordinates, with two values per keyframe.
    private static let coordinateCommandArguments: [[String]] = [
        ["tap", "900", "400"],
        ["double-tap", "900", "400"],
        ["long-press", "900", "400"],
        ["pinch", "900", "400", "--scale", "2"],
        ["rotate", "900", "400", "--radians", "1"],
        ["swipe", "900", "400", "100", "200"],
        ["drag", "900", "400", "100", "200"],
        ["touch", "900,400", "0.5", "100,200", "0"],
    ]

    @Test("coordinates are pixels unless --space says otherwise")
    func parsesCoordinatesInPixelsByDefault() throws {
        #expect(try locations(parsing: ["tap", "509", "818"]) == [.pixels(x: 509, y: 818)])
        #expect(try locations(parsing: ["tap", "0.5", "0.25", "--space", "normalized"]) == [.normalized(x: 0.5, y: 0.25)])
    }

    // MARK: - --text

    /// The three commands that touch either a point or a line of text.
    private static let textTargetCommands = ["tap", "double-tap", "long-press"]

    @Test("tap, double-tap and long-press take --text in place of coordinates", arguments: textTargetCommands)
    func textTargetCommandsTakeText(command: String) throws {
        let target: TargetArguments? = switch try DeviceUseCommandLine.parseAsRoot([command, "--text", "设置", "--orientation", "landscape-left"]) {
        case let tap as TapCommand: tap.target
        case let doubleTap as DoubleTapCommand: doubleTap.target
        case let longPress as LongPressCommand: longPress.target
        default: nil
        }
        let parsedTarget = try #require(target)
        #expect(parsedTarget.text == "设置")
        #expect(parsedTarget.location(in: .portrait) == nil)
        #expect(try parsedTarget.coordinateFrame.screenOrientationOption.coordinateOrientation == .fixed(.landscapeLeft))
    }

    @Test("coordinates and --text together are a usage error, reported before anything connects", arguments: textTargetCommands)
    func textAndCoordinatesTogetherIsAUsageError(command: String) {
        #expect(exitCodeOfParsing([command, "1", "2", "--text", "x"]) == .validationFailure)
        #expect(exitCodeOfParsing([command, "1", "--text", "x"]) == .validationFailure)
        #expect {
            try DeviceUseCommandLine.parseAsRoot([command, "1", "2", "--text", "x"])
        } throws: { error in
            DeviceUseCommandLine.message(for: error) == "Give either <x> <y> or --text, not both."
        }
    }

    @Test("neither coordinates nor --text, or only one coordinate, is a usage error", arguments: textTargetCommands)
    func neitherTextNorCoordinatesIsAUsageError(command: String) {
        #expect(exitCodeOfParsing([command]) == .validationFailure)
        #expect(exitCodeOfParsing([command, "1"]) == .validationFailure)
        #expect(exitCodeOfParsing([command, "--text", " "]) == .validationFailure)
        #expect {
            try DeviceUseCommandLine.parseAsRoot([command])
        } throws: { error in
            DeviceUseCommandLine.message(for: error) == "Give the point to touch as <x> <y>, or the text to touch with --text."
        }
    }

    @Test("--language needs --text, and --space only applies to coordinates", arguments: textTargetCommands)
    func recognitionAndSpaceOptionsBelongToTheirTarget(command: String) throws {
        #expect(exitCodeOfParsing([command, "1", "2", "--language", "en-US"]) == .validationFailure)
        #expect(exitCodeOfParsing([command, "--text", "x", "--space", "points"]) == .validationFailure)
        #expect(exitCodeOfParsing([command, "--text", "x", "--language", "en-US"]) == nil)
    }

    @Test("pinch and rotate still need coordinates and do not take --text")
    func pinchAndRotateDoNotTakeText() {
        #expect(exitCodeOfParsing(["pinch", "--text", "x", "--scale", "2"]) == .validationFailure)
        #expect(exitCodeOfParsing(["rotate", "--text", "x", "--radians", "1"]) == .validationFailure)
    }

    @Test("every coordinate command takes --orientation and reads its coordinates in that orientation", arguments: coordinateCommandArguments)
    func everyCoordinateCommandAcceptsOrientation(arguments: [String]) throws {
        let landscapeLocations = try locations(parsing: arguments + ["--orientation", "landscape-left"])
        #expect(landscapeLocations.count == 2 || landscapeLocations.count == 1)
        #expect(landscapeLocations.first == .pixels(x: 900, y: 400, orientation: .landscapeLeft))
        if landscapeLocations.count == 2 {
            #expect(landscapeLocations.last == .pixels(x: 100, y: 200, orientation: .landscapeLeft))
        }

        let pointLocations = try locations(parsing: arguments + ["--space", "points", "--orientation", "portrait-upside-down"])
        #expect(pointLocations.first == .points(x: 900, y: 400, orientation: .portraitUpsideDown))
        let normalizedLocations = try locations(parsing: arguments + ["--orientation", "landscape-right", "--space", "normalized"])
        #expect(normalizedLocations.first == .normalized(x: 900, y: 400, orientation: .landscapeRight))
    }

    @Test(
        "without --orientation, or with --orientation auto, coordinates are read in the interface's orientation",
        arguments: coordinateCommandArguments)
    func orientationDefaultsToAuto(arguments: [String]) throws {
        let parsedCommand = try DeviceUseCommandLine.parseAsRoot(arguments)
        let defaultOrientation = try #require(Self.coordinateFrame(of: parsedCommand)).screenOrientationOption.coordinateOrientation
        #expect(defaultOrientation == .automatic)

        let portraitLocations = try locations(parsing: arguments)
        #expect(portraitLocations.first == .pixels(x: 900, y: 400))
        #expect(portraitLocations.allSatisfy { $0.description.hasPrefix("pixel (") && !$0.description.contains(" in ") })

        let landscapeLocations = try locations(parsing: arguments, interfaceOrientation: .landscapeLeft)
        #expect(landscapeLocations.first == .pixels(x: 900, y: 400, orientation: .landscapeLeft))
        #expect(landscapeLocations.allSatisfy { $0.description.hasSuffix(" in landscape-left") })
        #expect(try locations(parsing: arguments + ["--orientation", "auto"], interfaceOrientation: .landscapeLeft) == landscapeLocations)
    }

    @Test("a fixed --orientation wins over the interface's orientation", arguments: coordinateCommandArguments)
    func fixedOrientationOverridesAuto(arguments: [String]) throws {
        let portraitLocations = try locations(parsing: arguments + ["--orientation", "portrait"], interfaceOrientation: .landscapeLeft)
        #expect(portraitLocations.first == .pixels(x: 900, y: 400))
        #expect(portraitLocations == (try locations(parsing: arguments, interfaceOrientation: .portrait)))

        let rightLocations = try locations(parsing: arguments + ["--orientation", "landscape-right"], interfaceOrientation: .landscapeLeft)
        #expect(rightLocations.first == .pixels(x: 900, y: 400, orientation: .landscapeRight))
    }

    /// The `--space` and `--orientation` options of a parsed coordinate command.
    private static func coordinateFrame(of command: ParsableCommand) -> CoordinateFrameOptions? {
        switch command {
        case let tap as TapCommand: tap.target.coordinateFrame
        case let doubleTap as DoubleTapCommand: doubleTap.target.coordinateFrame
        case let longPress as LongPressCommand: longPress.target.coordinateFrame
        case let pinch as PinchCommand: pinch.center.coordinateFrame
        case let rotate as RotateCommand: rotate.center.coordinateFrame
        case let swipe as SwipeCommand: swipe.coordinateFrame
        case let drag as DragCommand: drag.coordinateFrame
        case let touch as TouchCommand: touch.coordinateFrame
        default: nil
        }
    }

    @Test("--orientation face-up or face-down is still a usage error, reported before anything connects", arguments: coordinateCommandArguments)
    func faceUpIsStillAUsageError(arguments: [String]) throws {
        for flatOrientation in ["face-up", "face-down"] {
            #expect(exitCodeOfParsing(arguments + ["--orientation", flatOrientation]) == .validationFailure)
        }
        #expect(exitCodeOfParsing(arguments + ["--orientation", "sideways"]) == .validationFailure)
        #expect {
            try DeviceUseCommandLine.parseAsRoot(arguments + ["--orientation", "face-down"])
        } throws: { error in
            DeviceUseCommandLine.message(for: error)
                == "--orientation face-down does not say which way the screen is turned; give the orientation the screenshot was taken in: portrait, portrait-upside-down, landscape-left or landscape-right."
        }
    }

    @Test("touch keyframes are read in the orientation --orientation gives, every finger of every keyframe")
    func touchKeyframesUseTheGivenOrientation() throws {
        let touch = try parse(["touch", "300,900+528,900", "0.5", "--orientation", "landscape-left"], as: TouchCommand.self)
        #expect(try touch.keyframes(in: touch.coordinateFrame.screenOrientation(interfaceOrientation: .portrait)) == [
            TouchKeyframe(.pixels(x: 300, y: 900, orientation: .landscapeLeft), .pixels(x: 528, y: 900, orientation: .landscapeLeft), duration: .milliseconds(500)),
        ])

        let keyframes = try TouchKeyframeArgument.keyframes(
            parsing: ["300,900+528,900", "0.5", "380,900+448,900", "0"],
            space: .points,
            orientation: .landscapeRight)
        #expect(keyframes == [
            TouchKeyframe(.points(x: 300, y: 900, orientation: .landscapeRight), .points(x: 528, y: 900, orientation: .landscapeRight), duration: .milliseconds(500)),
            TouchKeyframe(.points(x: 380, y: 900, orientation: .landscapeRight), .points(x: 448, y: 900, orientation: .landscapeRight), duration: .zero),
        ])
    }

    @Test("a swipe reads four coordinates in one space")
    func parsesSwipeCoordinates() throws {
        let swipe = try parse(["swipe", "700", "900", "100", "900", "--space", "points", "--device", "Lab iPhone"], as: SwipeCommand.self)
        #expect(swipe.startLocation(in: .portrait) == .points(x: 700, y: 900))
        #expect(swipe.endLocation(in: .portrait) == .points(x: 100, y: 900))
        #expect(swipe.options.device == "Lab iPhone")
    }

    @Test("a drag holds half a second and moves for a second unless told otherwise")
    func parsesDragWithXcodeDefaults() throws {
        let drag = try parse(["drag", "700", "600", "700", "1200"], as: DragCommand.self)
        #expect(drag.startLocation(in: .portrait) == .pixels(x: 700, y: 600))
        #expect(drag.endLocation(in: .portrait) == .pixels(x: 700, y: 1200))
        #expect(drag.hold == 0.5)
        #expect(drag.duration == 1)

        let quickDrag = try parse(["drag", "0.1", "0.2", "0.3", "0.4", "--hold", "0.8", "--duration", "0.25", "--space", "normalized"], as: DragCommand.self)
        #expect(quickDrag.hold == 0.8)
        #expect(quickDrag.duration == 0.25)
        #expect(quickDrag.coordinateFrame.space == .normalized)
    }

    @Test("touch takes keyframes and durations in turn, one or two fingers per keyframe")
    func touchArgumentsAlternateKeyframesAndDurations() throws {
        let touch = try parse(["touch", "300,900+528,900", "0.5", "380,900+448,900", "0", "--space", "points"], as: TouchCommand.self)
        let keyframes = try touch.keyframes(in: .portrait)
        #expect(keyframes == [
            TouchKeyframe(.points(x: 300, y: 900), .points(x: 528, y: 900), duration: .milliseconds(500)),
            TouchKeyframe(.points(x: 380, y: 900), .points(x: 448, y: 900), duration: .zero),
        ])

        let oneFinger = try TouchKeyframeArgument.keyframes(parsing: ["10.5,20", "1.25"], space: .pixels, orientation: .portrait)
        #expect(oneFinger == [TouchKeyframe(.pixels(x: 10.5, y: 20), duration: .milliseconds(1250))])
    }

    @Test("malformed touch arguments are usage errors that name the argument", arguments: [
        (["300,900"], "touch takes keyframes and durations in turn, such as 300,900 0.5 500,900 0; got 1 arguments."),
        (["300,900", "0.5", "380"], "touch takes keyframes and durations in turn, such as 300,900 0.5 500,900 0; got 3 arguments."),
        (["300;900", "0.5"], #"argument 1: expected a keyframe like 300,900 or 300,900+528,900, not "300;900"."#),
        (["1,2+3,4+5,6", "0.5"], #"argument 1: expected a keyframe like 300,900 or 300,900+528,900, not "1,2+3,4+5,6"."#),
        (["1,2", "soon"], #"argument 2: expected the seconds until the next keyframe, such as 0.5 or 0, not "soon"."#),
        (["1,2", "0.5", "3,4", "inf"], #"argument 4: expected the seconds until the next keyframe, such as 0.5 or 0, not "inf"."#),
    ])
    func rejectsMalformedTouchArguments(arguments: [String], message: String) {
        #expect(exitCodeOfParsing(["touch"] + arguments) == .validationFailure)
        #expect {
            try TouchKeyframeArgument.keyframes(parsing: arguments, space: .pixels, orientation: .portrait)
        } throws: { error in
            (error as? ValidationError)?.message == message
        }
    }

    @Test("keyframes with different numbers of fingers are a usage error before anything connects")
    func touchRejectsMixedFingerCountsBeforeConnecting() {
        #expect(exitCodeOfParsing(["touch", "300,900+528,900", "0.5", "380,900", "0"]) == .validationFailure)
        #expect {
            try TouchKeyframeArgument.keyframes(parsing: ["300,900+528,900", "0.5", "380,900", "0"], space: .pixels, orientation: .portrait)
        } throws: { error in
            (error as? ValidationError)?.message == "argument 3: every keyframe must place as many fingers as the first, 2."
        }
    }

    @Test("screenshot needs a path in a folder that exists")
    func screenshotCommandRequiresAPathWhoseDirectoryExists() throws {
        #expect(exitCodeOfParsing(["screenshot"]) == .validationFailure)
        #expect(exitCodeOfParsing(["screenshot", "/no-such-folder-for-device-use/screen.png"]) == .validationFailure)
        let screenshot = try parse(["screenshot", "screen.png"], as: ScreenshotCommand.self)
        #expect(screenshot.path == "screen.png")
        _ = try parse(["screenshot", "/tmp/screen.png", "--device", "Lab iPhone"], as: ScreenshotCommand.self)
    }

    @Test("launch takes the app's arguments after -- and repeatable name=value environment variables")
    func parsesLaunchArgumentsAndEnvironment() throws {
        let launch = try parse([
            "launch", "com.example.MyApp", "--terminate-existing", "--environment", "DEBUG_MODE=1",
            "--environment", "URL=https://example.com/?a=b", "--", "--reset-state", "-v",
        ], as: LaunchCommand.self)
        #expect(launch.bundleIdentifier == "com.example.MyApp")
        #expect(launch.terminateExisting)
        #expect(try launch.environment() == ["DEBUG_MODE": "1", "URL": "https://example.com/?a=b"])
        #expect(launch.applicationArguments == ["--reset-state", "-v"])

        let plainLaunch = try parse(["launch", "com.example.MyApp"], as: LaunchCommand.self)
        #expect(!plainLaunch.terminateExisting)
        #expect(try plainLaunch.environment().isEmpty)
        #expect(plainLaunch.applicationArguments.isEmpty)
    }

    @Test("an environment variable without a name is a usage error", arguments: ["DEBUG_MODE", "=1"])
    func rejectsEnvironmentWithoutAName(assignment: String) {
        #expect(exitCodeOfParsing(["launch", "com.example.MyApp", "--environment", assignment]) == .validationFailure)
    }

    @Test("install needs an app bundle; anything else is a usage error before connecting")
    func installRejectsAPathThatIsNotAnAppBundle() {
        #expect(exitCodeOfParsing(["install"]) == .validationFailure)
        #expect(exitCodeOfParsing(["install", "/no-such-folder-for-device-use/MyApp.app"]) == .validationFailure)
        #expect(exitCodeOfParsing(["install", "/tmp"]) == .validationFailure)
    }

    /// The message a usage error prints for `arguments`, or `nil` when they parse.
    private func usageMessage(parsing arguments: [String]) -> String? {
        do {
            _ = try DeviceUseCommandLine.parseAsRoot(arguments)
            return nil
        } catch {
            return DeviceUseCommandLine.message(for: error)
        }
    }

    @Test("open-url takes a URL with any scheme")
    func openURLAcceptsAnyScheme() throws {
        for url in ["https://www.apple.com/cn/", "maps://", "myapp://orders/42?highlight=true", "mailto:someone@example.com"] {
            #expect(try parse(["open-url", url], as: OpenURLCommand.self).url == url)
        }
    }

    @Test("a URL without a scheme is a usage error with exit status 64, reported before anything connects", arguments: [
        "apple.com", "www.apple.com/cn/", "/orders/42", "",
    ])
    func openURLWithoutSchemeIsAUsageError(url: String) throws {
        #expect(exitCodeOfParsing(["open-url", url, "--device", "Lab iPhone"]) == .validationFailure)
        let message = try #require(usageMessage(parsing: ["open-url", url]))
        #expect(message.contains("\"\(url)\" has no scheme; write the full URL, such as https://apple.com."))
    }

    @Test("uninstall takes a bundle identifier and refuses an empty one before connecting")
    func uninstallRequiresABundleIdentifier() throws {
        #expect(try parse(["uninstall", "com.example.MyApp"], as: UninstallCommand.self).bundleIdentifier == "com.example.MyApp")
        #expect(exitCodeOfParsing(["uninstall"]) == .validationFailure)
        #expect(exitCodeOfParsing(["uninstall", ""]) == .validationFailure)
        #expect(exitCodeOfParsing(["uninstall", "  "]) == .validationFailure)
    }

    @Test("orientation takes an optional hyphenated name")
    func orientationCommandAcceptsHyphenatedNames() throws {
        #expect(try parse(["orientation"], as: OrientationCommand.self).orientationName == nil)
        for name in OrientationName.allCases {
            let command = try parse(["orientation", name.rawValue], as: OrientationCommand.self)
            #expect(command.orientationName == name)
            #expect(OrientationName(name.orientation) == name)
        }
        #expect(try parse(["orientation", "landscape-left"], as: OrientationCommand.self).orientationName?.orientation == .landscapeLeft)
        #expect(exitCodeOfParsing(["orientation", "landscapeLeft"]) == .validationFailure)
        #expect(exitCodeOfParsing(["orientation", "sideways"]) == .validationFailure)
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
        ["drag", "0", "0", "1", "1", "--hold", "0"],
        ["drag", "0", "0", "1", "1", "--duration", "0"],
    ])
    func rejectsNonPositiveDurations(arguments: [String]) {
        #expect(exitCodeOfParsing(arguments) == .validationFailure)
    }

    @Test("a negative number after a numeric option is that option's value, so rotate turns counterclockwise")
    func negativeRadiansTurnCounterclockwise() throws {
        let rotate = try parse(["rotate", "400", "800", "--radians", "-0.5"], as: RotateCommand.self)
        #expect(rotate.radians == -0.5)
    }

    @Test("a negative number after a numeric option is refused for what it is, not as a missing value", arguments: [
        (["tap", "1", "2", "--settle-duration", "-1"], "--settle-duration must be zero or a positive number"),
        (["tap", "1", "2", "--screenshot", "/tmp/device-use-after.png", "--screenshot-delay", "-1"], "--screenshot-delay must be zero or a positive number"),
        (["long-press", "1", "2", "--duration", "-1"], "--duration must be a positive number"),
        (["swipe", "0", "0", "1", "1", "--duration", "-1"], "--duration must be a positive number"),
        (["drag", "0", "0", "1", "1", "--hold", "-1"], "--hold must be a positive number"),
        (["drag", "0", "0", "1", "1", "--duration", "-1"], "--duration must be a positive number"),
        (["pinch", "10", "10", "--scale", "-2"], "--scale must be a positive number"),
        (["pinch", "10", "10", "--scale", "2", "--duration", "-1"], "--duration must be a positive number"),
        (["rotate", "10", "10", "--radians", "1", "--duration", "-1"], "--duration must be a positive number"),
        (["button", "home", "--duration", "-1"], "--duration must be a positive number"),
        (["wait-for-text", "OK", "--timeout", "-1"], "--timeout must be zero or a positive number"),
        (["wait-for-stable-screen", "--for", "-1"], "--for must be a positive number"),
        (["wait-for-stable-screen", "--timeout", "-1"], "--timeout must be a positive number"),
    ])
    func negativeNumbersAreRefusedForWhatTheyAre(arguments: [String], expectedMessage: String) {
        let message = messageOfParsing(arguments)
        #expect(message?.contains(expectedMessage) == true, "\(arguments.joined(separator: " ")) printed \(message ?? "nothing")")
        #expect(exitCodeOfParsing(arguments) == .validationFailure)
    }

    @Test("type and paste need the text either as an argument or from standard input")
    func requiresTextFromExactlyOneSource() throws {
        #expect(exitCodeOfParsing(["type"]) == .validationFailure)
        #expect(exitCodeOfParsing(["paste", "hello", "--stdin"]) == .validationFailure)
        let paste = try parse(["paste", "--", "-starts with a hyphen"], as: PasteCommand.self)
        #expect(paste.text == "-starts with a hyphen")
    }

    // MARK: - --screenshot

    /// One invocation of every input step other than `screenshot`; `install` gets the app at `applicationPath`.
    private static func screenshotAfterInputCommandArguments(applicationPath: String) -> [[String]] {
        [
            ["tap", "100", "100"],
            ["double-tap", "100", "100"],
            ["long-press", "100", "100"],
            ["swipe", "700", "900", "100", "900"],
            ["drag", "700", "600", "700", "1200"],
            ["pinch", "414", "896", "--scale", "2"],
            ["rotate", "414", "896", "--radians", "1"],
            ["touch", "300,900", "0"],
            ["button", "home"],
            ["type", "hello"],
            ["key", "return"],
            ["paste", "hello"],
            ["install", applicationPath],
            ["launch", "com.example.MyApp"],
            ["terminate", "com.example.MyApp"],
            ["uninstall", "com.example.MyApp"],
            ["open-url", "https://www.apple.com"],
            ["orientation"],
        ]
    }

    /// An app bundle `install` accepts, inside `folder`.
    private func applicationBundle(in folder: TemporaryFolder) throws -> String {
        let applicationURL = folder.url.appending(path: "MyApp.app")
        try FileManager.default.createDirectory(at: applicationURL, withIntermediateDirectories: true)
        let propertyList = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "com.example.MyApp"], format: .xml, options: 0)
        try propertyList.write(to: applicationURL.appending(path: "Info.plist"))
        return applicationURL.path(percentEncoded: false)
    }

    @Test("every input step but screenshot, find-text, wait-for-text and wait-for-stable-screen takes --screenshot and --screenshot-delay")
    func everyStepCommandExceptScreenshotOffersTheOption() throws {
        let folder = try TemporaryFolder()
        let commandArguments = Self.screenshotAfterInputCommandArguments(applicationPath: try applicationBundle(in: folder))

        let inputStepNames = DeviceUseCommandLine.configuration.subcommands
            .filter { subcommand in subcommand is any InputStep.Type }
            .compactMap { subcommand in subcommand.configuration.commandName }
        // `screenshot`, `find-text` and `wait-for-text` send no input, so there is nothing to take a screenshot
        // after: `screenshot` saves the screenshot it takes, `find-text` the screenshot it reads (its own
        // `--screenshot`, without a delay), and `wait-for-text` only reads the screen until the text appears or
        // goes away (see TextCommandTests); `wait-for-stable-screen` saves the still screenshot it ended on with
        // its own `--screenshot` (see WaitForStableScreenCommandTests).
        #expect(Set(commandArguments.map { arguments in arguments[0] })
            == Set(inputStepNames).subtracting(["screenshot", "find-text", "wait-for-text", "wait-for-stable-screen"]))

        for arguments in commandArguments {
            let subcommand = try #require(DeviceUseCommandLine.configuration.subcommands.first { subcommand in
                subcommand.configuration.commandName == arguments[0]
            })
            let help = DeviceUseCommandLine.helpMessage(for: subcommand)
            #expect(help.contains("--screenshot <"), "\(arguments[0]) --help lists --screenshot")
            #expect(help.contains("--screenshot-delay <"), "\(arguments[0]) --help lists --screenshot-delay")

            let plainStep = try #require(try DeviceUseCommandLine.parseAsRoot(arguments) as? any InputStep)
            #expect(plainStep.screenshotAfterInput?.request == nil, "\(arguments[0]) asks for no screenshot by default")

            let screenshotStep = try #require(
                try DeviceUseCommandLine.parseAsRoot(arguments + ["--screenshot", folder.pngPath]) as? any InputStep)
            #expect(
                screenshotStep.screenshotAfterInput?.request
                    == ScreenshotRequest(destination: ScreenshotDestination(path: folder.pngPath), delay: .milliseconds(500)),
                "\(arguments[0]) --screenshot asks for a screenshot")
        }

        #expect(!DeviceUseCommandLine.helpMessage(for: ScreenshotCommand.self).contains("--screenshot"))
        #expect(try parse(["screenshot", folder.pngPath], as: ScreenshotCommand.self).screenshotAfterInput == nil)
        #expect(exitCodeOfParsing(["screenshot", folder.pngPath, "--screenshot", folder.path(of: "other.png")]) == .validationFailure)
    }

    @Test("--screenshot-delay takes zero or a positive number of seconds")
    func screenshotDelayIsReadInSeconds() throws {
        let folder = try TemporaryFolder()
        let step = try #require(
            try DeviceUseCommandLine.parseAsRoot(["tap", "1", "2", "--screenshot", folder.pngPath, "--screenshot-delay", "1.25"])
                as? any InputStep)
        #expect(step.screenshotAfterInput?.request?.delay == .milliseconds(1250))
        let immediate = try #require(
            try DeviceUseCommandLine.parseAsRoot(["tap", "1", "2", "--screenshot", folder.pngPath, "--screenshot-delay", "0"])
                as? any InputStep)
        #expect(immediate.screenshotAfterInput?.request?.delay == .zero)
        for badDelay in ["-0.5", "nan", "inf"] {
            #expect(
                exitCodeOfParsing(["tap", "1", "2", "--screenshot", folder.pngPath, "--screenshot-delay", badDelay]) == .validationFailure,
                "--screenshot-delay \(badDelay) is a usage error")
        }
    }

    @Test("a --screenshot-delay longer than a day is a usage error, not a crash after the input")
    func screenshotDelayLongerThanADayIsAUsageError() throws {
        let folder = try TemporaryFolder()
        for longDelay in ["86400.5", "1e21"] {
            #expect(
                exitCodeOfParsing(["tap", "1", "2", "--screenshot", folder.pngPath, "--screenshot-delay", longDelay]) == .validationFailure,
                "--screenshot-delay \(longDelay) is a usage error")
        }
        let longest = try #require(
            try DeviceUseCommandLine.parseAsRoot(["tap", "1", "2", "--screenshot", folder.pngPath, "--screenshot-delay", "86400"])
                as? any InputStep)
        #expect(longest.screenshotAfterInput?.request?.delay == .seconds(86400))
    }

    @Test("a screenshot path that is an existing folder is a usage error before anything connects")
    func screenshotPathThatIsAFolderIsAUsageError() throws {
        let folder = try TemporaryFolder()
        let folderPath = folder.url.path(percentEncoded: false)
        #expect(exitCodeOfParsing(["screenshot", folderPath]) == .validationFailure)
        #expect(exitCodeOfParsing(["tap", "1", "2", "--screenshot", folderPath]) == .validationFailure)
    }

    @Test("a screenshot path that ends in a slash names a folder and is a usage error, even when it does not exist")
    func screenshotPathEndingInASlashIsAUsageError() throws {
        let folder = try TemporaryFolder()
        let missingFolderPath = folder.path(of: "missing") + "/"
        #expect(exitCodeOfParsing(["screenshot", missingFolderPath]) == .validationFailure)
        #expect(exitCodeOfParsing(["tap", "1", "2", "--screenshot", missingFolderPath]) == .validationFailure)
    }

    @Test("an empty screenshot path is a usage error before anything connects")
    func emptyScreenshotPathIsAUsageError() {
        #expect(exitCodeOfParsing(["screenshot", ""]) == .validationFailure)
        #expect(exitCodeOfParsing(["tap", "1", "2", "--screenshot", ""]) == .validationFailure)
    }

    @Test("durations longer than a day are usage errors, not crashes", arguments: [
        ["long-press", "1", "2", "--duration", "1e21"],
        ["swipe", "1", "2", "3", "4", "--duration", "1e21"],
        ["drag", "1", "2", "3", "4", "--hold", "1e21"],
        ["pinch", "100", "100", "--scale", "2", "--duration", "1e21"],
        ["button", "home", "--duration", "1e21"],
        ["touch", "1,2", "1e21"],
        ["tap", "1", "2", "--settle-duration", "1e21"],
    ])
    func durationsLongerThanADayAreUsageErrors(arguments: [String]) {
        #expect(exitCodeOfParsing(arguments) == .validationFailure)
    }

    @Test("--screenshot-delay without --screenshot is a usage error")
    func screenshotDelayWithoutScreenshotIsAUsageError() {
        #expect(exitCodeOfParsing(["tap", "1", "2", "--screenshot-delay", "1"]) == .validationFailure)
        #expect(exitCodeOfParsing(["orientation", "--screenshot-delay", "0"]) == .validationFailure)
    }

    @Test("a --screenshot path in a missing folder is a usage error, reported before anything connects")
    func missingScreenshotFolderIsAUsageErrorBeforeConnecting() {
        let arguments = ["tap", "1", "2", "--screenshot", "/no-such-folder-for-device-use/after.png"]
        #expect(exitCodeOfParsing(arguments) == .validationFailure)
        do {
            _ = try DeviceUseCommandLine.parseAsRoot(arguments)
            Issue.record("parsing \(arguments) should fail")
        } catch {
            #expect(DeviceUseCommandLine.message(for: error).contains("The folder for /no-such-folder-for-device-use/after.png does not exist."))
        }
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

extension CommandLineParsingTests {
    @Test("key says which modifiers it held, in the order --modifiers lists them in its help")
    func keyReportsItsModifiers() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock)

        let plain = try parse(["key", "return"], as: KeyCommand.self)
        let inputMethodSwitch = try parse(["key", "space", "--modifiers", "control"], as: KeyCommand.self)
        let shortcut = try parse(["key", "v", "--modifiers", "shift,command"], as: KeyCommand.self)
        let threeModifiers = try parse(["key", "a", "--modifiers", "control,option,command"], as: KeyCommand.self)

        #expect(try await plain.perform(on: session) == "Pressed key return")
        #expect(try await inputMethodSwitch.perform(on: session) == "Pressed key space with control")
        #expect(try await shortcut.perform(on: session) == "Pressed key v with command and shift")
        #expect(try await threeModifiers.perform(on: session) == "Pressed key a with command, option and control")
        // Four keys, each pressed and released, plus every modifier held around its key.
        #expect(transport.takeEvents().filter { event in if case .key = event { true } else { false } }.count == 2 * (4 + 1 + 2 + 3))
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
        let error = DeviceUseError(.deviceNotFound, #"No physical device matches "Lab iPhone"."#)
        let output = CommandOutput.render(failure: error, json: true)
        #expect(output == #"{"error":{"code":"deviceNotFound","message":"No physical device matches \"Lab iPhone\"."},"ok":false}"#)
    }

    @Test("without --json a failure is one readable line")
    func humanReadableFailure() {
        let error = DeviceUseError(.deviceNotConnected, "Test iPhone is paired but not connected.")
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
