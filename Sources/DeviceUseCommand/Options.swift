import ArgumentParser
import DeviceUse
import Foundation

/// Options every input command shares.
struct SessionOptions: ParsableArguments {
    @Option(help: "The device, by name, UDID, ECID, serial number or CoreDevice identifier. Optional when exactly one device is connected.")
    var device: String?

    @Flag(help: "Print the result as a JSON object.")
    var json = false

    @Option(
        name: .customLong("settle-duration"),
        parsing: .unconditional,
        help: ArgumentHelp("Seconds to wait after the final barrier before exiting (default 0.1). For measuring delivery.", visibility: .hidden))
    var settleDuration: Double?

    func validate() throws {
        if let settleDuration {
            _ = try secondsDuration(settleDuration, optionName: "--settle-duration", allowingZero: true)
        }
    }

    var configuration: InputSession.Configuration {
        var configuration = InputSession.Configuration()
        if let settleDuration {
            configuration.settleDuration = .seconds(settleDuration)
        }
        return configuration
    }
}

/// `--screenshot` and `--screenshot-delay`: a screenshot taken after the step's input was delivered. Every
/// input step but `screenshot` includes it.
struct ScreenshotAfterInputOptions: ParsableArguments {
    @Option(help: ArgumentHelp(
        "Save a full-resolution screenshot here after the input was delivered. An existing file is replaced; the folder must exist.",
        valueName: "path"))
    var screenshot: String?

    @Option(
        name: .customLong("screenshot-delay"),
        parsing: .unconditional,
        help: ArgumentHelp("Seconds to wait between the input and the screenshot (default 0.5).", valueName: "seconds"))
    var screenshotDelay: Double?

    /// How long to wait before the screenshot when `--screenshot-delay` is not given.
    static let defaultDelay = Duration.milliseconds(500)

    func validate() throws {
        guard let screenshot else {
            if screenshotDelay != nil {
                throw ValidationError("--screenshot-delay needs --screenshot.")
            }
            return
        }
        if let screenshotDelay {
            _ = try secondsDuration(screenshotDelay, optionName: "--screenshot-delay", allowingZero: true)
        }
        _ = try ScreenshotDestination(validating: screenshot)
    }

    /// The screenshot asked for, or `nil` when there is none. ``validate()`` has already checked the folder.
    var request: ScreenshotRequest? {
        screenshot.map { path in
            ScreenshotRequest(
                destination: ScreenshotDestination(path: path),
                delay: screenshotDelay.map { seconds in .seconds(seconds) } ?? Self.defaultDelay)
        }
    }
}

/// A screenshot to take after a step's input: where to write it and how long to wait first.
struct ScreenshotRequest: Equatable {
    var destination: ScreenshotDestination
    var delay: Duration
}

/// The unit of the coordinates on the command line.
enum CoordinateSpace: String, ExpressibleByArgument, CaseIterable {
    case pixels
    case points
    case normalized

    func location(x: Double, y: Double, orientation: ScreenOrientation) -> ScreenLocation {
        switch self {
        case .pixels: .pixels(x: x, y: y, orientation: orientation)
        case .points: .points(x: x, y: y, orientation: orientation)
        case .normalized: .normalized(x: x, y: y, orientation: orientation)
        }
    }
}

/// `--space` and `--orientation`: the unit of the coordinates and the orientation to read them in. Every
/// command that takes coordinates includes it.
struct CoordinateFrameOptions: ParsableArguments {
    @Option(help: "The unit of the coordinates.")
    var space: CoordinateSpace = .pixels

    @OptionGroup var screenOrientationOption: ScreenOrientationOption

    /// The orientation to read the coordinates in on `session`: the one `--orientation` names, or with
    /// `auto` the interface's, read afresh when ``InputStepContext/readsScreenOrientationFreshly`` is set.
    func screenOrientation(on session: InputSession) async throws -> ScreenOrientation {
        try await screenOrientationOption.resolved(on: session, freshly: InputStepContext.readsScreenOrientationFreshly)
    }

