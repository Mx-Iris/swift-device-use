import ArgumentParser
import DeviceInput

@main
struct DeviceInputCommandLine: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "device-input",
        abstract: "Send touch, keyboard and hardware-button input to a connected iPhone or iPad.",
        discussion: """
            Input travels over CoreDevice's remote HID channel, the one Xcode's Device Hub uses. The device \
            must be connected by cable, unlocked and in Developer Mode, with the developer disk image mounted.

            Coordinates are pixels of a full-resolution screenshot (for example from \
            `sim-use ios-device screenshot`) unless --space says otherwise, measured from the top-left \
            corner of the portrait screen.
            """,
        version: "0.1.0",
        subcommands: [
            DevicesCommand.self,
            TapCommand.self,
            LongPressCommand.self,
            SwipeCommand.self,
            PinchCommand.self,
            RotateCommand.self,
            ButtonCommand.self,
            TypeCommand.self,
            KeyCommand.self,
            PasteCommand.self,
        ]
    )
}
