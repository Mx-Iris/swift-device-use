import Foundation
import Testing
import DeviceInput

/// Tests against a real connected device. They are skipped unless the environment variable
/// `DEVICE_INPUT_TEST_DEVICE` names the device (by name, UDID or CoreDevice identifier). Tests that send
/// input change what is on the device's screen, so run them only on a device set aside for testing.
enum OnDeviceTesting {
    static let deviceIdentifier = ProcessInfo.processInfo.environment["DEVICE_INPUT_TEST_DEVICE"]
    static let isEnabled = deviceIdentifier != nil
}

@Suite(
    "On a real device",
    .enabled(if: OnDeviceTesting.isEnabled, "Set DEVICE_INPUT_TEST_DEVICE to a connected device's name or UDID."),
    .serialized
)
struct OnDeviceTests {
    @Test("a session starts with the device and reads its screen size, without sending input")
    func startsASession() async throws {
        // The device may be idle when it is resolved (CoreDevice closes idle tunnels and may reach a plugged-in
        // device over the network), so its connection state is not checked; the session connects it.
        let session = try await InputSession(device: OnDeviceTesting.deviceIdentifier)
        #expect(session.screen.pixelWidth > 0 && session.screen.pixelHeight > session.screen.pixelWidth)
    }

    @Test("a screenshot is a PNG the size of the screen, taken without sending input")
    func onDeviceScreenshotMatchesTheScreenSize() async throws {
        let session = try await InputSession(device: OnDeviceTesting.deviceIdentifier)
        let screenshot = try await session.screenshot()
        #expect(screenshot.pngRepresentation.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        #expect(screenshot.pixelWidth == session.screen.pixelWidth)
        #expect(screenshot.pixelHeight == session.screen.pixelHeight)
    }

    @Test("the orientation reads as one of the six names, without changing it")
    func onDeviceOrientationReadsAValue() async throws {
        let session = try await InputSession(device: OnDeviceTesting.deviceIdentifier)
        #expect(DeviceOrientation.allCases.contains(try await session.orientation))
    }

    @Test("the device is listed among the available devices")
    func listsTheDevice() async throws {
        let devices = try await InputSession.availableDevices()
        let identifier = try #require(OnDeviceTesting.deviceIdentifier)
        #expect(devices.contains { $0.name == identifier || $0.udid == identifier || $0.coreDeviceIdentifier.uuidString == identifier })
    }
}
