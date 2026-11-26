import ArgumentParser
import DeviceInput

struct TapCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(commandName: "tap", abstract: "Touch the screen briefly at a point.")

    @OptionGroup var location: LocationArguments
    @OptionGroup var options: SessionOptions

    func perform(on session: InputSession) async throws -> String {
        let location = location.location
        try await session.tap(at: location)
        return "Tapped \(location)"
    }

    func run() async throws {
        try await performInput(self)
    }
}

struct LongPressCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(commandName: "long-press", abstract: "Touch and hold the screen at a point.")

    @OptionGroup var location: LocationArguments

    @Option(help: "How long to hold, in seconds.")
    var duration: Double = 0.8

    @OptionGroup var options: SessionOptions

    func validate() throws {
        _ = try secondsDuration(duration, optionName: "--duration")
    }

    func perform(on session: InputSession) async throws -> String {
        let location = location.location
        let holdDuration = try secondsDuration(duration, optionName: "--duration")
        try await session.press(at: location, forDuration: holdDuration)
        return "Pressed \(location) for \(holdDuration)"
    }

    func run() async throws {
        try await performInput(self)
    }
}

struct SwipeCommand: AsyncParsableCommand, InputStep {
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

    func perform(on session: InputSession) async throws -> String {
        let start = space.location(x: fromX, y: fromY)
        let end = space.location(x: toX, y: toY)
        let movementDuration = try secondsDuration(duration, optionName: "--duration")
        try await session.swipe(from: start, to: end, duration: movementDuration)
        return "Swiped from \(start) to \(end)"
    }

    func run() async throws {
        try await performInput(self)
    }
}

struct PinchCommand: AsyncParsableCommand, InputStep {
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

    func perform(on session: InputSession) async throws -> String {
        let center = center.location
        let movementDuration = try secondsDuration(duration, optionName: "--duration")
        try await session.pinch(around: center, scale: scale, duration: movementDuration)
        return "Pinched by \(scale) around \(center)"
    }

    func run() async throws {
        try await performInput(self)
    }
}

struct RotateCommand: AsyncParsableCommand, InputStep {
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

    func perform(on session: InputSession) async throws -> String {
        let center = center.location
        let movementDuration = try secondsDuration(duration, optionName: "--duration")
        try await session.rotate(around: center, by: radians, duration: movementDuration)
        return "Rotated by \(radians) radians around \(center)"
    }

    func run() async throws {
        try await performInput(self)
    }
}
