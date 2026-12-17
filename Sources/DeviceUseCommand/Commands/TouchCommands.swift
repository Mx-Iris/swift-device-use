import ArgumentParser
import DeviceUse

struct TapCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(commandName: "tap", abstract: "Touch the screen briefly at a point or on a line of text.")

    @OptionGroup var target: TargetArguments
    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    func perform(on session: InputSession) async throws -> String {
        let target = try await target.touchTarget(on: session)
        try await session.tap(at: target.location)
        return "Tapped \(target)"
    }

    func run() async throws {
        try await performInput(self)
    }
}

struct DoubleTapCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(commandName: "double-tap", abstract: "Touch the screen twice in quick succession at a point or on a line of text.")

    @OptionGroup var target: TargetArguments
    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    func perform(on session: InputSession) async throws -> String {
        let target = try await target.touchTarget(on: session)
        try await session.doubleTap(at: target.location)
        return "Double-tapped \(target)"
    }

    func run() async throws {
        try await performInput(self)
    }
}

struct LongPressCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(commandName: "long-press", abstract: "Touch and hold the screen at a point or on a line of text.")

    @OptionGroup var target: TargetArguments

    @Option(parsing: .unconditional, help: "How long to hold, in seconds.")
    var duration: Double = 0.8

    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    func validate() throws {
        _ = try secondsDuration(duration, optionName: "--duration")
    }

    func perform(on session: InputSession) async throws -> String {
        let holdDuration = try secondsDuration(duration, optionName: "--duration")
        let target = try await target.touchTarget(on: session)
        try await session.press(at: target.location, forDuration: holdDuration)
        return "Pressed \(target) for \(holdDuration)"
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

    @OptionGroup var coordinateFrame: CoordinateFrameOptions

    @Option(parsing: .unconditional, help: "How long the movement takes, in seconds.")
    var duration: Double = 0.3

    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    /// Where the finger starts, read in `orientation`.
    func startLocation(in orientation: ScreenOrientation) -> ScreenLocation {
        coordinateFrame.location(x: fromX, y: fromY, in: orientation)
    }

    /// Where the finger ends, read in `orientation`.
    func endLocation(in orientation: ScreenOrientation) -> ScreenLocation {
        coordinateFrame.location(x: toX, y: toY, in: orientation)
    }

    func validate() throws {
        _ = try secondsDuration(duration, optionName: "--duration")
    }

    func perform(on session: InputSession) async throws -> String {
        let movementDuration = try secondsDuration(duration, optionName: "--duration")
        let orientation = try await coordinateFrame.screenOrientation(on: session)
        let start = startLocation(in: orientation)
        let end = endLocation(in: orientation)
        try await session.swipe(from: start, to: end, duration: movementDuration)
        return "Swiped from \(start) to \(end)"
    }

    func run() async throws {
        try await performInput(self)
    }
}