    /// The orientation to read the coordinates in when the interface is turned `interfaceOrientation`.
    func screenOrientation(interfaceOrientation: ScreenOrientation) throws -> ScreenOrientation {
        try screenOrientationOption.coordinateOrientation.resolved(interfaceOrientation: interfaceOrientation)
    }

    func location(x: Double, y: Double, in orientation: ScreenOrientation) -> ScreenLocation {
        space.location(x: x, y: y, orientation: orientation)
    }
}

/// How `--orientation` says to read coordinates: in the orientation the interface is in, or in one given.
enum CoordinateOrientation: Equatable {
    /// `auto`: the orientation the device's interface is in.
    case automatic
    /// The orientation of the screenshot the coordinates were read off, such as `landscape-left`.
    case fixed(ScreenOrientation)

    /// The orientation to read coordinates in when the interface is turned `interfaceOrientation`.
    func resolved(interfaceOrientation: ScreenOrientation) -> ScreenOrientation {
        switch self {
        case .automatic: interfaceOrientation
        case .fixed(let orientation): orientation
        }
    }
}

/// `--orientation`: how to read coordinates, `auto` (the default) for the orientation the interface is in,
/// or the orientation of the screenshot they were read off. The coordinate commands read their coordinates
/// in it; `find-text` converts the lines it reads to portrait with it.
struct ScreenOrientationOption: ParsableArguments {
    /// `--orientation` as written, before face-up and face-down are turned away.
    enum Argument: Equatable {
        case automatic
        case named(OrientationName)
    }

    // The transform keeps ArgumentParser from listing every `OrientationName`, face-up and face-down
    // included, as a value; `validate()` turns those two away with a hint.
    @Option(
        help: ArgumentHelp(
            "How to read the coordinates, and the lines --text and find-text read: auto for the orientation the interface is in, or the orientation of the screenshot they were read off, \(Self.screenOrientationNames). Positions on it are converted to the native portrait orientation. (default: auto)",
            valueName: "orientation"),
        completion: .list(["auto", "portrait", "portrait-upside-down", "landscape-left", "landscape-right"]),
        transform: { name in
            if name == Self.automaticName {
                return .automatic
            }
            guard let orientationName = OrientationName(rawValue: name) else {
                throw ValidationError("expected auto, \(Self.screenOrientationNames)")
            }
            return .named(orientationName)
        })
    var orientation: Argument = .automatic

    /// How `--orientation` spells ``CoordinateOrientation/automatic``.
    private static let automaticName = "auto"

    /// The orientations that say which way the screen is turned, as the command line spells them.
    private static let screenOrientationNames = "portrait, portrait-upside-down, landscape-left or landscape-right"

    func validate() throws {
        _ = try coordinateOrientation
    }

    /// What `--orientation` says; a usage error for `face-up` and `face-down`, which do not say which way the
    /// screen is turned.
    var coordinateOrientation: CoordinateOrientation {
        get throws {
            switch orientation {
            case .automatic:
                return .automatic
            case .named(let orientationName):
                guard let screenOrientation = ScreenOrientation(orientationName.orientation) else {
                    throw ValidationError(
                        "--orientation \(orientationName.rawValue) does not say which way the screen is turned; give the orientation the screenshot was taken in: \(Self.screenOrientationNames).")
                }
                return .fixed(screenOrientation)
            }
        }
    }

    /// The orientation to read coordinates in on `session`: the one `--orientation` names, or with `auto`
    /// the interface's. `freshly` reads it from the device (about 0.3 seconds), for a step that may follow
    /// a turn of the interface; otherwise it is the orientation the session started in, which costs nothing.
    func resolved(on session: InputSession, freshly: Bool) async throws -> ScreenOrientation {
        let coordinateOrientation = try coordinateOrientation
        // A named orientation does not depend on the interface, so only `auto` pays for reading the device.
        let interfaceOrientation = freshly && coordinateOrientation == .automatic
            ? try await session.screenOrientation
            : session.screenOrientationAtStart
        return coordinateOrientation.resolved(interfaceOrientation: interfaceOrientation)
    }

