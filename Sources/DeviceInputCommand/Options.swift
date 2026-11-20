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
