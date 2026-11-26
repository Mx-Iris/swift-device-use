import ArgumentParser
import DeviceInput
import Foundation

/// Options every input command shares.
struct SessionOptions: ParsableArguments {
    @Option(help: "The device, by name, UDID, ECID, serial number or CoreDevice identifier. Optional when exactly one device is connected.")
    var device: String?

    @Flag(help: "Print the result as a JSON object.")
    var json = false

    @Option(
        name: .customLong("settle-duration"),
        help: ArgumentHelp("Seconds to wait after the final barrier before exiting (default 0.1). For measuring delivery.", visibility: .hidden))
    var settleDuration: Double?

    func validate() throws {
        if let settleDuration, !(settleDuration >= 0 && settleDuration.isFinite) {
            throw ValidationError("--settle-duration must be zero or a positive number of seconds.")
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

/// The unit of the coordinates on the command line.
enum CoordinateSpace: String, ExpressibleByArgument, CaseIterable {
    case pixels
    case points
    case normalized

    func location(x: Double, y: Double) -> ScreenLocation {
        switch self {
        case .pixels: .pixels(x: x, y: y)
        case .points: .points(x: x, y: y)
        case .normalized: .normalized(x: x, y: y)
        }
    }
}

/// One point on the screen: `<x> <y>` and the unit they are in.
struct LocationArguments: ParsableArguments {
    @Argument(help: "Horizontal coordinate, from the left edge.")
    var x: Double

    @Argument(help: "Vertical coordinate, from the top edge.")
    var y: Double

    @Option(help: "The unit of the coordinates.")
    var space: CoordinateSpace = .pixels

    var location: ScreenLocation {
        space.location(x: x, y: y)
    }
}

/// Reads a duration given in seconds on the command line.
func secondsDuration(_ seconds: Double, optionName: String) throws -> Duration {
    guard seconds > 0, seconds.isFinite else {
        throw ValidationError("\(optionName) must be a positive number of seconds.")
    }
    return .seconds(seconds)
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
    static func keyframes(parsing arguments: [String], in space: CoordinateSpace) throws -> [TouchKeyframe] {
        guard !arguments.isEmpty, arguments.count.isMultiple(of: 2) else {
            throw ValidationError(
                "touch takes keyframes and durations in turn, such as 300,900 0.5 500,900 0; got \(arguments.count) arguments.")
        }
        var keyframes: [TouchKeyframe] = []
        for pairStart in stride(from: 0, to: arguments.count, by: 2) {
            let locations = try self.locations(parsing: arguments[pairStart], argumentNumber: pairStart + 1, in: space)
            if let firstKeyframe = keyframes.first, firstKeyframe.locations.count != locations.count {
                throw ValidationError(
                    "argument \(pairStart + 1): every keyframe must place as many fingers as the first, \(firstKeyframe.locations.count).")
            }
            let durationArgument = arguments[pairStart + 1]
            guard let seconds = Double(durationArgument), seconds >= 0, seconds.isFinite else {
                throw ValidationError(
                    "argument \(pairStart + 2): expected the seconds until the next keyframe, such as 0.5 or 0, not \"\(durationArgument)\".")
            }
            keyframes.append(TouchKeyframe(locations: locations, duration: .seconds(seconds)))
        }
        return keyframes
    }

    private static func locations(parsing argument: String, argumentNumber: Int, in space: CoordinateSpace) throws -> [ScreenLocation] {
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
        return coordinates.map { pair in space.location(x: pair[0]!, y: pair[1]!) }
    }
}
