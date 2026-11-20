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
        // The device may be idle when it is resolved (CoreDevice closes idle tunnels), so only its cable or
        // connection is checked; the session connects it.
        let session = try await InputSession(device: OnDeviceTesting.deviceIdentifier)
        #expect(session.device.isConnected || session.device.isAttachedByCable)
        #expect(session.screen.pixelWidth > 0 && session.screen.pixelHeight > session.screen.pixelWidth)
    }

    @Test("the device is listed among the available devices")
    func listsTheDevice() async throws {
        let devices = try await InputSession.availableDevices()
        let identifier = try #require(OnDeviceTesting.deviceIdentifier)
        #expect(devices.contains { $0.name == identifier || $0.udid == identifier || $0.coreDeviceIdentifier.uuidString == identifier })
    }
}
