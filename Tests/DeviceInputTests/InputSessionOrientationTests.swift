import Testing
import DeviceInput
import TestingSupport

@Suite("Orientation")
struct InputSessionOrientationTests {
    private func session(with devicectl: RecordingDevicectl, transport: RecordingInputTransport? = nil) -> InputSession {
        let clock = ImmediateClock()
        return InputSession.recording(
            transport: transport ?? RecordingInputTransport(clock: clock), clock: clock, devicectl: devicectl.client)
    }

    @Test("the orientation comes from devicectl, named as UIKit names it", arguments: DeviceOrientation.allCases)
    func orientationReadsDevicectl(expected: DeviceOrientation) async throws {
        let devicectl = RecordingDevicectl { _ in DevicectlFixtures.orientationDocument(expected.rawValue) }

        #expect(try await session(with: devicectl).orientation == expected)
    }

    @Test("an orientation devicectl names differently is a devicectl failure")
    func unknownOrientationIsADevicectlFailure() async throws {
        let devicectl = RecordingDevicectl { _ in DevicectlFixtures.orientationDocument("unknown") }

        await #expect {
            try await session(with: devicectl).orientation
        } throws: { DeviceInputError.Code.devicectlFailed ~= $0 }
    }

    @Test("setting the orientation passes devicectl's name and sends no input")
    func setOrientationPassesTheDevicectlName() async throws {
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let devicectl = RecordingDevicectl { _ in DevicectlFixtures.orientationDocument("landscapeLeft") }

        try await session(with: devicectl, transport: transport).setOrientation(.landscapeLeft)

        #expect(devicectl.commands == [[
            "device", "orientation", "set", "--device", DeviceDescription.fixture().coreDeviceIdentifier.uuidString, "landscapeLeft",
        ]])
        #expect(transport.takeEvents().isEmpty)
    }
}
