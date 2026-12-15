import DeviceUse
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
        throw DeviceUseError(.devicectlFailed, "The test did not expect devicectl \(arguments.joined(separator: " ")).")
    }
}

extension DevicectlClient {
    /// The first eight bytes of every PNG file, enough for tests that only pass the data along.
    package static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    /// The arguments of `device info displays`, which the session reads the interface's orientation with.
    package static let displaysCommand = ["device", "info", "displays"]

    /// A client that answers `device info displays` with an iPhone 11 display turned `currentOrientation`,
    /// such as `rot270`. Every other command fails the test.
    package static func reportingDisplay(currentOrientation: String = "rot0") -> DevicectlClient {
        DevicectlClient { arguments, _ in
            guard arguments.starts(with: displaysCommand) else {
                throw DeviceUseError(.devicectlFailed, "The test did not expect devicectl \(arguments.joined(separator: " ")).")
            }
            return DevicectlFixtures.displayListDocument(currentOrientation: currentOrientation)
        }
    }

    /// A client that answers `device capture screenshot` the way devicectl does: it writes `pngData` to the
    /// `--destination` path and reports the size, and answers `device info displays` with an iPhone 11
    /// display turned `currentOrientation`. Every other command fails the test.
    package static func capturingScreenshots(
        _ pngData: Data = pngSignature,
        width: Int = 828,
        height: Int = 1792,
        currentOrientation: String = "rot0"
    ) -> DevicectlClient {
        DevicectlClient { arguments, _ in
            if arguments.starts(with: displaysCommand) {
                return DevicectlFixtures.displayListDocument(currentOrientation: currentOrientation)
            }
            guard arguments.starts(with: ["device", "capture", "screenshot"]),
                  let destinationIndex = arguments.firstIndex(of: "--destination"),
                  arguments.indices.contains(destinationIndex + 1)
            else {
                throw DeviceUseError(.devicectlFailed, "The test did not expect devicectl \(arguments.joined(separator: " ")).")
            }
            try pngData.write(to: URL(filePath: arguments[destinationIndex + 1]))
            let result: [String: Any] = ["width": width, "height": height, "imageFormat": "png"]
            return try JSONSerialization.data(withJSONObject: ["info": ["outcome": "success"], "result": result])
        }
    }
}

extension InputSession {
    /// A session on a fake device whose input is recorded instead of sent, timed by an immediate clock.
    ///
    /// - Parameter textRecognizer: What the session reads text on screenshots with. Defaults to a recognizer
    ///   that finds no text.
    package static func recording(
        transport: RecordingInputTransport,
        clock: ImmediateClock,
        screen: ScreenGeometry = .iPhone11,
        devicectl: DevicectlClient = .unimplemented,
        textRecognizer: RecordingTextRecognizer = RecordingTextRecognizer(lines: []),
        configuration: Configuration = Configuration()
    ) -> InputSession {
        InputSession(
            device: .fixture(),
            screen: screen,
            transport: transport,
            devicectl: devicectl,
            textRecognizer: textRecognizer,
            configuration: configuration,
            clock: clock)
    }
}
