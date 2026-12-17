// Decodable views of the JSON that `devicectl --json-output` writes. Only the fields this package reads are
// declared, and all of them are optional where devicectl may leave them out, so new or removed fields in a
// later devicectl do not break decoding. The deprecated `hardwareProperties`, `deviceProperties` and
// `connectionProperties` dictionaries are not used; everything comes from `properties`.

/// The envelope around every devicectl JSON document.
struct DevicectlDocument<Result: Decodable>: Decodable {
    struct Info: Decodable {
        var outcome: String?
        var jsonVersion: Int?
    }

    var info: Info?
    var result: Result?
}

/// The result of `devicectl device pasteboard transfer from`.
struct DevicectlPasteboardTransfer: Decodable, Sendable {
    /// How many pasteboard items were written to the Mac pasteboard; 0 when the device pasteboard was empty.
    var itemCount: Int?
}

/// The result of `devicectl list devices`.
package struct DevicectlDeviceList: Decodable, Sendable {
    package var devices: [DevicectlDevice]
}

/// One device as `devicectl list devices` reports it.
package struct DevicectlDevice: Decodable, Sendable {
    package struct Properties: Decodable, Sendable {
        package var hardware: Hardware?
        package var software: Software?
        package var state: State?
        package var connection: Connection?
    }

    package struct Hardware: Decodable, Sendable {
        /// `physical`, `simulated` or `virtual`.
        package var fidelity: String?
        package var udid: String?
        package var ecid: UInt64?
        package var serialNumber: String?
        package var marketingName: String?
        package var productType: String?
    }

    package struct Software: Decodable, Sendable {
        package struct VersionNumber: Decodable, Sendable {
            package var stringValue: String?
        }

        package var osVersionNumber: VersionNumber?
    }

    package struct State: Decodable, Sendable {
        package var name: String?
        package var bootState: String?
    }

    package struct Connection: Decodable, Sendable {
        /// `connected`, `disconnected` or `unavailable`.
        package var state: String?
        package var transportType: String?
    }

    package struct Capability: Decodable, Sendable {
        package var featureIdentifier: String
    }

    /// The CoreDevice identifier, a UUID string.
    package var identifier: String
    package var properties: Properties?
    package var capabilities: [Capability]?

    package var name: String? { properties?.state?.name }
    package var isPhysical: Bool { properties?.hardware?.fidelity == "physical" }
    /// Whether CoreDevice has a tunnel to the device right now. CoreDevice opens the tunnel on demand and
    /// closes it when idle, so a device that is plugged in but idle reports `false`.
    package var isConnected: Bool { properties?.connection?.state == "connected" }
    /// Whether CoreDevice's last tunnel to the device went over a cable (transport `wired`). It describes the
    /// last connection, not the cable: CoreDevice may tunnel over the local network to a device that is
    /// plugged in, and keeps `wired` after a device is unplugged.
    package var wasLastConnectedByCable: Bool { properties?.connection?.transportType == "wired" }

    /// The remote HID features an input session needs. CoreDevice lists them only while the device is
    /// connected with its developer disk image services available.
    static let remoteInputFeatureIdentifiers: Set<String> = [
        "com.apple.coredevice.feature.remote.hid.digitizer",
        "com.apple.coredevice.feature.remote.hid.keyboard",
        "com.apple.coredevice.feature.remote.hid.button",
    ]

    package var offersRemoteInput: Bool {
        let featureIdentifiers = Set((capabilities ?? []).map(\.featureIdentifier))
        return Self.remoteInputFeatureIdentifiers.isSubset(of: featureIdentifiers)
    }
}

/// The result of `devicectl device info displays`.
package struct DevicectlDisplayList: Decodable, Sendable {
    package struct Display: Decodable, Sendable {
        /// `[[x, y], [width, height]]` in pixels.
        package var bounds: [[Double]]
        package var pointScale: Double?
        package var primary: Bool?
        /// `rot0`, `rot90`, `rot180` or `rot270`.
        package var currentOrientation: String?
    }

    package var displays: [Display]
}

/// The result of `devicectl device capture screenshot`.
package struct DevicectlScreenshot: Decodable, Sendable {
    /// The PNG's size in pixels.
    package var width: Int
    package var height: Int
}

/// The result of `devicectl device info apps`.
package struct DevicectlApplicationList: Decodable, Sendable {
    package struct Application: Decodable, Sendable {
        package var bundleIdentifier: String
        package var name: String?
        /// The installed bundle as a file URL string, such as
        /// `file:///private/var/containers/Bundle/Application/<UUID>/MyApp.app/`.
        package var url: String?
    }

    package var apps: [Application]
}

/// The result of `devicectl device info processes`.
package struct DevicectlProcessList: Decodable, Sendable {
    package struct Process: Decodable, Sendable {
        package var processIdentifier: Int32
        /// The executable as a file URL string, inside its app bundle for an app.
        package var executable: String?
    }

    package var runningProcesses: [Process]
}

/// The result of `devicectl device process launch`.
package struct DevicectlLaunchedProcess: Decodable, Sendable {
    package struct Process: Decodable, Sendable {
        package var processIdentifier: Int32
    }

    package var process: Process?
}

/// The result of `devicectl device orientation get` and `set`.
package struct DevicectlOrientation: Decodable, Sendable {
    /// `portrait`, `portraitUpsideDown`, `landscapeLeft`, `landscapeRight`, `faceUp` or `faceDown`.
    package var deviceOrientation: String?
}