struct DragCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(
        commandName: "drag",
        abstract: "Touch and hold a point, then move to another without lifting.",
        discussion: "For reordering a list or dragging an item: the hold lets the app pick the item up before it moves.")

    @Argument(help: "Starting horizontal coordinate.")
    var fromX: Double
    @Argument(help: "Starting vertical coordinate.")
    var fromY: Double
    @Argument(help: "Ending horizontal coordinate.")
    var toX: Double
    @Argument(help: "Ending vertical coordinate.")
    var toY: Double

    @OptionGroup var coordinateFrame: CoordinateFrameOptions

    @Option(parsing: .unconditional, help: "How long to hold before moving, in seconds.")
    var hold: Double = 0.5

    @Option(parsing: .unconditional, help: "How long the movement takes, in seconds.")
    var duration: Double = 1

    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    /// Where the finger starts, read in `orientation`.
    func startLocation(in orientation: ScreenOrientation) -> ScreenLocation {
        coordinateFrame.location(x: fromX, y: fromY, in: orientation)
    }

    /// Where the finger ends, read in `orientation`.
    func endLocation(in orientation: ScreenOrientation) -> ScreenLocation {
        coordinateFrame.location(x: toX, y: toY, in: orientation)
    }

    func validate() throws {
        _ = try secondsDuration(hold, optionName: "--hold")
        _ = try secondsDuration(duration, optionName: "--duration")
    }

    func perform(on session: InputSession) async throws -> String {
        let holdDuration = try secondsDuration(hold, optionName: "--hold")
        let movementDuration = try secondsDuration(duration, optionName: "--duration")
        let orientation = try await coordinateFrame.screenOrientation(on: session)
        let start = startLocation(in: orientation)
        let end = endLocation(in: orientation)
        try await session.press(at: start, forDuration: holdDuration, thenDragTo: end, duration: movementDuration)
        return "Dragged from \(start) to \(end) after holding for \(holdDuration)"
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

    @Option(parsing: .unconditional, help: "How much the distance between the fingers changes, such as 2 or 0.5.")
    var scale: Double

    @Option(parsing: .unconditional, help: "How long the movement takes, in seconds.")
    var duration: Double = 0.4

    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    func validate() throws {
        guard scale > 0, scale.isFinite else {
            throw ValidationError("--scale must be a positive number.")
        }
        _ = try secondsDuration(duration, optionName: "--duration")
    }

    func perform(on session: InputSession) async throws -> String {
        let movementDuration = try secondsDuration(duration, optionName: "--duration")
        let center = center.location(in: try await center.coordinateFrame.screenOrientation(on: session))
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

    @Option(parsing: .unconditional, help: "The angle to turn, in radians.")
    var radians: Double

    @Option(parsing: .unconditional, help: "How long the movement takes, in seconds.")
    var duration: Double = 0.4

    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    func validate() throws {
        guard radians.isFinite else {
            throw ValidationError("--radians must be a finite number.")
        }
        _ = try secondsDuration(duration, optionName: "--duration")
    }

    func perform(on session: InputSession) async throws -> String {
        let movementDuration = try secondsDuration(duration, optionName: "--duration")
        let center = center.location(in: try await center.coordinateFrame.screenOrientation(on: session))
        try await session.rotate(around: center, by: radians, duration: movementDuration)
        return "Rotated by \(radians) radians around \(center)"
    }

    func run() async throws {
        try await performInput(self)
    }
}

struct TouchCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(
        commandName: "touch",
        abstract: "Move one or two fingers through keyframes, then lift them.",
        discussion: """
            Give keyframes and durations in turn: a keyframe is x,y for one finger or x,y+x,y for two, \
            and the seconds after it are how long the fingers take to reach the next keyframe, or for the \
            last one how long they stay before lifting. Every keyframe places the same number of fingers.

            device-use touch 300,900+528,900 0.5 380,900+448,900 0.2   (two fingers pinching in)
            """)

    @Argument(help: ArgumentHelp("Keyframes and durations in turn.", valueName: "keyframe-and-seconds"))
    var keyframesAndDurations: [String]

    @OptionGroup var coordinateFrame: CoordinateFrameOptions

    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    func validate() throws {
        // Whether the keyframes parse does not depend on the orientation they are read in.
        _ = try keyframes(in: .portrait)
    }

    /// The keyframes, their coordinates read in `orientation`.
    func keyframes(in orientation: ScreenOrientation) throws -> [TouchKeyframe] {
        try TouchKeyframeArgument.keyframes(parsing: keyframesAndDurations, space: coordinateFrame.space, orientation: orientation)
    }

    func perform(on session: InputSession) async throws -> String {
        let keyframes = try keyframes(in: try await coordinateFrame.screenOrientation(on: session))
        try await session.touch(through: keyframes)
        let fingerCount = keyframes[0].locations.count
        return "Touched with \(fingerCount == 1 ? "1 finger" : "\(fingerCount) fingers") through \(keyframes.count == 1 ? "1 keyframe" : "\(keyframes.count) keyframes")"
    }

    func run() async throws {
        try await performInput(self)
    }
}