    /// Takes a screenshot and recognizes its text, with the orientation to convert the lines in: the one
    /// `--orientation` names, or with `auto` the interface's, read from the device after the screenshot
    /// whether or not ``InputStepContext/readsScreenOrientationFreshly`` is set.
    ///
    /// - Throws: ``DeviceUseError/Code/locationOutOfBounds`` with `auto` when the screenshot's shape still
    ///   disagrees with the interface's orientation a second later, as while the interface turns.
    func readTextOnScreen(on session: InputSession, languages: [Locale.Language]) async throws -> OrientedTextOnScreen {
        switch try coordinateOrientation {
        case .automatic:
            return try await session.readTextOnScreenInInterfaceOrientation(languages: languages)
        case .fixed(let orientation):
            return OrientedTextOnScreen(textOnScreen: try await session.readTextOnScreen(languages: languages), orientation: orientation)
        }
    }
}

/// `--language`: the languages text recognition tries, in place of the default list.
struct TextRecognitionOptions: ParsableArguments {
    @Option(
        name: .customLong("language"),
        help: ArgumentHelp(
            "A language to recognize, such as zh-Hans or en-US. Repeat it for several, the most likely first; together they replace the default list, zh-Hans, zh-Hant, ja-JP, ko-KR, en-US.",
            valueName: "language"))
    var languageIdentifiers: [String] = []

    func validate() throws {
        if languageIdentifiers.contains(where: { identifier in identifier.allSatisfy(\.isWhitespace) }) {
            throw ValidationError("--language needs a language identifier, such as zh-Hans or en-US.")
        }
    }

    /// The languages to recognize, most likely first.
    var languages: [Locale.Language] {
        guard !languageIdentifiers.isEmpty else {
            return TextRecognitionLanguages.standard
        }
        return languageIdentifiers.map { identifier in Locale.Language(identifier: identifier) }
    }
}

/// One point on the screen: `<x> <y>`, the unit they are in and the orientation they were read in.
struct LocationArguments: ParsableArguments {
    @Argument(help: "Horizontal coordinate, from the left edge.")
    var x: Double

    @Argument(help: "Vertical coordinate, from the top edge.")
    var y: Double

    @OptionGroup var coordinateFrame: CoordinateFrameOptions

    /// The point, read in `orientation`.
    func location(in orientation: ScreenOrientation) -> ScreenLocation {
        coordinateFrame.location(x: x, y: y, in: orientation)
    }
}

/// What `tap`, `double-tap` and `long-press` touch: a point given as `<x> <y>`, or the middle of the one line
/// of text on the screen that reads `--text`. One of the two, never both.
struct TargetArguments: ParsableArguments {
    @Argument(help: "Horizontal coordinate, from the left edge. Leave both coordinates out with --text.")
    var x: Double?

    @Argument(help: "Vertical coordinate, from the top edge.")
    var y: Double?

    @Option(help: ArgumentHelp(
        "Touch the middle of the line of text on the screen that reads this, instead of a point. Takes a screenshot and recognizes its text first; whitespace, letter case and character width are ignored, and a line equal to the text wins over lines that only contain it. Touches nothing when no line or several lines read it.",
        valueName: "text"))
    var text: String?

    @OptionGroup var recognition: TextRecognitionOptions
    @OptionGroup var coordinateFrame: CoordinateFrameOptions

    func validate() throws {
        guard let text else {
            guard x != nil, y != nil else {
                throw ValidationError(Self.missingTargetMessage)
            }
            if !recognition.languageIdentifiers.isEmpty {
                throw ValidationError("--language needs --text.")
            }
            return
        }
        if x != nil || y != nil {
            throw ValidationError("Give either <x> <y> or --text, not both.")
        }
        if text.allSatisfy(\.isWhitespace) {
            throw ValidationError("The text to touch is empty; give the text, or the point as <x> <y>.")
        }
        if coordinateFrame.space != .pixels {
            throw ValidationError("--space applies to <x> <y>, not --text.")
        }
    }

