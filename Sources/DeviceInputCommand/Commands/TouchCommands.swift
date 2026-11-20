import ArgumentParser
import DeviceInput

struct TapCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "tap", abstract: "Touch the screen briefly at a point.")

    @OptionGroup var location: LocationArguments
    @OptionGroup var options: SessionOptions

    func run() async throws {
        let location = location.location
        try await performInput("tap", options: options) { session in
            try await session.tap(at: location)
            return "Tapped \(location)"
        }
    }
}

struct LongPressCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "long-press", abstract: "Touch and hold the screen at a point.")

    @OptionGroup var location: LocationArguments

    @Option(help: "How long to hold, in seconds.")
    var duration: Double = 0.8

    @OptionGroup var options: SessionOptions

    func validate() throws {
        _ = try secondsDuration(duration, optionName: "--duration")
    }

    func run() async throws {
        let location = location.location
        let holdDuration = try secondsDuration(duration, optionName: "--duration")
        try await performInput("long-press", options: options) { session in
            try await session.press(at: location, forDuration: holdDuration)
            return "Pressed \(location) for \(holdDuration)"
        }
    }
}

struct SwipeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "swipe",
        abstract: "Move one finger in a straight line.",
        discussion: "To scroll content down, swipe upwards: the finger moves from a larger y to a smaller one.")

    @Argument(help: "Starting horizontal coordinate.")
    var fromX: Double
    @Argument(help: "Starting vertical coordinate.")
    var fromY: Double
    @Argument(help: "Ending horizontal coordinate.")
    var toX: Double
    @Argument(help: "Ending vertical coordinate.")
    var toY: Double

    @Option(help: "The unit of the coordinates.")
    var space: CoordinateSpace = .pixels

    @Option(help: "How long the movement takes, in seconds.")
    var duration: Double = 0.3

    @OptionGroup var options: SessionOptions

    func validate() throws {
        _ = try secondsDuration(duration, optionName: "--duration")
    }

    func run() async throws {
        let start = space.location(x: fromX, y: fromY)
        let end = space.location(x: toX, y: toY)
        let movementDuration = try secondsDuration(duration, optionName: "--duration")
        try await performInput("swipe", options: options) { session in
            try await session.swipe(from: start, to: end, duration: movementDuration)
            return "Swiped from \(start) to \(end)"
        }
    }
}

struct PinchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pinch",
        abstract: "Pinch two fingers around a point: --scale above 1 zooms in, below 1 zooms out.")

    @OptionGroup var center: LocationArguments

    @Option(help: "How much the distance between the fingers changes, such as 2 or 0.5.")
    var scale: Double

    @Option(help: "How long the movement takes, in seconds.")
    var duration: Double = 0.4

    @OptionGroup var options: SessionOptions

    func validate() throws {
        guard scale > 0, scale.isFinite else {
            throw ValidationError("--scale must be a positive number.")
        }
        _ = try secondsDuration(duration, optionName: "--duration")
    }

    func run() async throws {
        let center = center.location
        let scale = scale
        let movementDuration = try secondsDuration(duration, optionName: "--duration")
        try await performInput("pinch", options: options) { session in
            try await session.pinch(around: center, scale: scale, duration: movementDuration)
            return "Pinched by \(scale) around \(center)"
        }
    }
}

struct RotateCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "rotate",
        abstract: "Turn two fingers around a point, clockwise for positive angles.")

    @OptionGroup var center: LocationArguments

    @Option(help: "The angle to turn, in radians.")
    var radians: Double

    @Option(help: "How long the movement takes, in seconds.")
    var duration: Double = 0.4

    @OptionGroup var options: SessionOptions

    func validate() throws {
        guard radians.isFinite else {
            throw ValidationError("--radians must be a finite number.")
        }
        _ = try secondsDuration(duration, optionName: "--duration")
    }

    func run() async throws {
        let center = center.location
        let radians = radians
        let movementDuration = try secondsDuration(duration, optionName: "--duration")
        try await performInput("rotate", options: options) { session in
            try await session.rotate(around: center, by: radians, duration: movementDuration)
            return "Rotated by \(radians) radians around \(center)"
        }
    }
}
