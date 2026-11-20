import DeviceInput
import Foundation

extension DeviceDescription {
    /// A connected iPhone 11 that offers remote input.
    package static func fixture(name: String = "Test iPhone") -> DeviceDescription {
        DeviceDescription(
            name: name,
            coreDeviceIdentifier: UUID(uuidString: "6A1F0C52-3B7E-4D2A-9C11-0E5B7D2F4A10")!,
            udid: "00008030-000A1B2C3D4E002E",
            model: "iPhone 11",
            osVersion: "27.2.1",
            isConnected: true,
            offersRemoteInput: true)
    }
}

extension ScreenGeometry {
    /// The iPhone 11 screen: 828 × 1792 pixels at 2 pixels per point.
    package static let iPhone11 = ScreenGeometry(pixelWidth: 828, pixelHeight: 1792, pointScale: 2)
}

extension DevicectlClient {
    /// A client whose every command fails the test; tests that expect devicectl calls pass their own.
    package static let unimplemented = DevicectlClient { arguments, _ in
        throw DeviceInputError(.devicectlFailed, "The test did not expect devicectl \(arguments.joined(separator: " ")).")
    }
}

extension InputSession {
    /// A session on a fake device whose input is recorded instead of sent, timed by an immediate clock.
    package static func recording(
        transport: RecordingInputTransport,
        clock: ImmediateClock,
        screen: ScreenGeometry = .iPhone11,
        devicectl: DevicectlClient = .unimplemented,
        configuration: Configuration = Configuration()
    ) -> InputSession {
        InputSession(
            device: .fixture(),
            screen: screen,
            transport: transport,
            devicectl: devicectl,
            configuration: configuration,
            clock: clock)
    }
}