    private static let missingTargetMessage = "Give the point to touch as <x> <y>, or the text to touch with --text."

    /// The point `<x> <y>` name, read in `orientation`; `nil` with `--text`.
    func location(in orientation: ScreenOrientation) -> ScreenLocation? {
        guard let x, let y else { return nil }
        return coordinateFrame.location(x: x, y: y, in: orientation)
    }

    /// Where to touch on `session`'s device: the point `<x> <y>` name, read in the orientation `--orientation`
    /// resolves to, or the middle of the one line that reads `--text` on a new screenshot, converted with
    /// the orientation `--orientation` names or, with `auto`, the one the interface was in.
    ///
    /// - Throws: ``DeviceUseError/Code/textNotFound`` when no line reads the text,
    ///   ``DeviceUseError/Code/multipleTextsMatched`` when several do, and
    ///   ``DeviceUseError/Code/locationOutOfBounds`` when a named `--orientation` disagrees with the
    ///   screenshot's shape, or with `auto` when the interface is still turning a second later.
    func touchTarget(on session: InputSession) async throws -> TouchTarget {
        if x != nil, y != nil {
            let orientation = try await coordinateFrame.screenOrientation(on: session)
            if let location = location(in: orientation) {
                return TouchTarget(location: location)
            }
        }
        guard let text else {
            throw ValidationError(Self.missingTargetMessage)
        }
        let reading = try await coordinateFrame.screenOrientationOption.readTextOnScreen(on: session, languages: recognition.languages)
        try reading.textOnScreen.screenshot.checkOrientation(reading.orientation, allowingPortraitForLandscape: false)
        let line = try session.onlyLine(reading: text, in: reading.textOnScreen)
        return TouchTarget(location: line.location(orientation: reading.orientation), line: line)
    }
}

/// Where a touch command touches, and the line of text it found there, if it looked for one.
struct TouchTarget: CustomStringConvertible {
    var location: ScreenLocation
    /// The line whose middle ``location`` is; `nil` for a point given as coordinates.
    var line: RecognizedText? = nil

    /// Such as `pixel (509.0, 818.0)`, or `"设置" at pixel (126.0, 1117.0)` for a line of text.
    var description: String {
        guard let line else { return location.description }
        return "\"\(line.string)\" at \(location)"
    }
}

/// The longest duration the command line accepts, in seconds: a day. `Duration.seconds(_:)` traps on values
/// far beyond it, so a mistyped `1e21` must be refused while parsing, before anything is sent.
let longestAcceptedSeconds: Double = 86_400

/// Reads a duration given in seconds on the command line: positive (or zero when `allowingZero`) and at
/// most ``longestAcceptedSeconds``.
func secondsDuration(_ seconds: Double, optionName: String, allowingZero: Bool = false) throws -> Duration {
    // NaN fails every comparison, and infinity fails the upper bound.
    let isAboveLowerBound = allowingZero ? seconds >= 0 : seconds > 0
    guard isAboveLowerBound, seconds <= longestAcceptedSeconds else {
        let lowerBound = allowingZero ? "zero or a positive" : "a positive"
        throw ValidationError("\(optionName) must be \(lowerBound) number of seconds, at most \(Int(longestAcceptedSeconds)) (a day).")
    }
    return .seconds(seconds)
}

/// `duration` rounded to hundredths of a second, so the time a wait took reads as `2.35 seconds`.
func roundedToHundredthsOfASecond(_ duration: Duration) -> Duration {
    .milliseconds(Int((duration / .milliseconds(10)).rounded()) * 10)
}

/// Reads all of standard input as UTF-8 text.
func readStandardInput() throws -> String {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    guard let text = String(data: data, encoding: .utf8) else {
        throw ValidationError("Standard input is not valid UTF-8.")
    }
    return text
}

