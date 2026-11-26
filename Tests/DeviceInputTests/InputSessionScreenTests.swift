import Foundation
import Synchronization
import Testing
import DeviceInput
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

    @Test("devicectl reporting success without writing the file is a devicectl failure")
    func missingScreenshotFileIsADevicectlFailure() async throws {
        let clock = ImmediateClock()
        let devicectl = DevicectlClient { _, _ in DevicectlFixtures.capturedScreenshotDocument }
        let session = InputSession.recording(transport: RecordingInputTransport(clock: clock), clock: clock, devicectl: devicectl)

        await #expect {
            try await session.screenshot()
        } throws: { DeviceInputError.Code.devicectlFailed ~= $0 }
    }
}
