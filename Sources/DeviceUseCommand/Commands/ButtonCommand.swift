import ArgumentParser
import DeviceUse

/// The hardware buttons the command line names.
enum ButtonName: String, ExpressibleByArgument, CaseIterable {
    case home
    case lock
    case siri
    case playPause = "play-pause"
    case volumeUp = "volume-up"
    case volumeDown = "volume-down"

    var button: HardwareButton {
        switch self {
        case .home: .home
        case .lock: .lock
        case .siri: .siri
        case .playPause: .playPause
        case .volumeUp: .volumeUp
        case .volumeDown: .volumeDown
        }
    }
}

struct ButtonCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(commandName: "button", abstract: "Press a hardware button.")

    @Argument(help: "The button: \(ButtonName.allCases.map(\.rawValue).joined(separator: ", ")).")
    var name: ButtonName

    @Option(parsing: .unconditional, help: "How long to hold the button, in seconds.")
    var duration: Double = 0.1

    @OptionGroup var options: SessionOptions
    @OptionGroup var screenshotOptions: ScreenshotAfterInputOptions

    var screenshotAfterInput: ScreenshotAfterInputOptions? {
        screenshotOptions
    }

    func validate() throws {
        _ = try secondsDuration(duration, optionName: "--duration")
    }

    func perform(on session: InputSession) async throws -> String {
        let button = name.button
        let holdDuration = try secondsDuration(duration, optionName: "--duration")
        try await session.press(button, forDuration: holdDuration)
        return "Pressed \(button)"
    }

    func run() async throws {
        try await performInput(self)
    }
}