/// Reads the arguments of `touch`: keyframes and durations in turn, each keyframe `x,y` for one finger or
/// `x,y+x,y` for two.
enum TouchKeyframeArgument {
    /// The keyframes `arguments` give, their coordinates in `space` read in `orientation`.
    static func keyframes(parsing arguments: [String], space: CoordinateSpace, orientation: ScreenOrientation) throws -> [TouchKeyframe] {
        guard !arguments.isEmpty, arguments.count.isMultiple(of: 2) else {
            throw ValidationError(
                "touch takes keyframes and durations in turn, such as 300,900 0.5 500,900 0; got \(arguments.count) arguments.")
        }
        var keyframes: [TouchKeyframe] = []
        for pairStart in stride(from: 0, to: arguments.count, by: 2) {
            let locations = try self.locations(
                parsing: arguments[pairStart], argumentNumber: pairStart + 1, space: space, orientation: orientation)
            if let firstKeyframe = keyframes.first, firstKeyframe.locations.count != locations.count {
                throw ValidationError(
                    "argument \(pairStart + 1): every keyframe must place as many fingers as the first, \(firstKeyframe.locations.count).")
            }
            let durationArgument = arguments[pairStart + 1]
            guard let seconds = Double(durationArgument), seconds >= 0, seconds.isFinite else {
                throw ValidationError(
                    "argument \(pairStart + 2): expected the seconds until the next keyframe, such as 0.5 or 0, not \"\(durationArgument)\".")
            }
            guard let duration = try? secondsDuration(seconds, optionName: "", allowingZero: true) else {
                throw ValidationError(
                    "argument \(pairStart + 2): the seconds until the next keyframe can be at most \(Int(longestAcceptedSeconds)) (a day), not \"\(durationArgument)\".")
            }
            keyframes.append(TouchKeyframe(locations: locations, duration: duration))
        }
        return keyframes
    }

    private static func locations(
        parsing argument: String,
        argumentNumber: Int,
        space: CoordinateSpace,
        orientation: ScreenOrientation
    ) throws -> [ScreenLocation] {
        let fingers = argument.split(separator: "+", omittingEmptySubsequences: false)
        let coordinates = fingers.map { finger in
            finger.split(separator: ",", omittingEmptySubsequences: false).map { Double($0) }
        }
        guard (1...2).contains(fingers.count),
              coordinates.allSatisfy({ $0.count == 2 && $0.allSatisfy { $0?.isFinite == true } })
        else {
            throw ValidationError(
                "argument \(argumentNumber): expected a keyframe like 300,900 or 300,900+528,900, not \"\(argument)\".")
        }
        return coordinates.map { pair in space.location(x: pair[0]!, y: pair[1]!, orientation: orientation) }
    }
}

/// `--region x,y,width,height`: a rectangle of whole pixels on a screenshot, measured from its top-left
/// corner, as the screenshot shows the screen (landscape included).
enum PixelRegionArgument {
    /// How help text names the value.
    static let valueName = "x,y,width,height"

    /// The largest number `--region` takes, well beyond any screen's pixels; larger numbers are a typo.
    static let largestPixel = 100_000

    /// Reads `x,y,width,height`; a usage error unless all four are whole numbers from 0 to ``largestPixel``,
    /// with width and height above 0. Whether the rectangle fits on the screenshot is known only once it is
    /// taken.
    static func parse(_ text: String) throws -> CGRect {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false).map { part in Int(part) }
        let acceptedValues = 0...largestPixel
        guard parts.count == 4,
              let left = parts[0], let top = parts[1], let width = parts[2], let height = parts[3],
              [left, top, width, height].allSatisfy(acceptedValues.contains), width > 0, height > 0
        else {
            throw ValidationError(
                "--region takes x,y,width,height in whole pixels, such as 0,992,828,800; width and height must be positive, and no number above \(largestPixel).")
        }
        return CGRect(x: left, y: top, width: width, height: height)
    }
}

/// A region as results report it, in JSON as `{"x": …, "y": …, "width": …, "height": …}`.
struct PixelRegionRecord: Encodable, Equatable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int

    init(_ region: CGRect) {
        x = Int(region.minX)
        y = Int(region.minY)
        width = Int(region.width)
        height = Int(region.height)
    }
}
