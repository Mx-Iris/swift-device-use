import ArgumentParser
import DeviceUse

/// The orientations as the command line spells them.
enum OrientationName: String, ExpressibleByArgument, CaseIterable {
    case portrait
    case portraitUpsideDown = "portrait-upside-down"
    case landscapeLeft = "landscape-left"
    case landscapeRight = "landscape-right"
    case faceUp = "face-up"
    case faceDown = "face-down"

    init(_ orientation: DeviceOrientation) {
        self = switch orientation {
        case .portrait: .portrait
        case .portraitUpsideDown: .portraitUpsideDown
        case .landscapeLeft: .landscapeLeft
        case .landscapeRight: .landscapeRight
        case .faceUp: .faceUp
        case .faceDown: .faceDown
        }
    }

    var orientation: DeviceOrientation {
        switch self {
        case .portrait: .portrait
        case .portraitUpsideDown: .portraitUpsideDown
        case .landscapeLeft: .landscapeLeft
        case .landscapeRight: .landscapeRight
        case .faceUp: .faceUp
        case .faceDown: .faceDown
        }
    }

    /// The name in words, such as `landscape left`.
    var words: String {
        rawValue.replacingOccurrences(of: "-", with: " ")
    }
}

struct OrientationCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(
        commandName: "orientation",
        abstract: "Show the device's orientation, or make it report another one.",
        discussion: """
            Without an argument it prints the current orientation. With one, the device reports that \
            orientation as if it were turned, so apps that follow it rotate; it keeps reporting it until \
            set again. Coordinates follow the interface, not this setting: once an app has turned, \
            coordinates read off its landscape screenshot are converted without --orientation.
            """)

    @Argument(help: ArgumentHelp("The orientation to set: \(OrientationName.allCases.map(\.rawValue).joined(separator: ", ")).", valueName: "orientation"))
    var orientationName: OrientationName?

    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    func perform(on session: InputSession) async throws -> String {
        if let orientationName {
            try await session.setOrientation(orientationName.orientation)
            return "Set the orientation to \(orientationName.words)"
        }
        let orientation = try await session.orientation
        return "The orientation is \(OrientationName(orientation).words)"
    }

    func run() async throws {
        try await performInput(self)
    }
}
