import ArgumentParser
import DeviceInput

@main
struct DeviceInputCommandLine: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "device-input",
        abstract: "Send touch, keyboard and hardware-button input to a connected iPhone or iPad, take its screenshots, set its orientation and manage its apps.",
        discussion: """
            Input travels over CoreDevice's remote HID channel, the one Xcode's Device Hub uses. The device \
            must be connected by cable, unlocked and in Developer Mode, with the developer disk image mounted.

            Coordinates are pixels of a full-resolution screenshot (from `device-input screenshot`) \
            unless --space says otherwise, measured from the top-left corner of the portrait screen.

            Each command connects to the device on its own, which takes about a second. To send several \
            steps over one connection, put them in a script for `run`.
            """,
        version: "0.3.0",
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
            InstallCommand.self,
            LaunchCommand.self,
            TerminateCommand.self,
            OrientationCommand.self,
            RunCommand.self,
        ]
    )
}
