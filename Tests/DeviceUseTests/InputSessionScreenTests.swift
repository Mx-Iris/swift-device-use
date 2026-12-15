import Foundation
import Synchronization
import Testing
import DeviceUse
import TestingSupport

@Suite("Screenshots")
struct InputSessionScreenTests {
    @Test("a screenshot returns the PNG devicectl wrote and removes the temporary file")
    func screenshotWritesThePNGDevicectlCaptured() async throws {
        let pngData = DevicectlClient.pngSignature + Data("rest of the image".utf8)
        let destinations = Mutex<[String]>([])
        let capturing = DevicectlClient.capturingScreenshots(pngData)
        let devicectl = DevicectlClient { arguments, standardInput in
            if let destinationIndex = arguments.firstIndex(of: "--destination") {
                destinations.withLock { $0.append(arguments[destinationIndex + 1]) }
            }
            return try await capturing.runJSONCommand(arguments, standardInput)
        }
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: devicectl)

        let screenshot = try await session.screenshot()

        #expect(screenshot.pngRepresentation == pngData)
        let destination = try #require(destinations.withLock { $0.first })
        #expect(!FileManager.default.fileExists(atPath: destination))
        #expect(transport.takeEvents().isEmpty)
    }

    @Test("the screenshot's size is the one devicectl reports")
    func screenshotReportsPixelSizeFromDevicectl() async throws {
        let clock = ImmediateClock()
        let session = InputSession.recording(
            transport: RecordingInputTransport(clock: clock),
            clock: clock,
            devicectl: .capturingScreenshots(width: 1179, height: 2556))

        let screenshot = try await session.screenshot()

        #expect(screenshot.pixelWidth == 1179)
        #expect(screenshot.pixelHeight == 2556)
    }

    @Test("the orientation at the start is the one the session's screen was turned in, read without devicectl", arguments: [
        (0, ScreenOrientation.portrait),
        (90, .landscapeRight),
        (180, .portraitUpsideDown),
        (270, .landscapeLeft),
        // An angle the display did not report as a quarter turn falls back to the native orientation.
        (45, .portrait),
    ])
    func screenOrientationAtStartComesFromTheSessionGeometry(degrees: Int, expected: ScreenOrientation) {
        let clock = ImmediateClock()
        let session = InputSession.recording(
            transport: RecordingInputTransport(clock: clock),
            clock: clock,
            screen: ScreenGeometry(pixelWidth: 828, pixelHeight: 1792, pointScale: 2, rotationFromNativeOrientation: degrees),
            devicectl: .unimplemented)

        #expect(session.screenOrientationAtStart == expected)
    }

    @Test("the current orientation reads the primary display from devicectl every time")
    func screenOrientationReadsTheDisplayEachTime() async throws {
        let reportedRotations = Mutex(["rot0", "rot270", "rot90"])
        let devicectl = RecordingDevicectl { _ in
            let rotation = reportedRotations.withLock { $0.removeFirst() }
            return DevicectlFixtures.displayListDocument(currentOrientation: rotation)
        }
        let clock = ImmediateClock()
        let transport = RecordingInputTransport(clock: clock)
        let session = InputSession.recording(transport: transport, clock: clock, devicectl: devicectl.client)

        #expect(try await session.screenOrientation == .portrait)
        #expect(try await session.screenOrientation == .landscapeLeft)
        #expect(try await session.screenOrientation == .landscapeRight)

        let displaysCommand = ["device", "info", "displays", "--device", DeviceDescription.fixture().coreDeviceIdentifier.uuidString]
        #expect(devicectl.commands == [displaysCommand, displaysCommand, displaysCommand])
        #expect(session.screenOrientationAtStart == .portrait)
        #expect(transport.takeEvents().isEmpty)
    }

    @Test("a display angle that is not a quarter turn is a devicectl failure")
    func unknownDisplayAngleIsADevicectlFailure() async throws {
        let devicectl = RecordingDevicectl { _ in DevicectlFixtures.displayListDocument(currentOrientation: "rot45") }
        let clock = ImmediateClock()
        let session = InputSession.recording(transport: RecordingInputTransport(clock: clock), clock: clock, devicectl: devicectl.client)

        await #expect {
            try await session.screenOrientation
        } throws: { DeviceUseError.Code.devicectlFailed ~= $0 }
    }

    @Test("devicectl reporting success without writing the file is a devicectl failure")
    func missingScreenshotFileIsADevicectlFailure() async throws {
        let clock = ImmediateClock()
        let devicectl = DevicectlClient { _, _ in DevicectlFixtures.capturedScreenshotDocument }
        let session = InputSession.recording(transport: RecordingInputTransport(clock: clock), clock: clock, devicectl: devicectl)

        await #expect {
            try await session.screenshot()
        } throws: { DeviceUseError.Code.devicectlFailed ~= $0 }
    }
}
