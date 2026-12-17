import Foundation
import Synchronization
import Testing
import DeviceUse
import TestingSupport

@Suite("Reading devicectl output")
struct DevicectlClientTests {
    @Test("the captured device list decodes from the non-deprecated properties")
    func decodesTheCapturedDeviceList() async throws {
        let client = DevicectlClient { _, _ in DevicectlFixtures.capturedDeviceListDocument }
        let devices = try await client.listDevices()
        let physicalDevice = try #require(devices.first)
        let description = try #require(DeviceDescription(physicalDevice))
        #expect(description == DeviceDescription(
            name: "Fixture iPhone",
            coreDeviceIdentifier: try #require(UUID(uuidString: "0D9C1B3A-7E54-4F2B-8A61-3C2E9F0B7A44")),
            udid: "00008030-0000AAAABBBB001E",
            model: "iPhone 11",
            osVersion: "27.2.1",
            isConnected: true,
            wasLastConnectedByCable: true,
            offersRemoteInput: true))
    }

    @Test("the process identifier of a system service is found by its executable's name, and is nil when it is not running")
    func findsAProcessByItsExecutableName() async throws {
        let commands = Mutex<[[String]]>([])
        let running = DevicectlClient { arguments, _ in
            commands.withLock { $0.append(arguments) }
            return DevicectlFixtures.processListDocument([
                (37, "file:///System/Library/CoreServices/SpringBoard.app/SpringBoard"),
                (647, "file:///System/Developer/usr/libexec/dtuhidd"),
                (700, "file:///private/var/containers/Bundle/Application/X/dtuhidd-like.app/dtuhidd-like"),
            ])
        }
        let notRunning = DevicectlClient { _, _ in
            DevicectlFixtures.processListDocument([(37, "file:///System/Library/CoreServices/SpringBoard.app/SpringBoard")])
        }

        #expect(try await running.processIdentifier(ofExecutableNamed: "dtuhidd", ofDevice: "6A1F0C52-3B7E-4D2A-9C11-0E5B7D2F4A10") == 647)
        #expect(try await notRunning.processIdentifier(ofExecutableNamed: "dtuhidd", ofDevice: "6A1F0C52-3B7E-4D2A-9C11-0E5B7D2F4A10") == nil)
        #expect(commands.withLock { $0 } == [["device", "info", "processes", "--device", "6A1F0C52-3B7E-4D2A-9C11-0E5B7D2F4A10"]])
    }

    @Test("a device without the remote HID capabilities does not offer remote input")
    func reportsMissingRemoteInput() async throws {
        let document = DevicectlFixtures.deviceListDocument([
            DevicectlDeviceFixture(featureIdentifiers: ["com.apple.coredevice.feature.capturescreenshot"]),
        ])
        let devices = try await DevicectlClient { _, _ in document }.listDevices()
        let description = try #require(devices.first.flatMap(DeviceDescription.init))
        #expect(description.offersRemoteInput == false)
    }

    @Test("a screenshot asks devicectl for the device's screen at the destination and reads the size")
    func capturesAScreenshotToTheDestination() async throws {
        let recordedArguments = Mutex<[String]>([])
        let client = DevicectlClient { arguments, _ in
            recordedArguments.withLock { $0 = arguments }
            return DevicectlFixtures.capturedScreenshotDocument
        }

        let size = try await client.captureScreenshot(
            ofDevice: "0D9C1B3A-7E54-4F2B-8A61-3C2E9F0B7A44", to: URL(filePath: "/tmp/screen.png"))

        #expect(recordedArguments.withLock { $0 } == [
            "device", "capture", "screenshot", "--device", "0D9C1B3A-7E54-4F2B-8A61-3C2E9F0B7A44",
            "--destination", "/tmp/screen.png",
        ])
        #expect(size.width == 828)
        #expect(size.height == 1792)
    }

    @Test("devicectl's output options go before --, which passes the rest to a launched app")
    func outputOptionsGoBeforeTheArgumentTerminator() {
        #expect(DevicectlClient.arguments(["list", "devices"], writingJSONTo: "/tmp/out.json") == [
            "list", "devices", "--quiet", "--json-output", "/tmp/out.json",
        ])
        #expect(DevicectlClient.arguments(["device", "process", "launch", "com.example.MyApp", "--", "--flag", "--"], writingJSONTo: "/tmp/out.json") == [
            "device", "process", "launch", "com.example.MyApp", "--quiet", "--json-output", "/tmp/out.json", "--", "--flag", "--",
        ])
    }

    @Test("the public part of devicectl's debug log is the command name, never a URL, path or environment")
    func logsOnlyTheCommandNamePublicly() {
        #expect(DevicectlClient.publicCommandName(of: ["device", "process", "openURL", "--device", "638B", "myapp://login?token=SECRET"])
            == "device process openURL")
        #expect(DevicectlClient.publicCommandName(of: [
            "device", "process", "launch", "--device", "638B", "--environment-variables", #"{"API_TOKEN":"SECRET"}"#, "com.example.MyApp",
        ]) == "device process launch")
        #expect(DevicectlClient.publicCommandName(of: ["list", "devices"]) == "list devices")
    }

    @Test("the orientation is read from and set through devicectl device orientation")
    func readsAndSetsTheOrientation() async throws {
        let devicectl = RecordingDevicectl { arguments in
            DevicectlFixtures.orientationDocument(arguments.last == "landscapeRight" ? "landscapeRight" : "faceUp")
        }

        let name = try await devicectl.client.deviceOrientation(ofDevice: "0D9C1B3A-7E54-4F2B-8A61-3C2E9F0B7A44")
        try await devicectl.client.setDeviceOrientation("landscapeRight", ofDevice: "0D9C1B3A-7E54-4F2B-8A61-3C2E9F0B7A44")

        #expect(name == "faceUp")
        #expect(devicectl.commands == [
            ["device", "orientation", "get", "--device", "0D9C1B3A-7E54-4F2B-8A61-3C2E9F0B7A44"],
            ["device", "orientation", "set", "--device", "0D9C1B3A-7E54-4F2B-8A61-3C2E9F0B7A44", "landscapeRight"],
        ])
    }

    @Test("the captured display list gives the primary display's pixel size and point scale")
    func decodesPrimaryDisplayPixelSizeAndPointScale() async throws {
        let client = DevicectlClient { _, _ in DevicectlFixtures.capturedDisplayListDocument }
        let geometry = try await client.primaryDisplayGeometry(ofDevice: "0D9C1B3A-7E54-4F2B-8A61-3C2E9F0B7A44")
        #expect(geometry == ScreenGeometry(pixelWidth: 828, pixelHeight: 1792, pointScale: 2, rotationFromNativeOrientation: 0))
    }

    @Test("the display's current orientation is read as a rotation in degrees")
    func readsTheRotation() async throws {
        let document = DevicectlFixtures.displayListDocument(currentOrientation: "rot90")
        let geometry = try await DevicectlClient { _, _ in document }.primaryDisplayGeometry(ofDevice: "any")
        #expect(geometry.rotationFromNativeOrientation == 90)
    }

    @Test("devicectl is asked for the displays of the chosen device")
    func asksForTheChosenDevice() async throws {
        let receivedArguments = Mutex<[String]>([])
        let client = DevicectlClient { arguments, _ in
            receivedArguments.withLock { $0 = arguments }
            return DevicectlFixtures.capturedDisplayListDocument
        }
        _ = try await client.primaryDisplayGeometry(ofDevice: "0D9C1B3A-7E54-4F2B-8A61-3C2E9F0B7A44")
        #expect(receivedArguments.withLock { $0 } == ["device", "info", "displays", "--device", "0D9C1B3A-7E54-4F2B-8A61-3C2E9F0B7A44"])
    }

    @Test("output that is not devicectl JSON is reported as a devicectl failure")
    func reportsUnreadableOutput() async throws {
        let client = DevicectlClient { _, _ in Data("not json".utf8) }
        await #expect {
            try await client.listDevices()
        } throws: { DeviceUseError.Code.devicectlFailed ~= $0 }
    }
}
