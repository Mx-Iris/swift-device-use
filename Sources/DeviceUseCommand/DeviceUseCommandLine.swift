import ArgumentParser
import DeviceUse

@main
struct DeviceUseCommandLine: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "device-use",
        abstract: "Send touch, keyboard and hardware-button input to a connected iPhone or iPad, take its screenshots, set its orientation and manage its apps.",
        discussion: """
            Input travels over CoreDevice's remote HID channel, the one Xcode's Device Hub uses. The device \
            must be connected by cable, unlocked and in Developer Mode, with the developer disk image mounted.

            Coordinates are pixels of a full-resolution screenshot (from `device-use screenshot`) \
            unless --space says otherwise, measured from the top-left corner of the screen as the \
            screenshot shows it. Coordinates read off a landscape screenshot are converted with the \
            orientation the device's display reports for the interface; pass --orientation only for a \
            screenshot taken before the interface turned.

            Each command connects to the device on its own, which takes about a second. To send several \
            steps over one connection, put them in a script for `run`.
            """,
        version: "0.10.0",
        subcommands: [
            DevicesCommand.self,
            TapCommand.self,
            DoubleTapCommand.self,
            LongPressCommand.self,
            SwipeCommand.self,
            DragCommand.self,
            PinchCommand.self,
            RotateCommand.self,
            TouchCommand.self,
            ButtonCommand.self,
            TypeCommand.self,
            KeyCommand.self,
            PasteCommand.self,
            ScreenshotCommand.self,
            FindTextCommand.self,
            WaitForTextCommand.self,
            WaitForStableScreenCommand.self,
            InstallCommand.self,
            LaunchCommand.self,
            TerminateCommand.self,
            UninstallCommand.self,
            OpenURLCommand.self,
            OrientationCommand.self,
            RunCommand.self,
        ]
    )

    /// Runs the command line, first reporting a first word that names no subcommand as exactly that.
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if let error = unknownSubcommandError(in: arguments) {
            exit(withError: error)
        }
        await main(arguments)
    }

    /// The usage error for arguments whose first word is not a subcommand, or `nil` when the parser should
    /// handle them.
    ///
    /// ArgumentParser treats such a word as an argument of `device-use` itself and reports whatever it
    /// trips over next, so `device-use screenshotx /tmp/screen.png --device <id>` said only
    /// "Unknown option '--device'" and never mentioned the misspelled subcommand.
    static func unknownSubcommandError(in arguments: [String]) -> ValidationError? {
        guard let firstWord = arguments.first, !firstWord.hasPrefix("-") else { return nil }
        let subcommandNames = configuration.subcommands.compactMap { $0.configuration.commandName }
        // `help` is ArgumentParser's own subcommand: `device-use help tap`.
        guard !subcommandNames.contains(firstWord), firstWord != "help" else { return nil }
        return ValidationError(
            "Unknown subcommand '\(firstWord)'; the subcommands are \(subcommandNames.joined(separator: ", ")).")
    }
}
