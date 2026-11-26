import Foundation

/// One device in a fake `devicectl list devices` document. Every value has a default, so a test spells out
/// only what it is about.
package struct DevicectlDeviceFixture: Sendable {
    package static let remoteInputFeatureIdentifiers = [
        "com.apple.coredevice.feature.remote.hid.digitizer",
        "com.apple.coredevice.feature.remote.hid.keyboard",
        "com.apple.coredevice.feature.remote.hid.button",
    ]

    package var name: String
    package var coreDeviceIdentifier: String
    package var udid: String
    package var ecid: UInt64
    package var serialNumber: String
    /// `physical`, `simulated` or `virtual`.
    package var fidelity: String
    /// `connected`, `disconnected` or `unavailable`. CoreDevice reports `connected` only while it has a
    /// tunnel to the device; an idle device still plugged in is `disconnected`.
    package var connectionState: String
    /// `wired` for a device attached by cable, `localNetwork` for one known over Wi-Fi.
    package var transportType: String
    package var featureIdentifiers: [String]

    package init(
        name: String = "Test iPhone",
        coreDeviceIdentifier: String = "6A1F0C52-3B7E-4D2A-9C11-0E5B7D2F4A10",
        udid: String = "00008030-000A1B2C3D4E002E",
        ecid: UInt64 = 0x000A_1B2C_3D4E_002E,
        serialNumber: String = "TESTSERIAL01",
        fidelity: String = "physical",
        connectionState: String = "connected",
        transportType: String = "wired",
        featureIdentifiers: [String] = DevicectlDeviceFixture.remoteInputFeatureIdentifiers
            + ["com.apple.coredevice.feature.capturescreenshot"]
    ) {
        self.name = name
        self.coreDeviceIdentifier = coreDeviceIdentifier
        self.udid = udid
        self.ecid = ecid
        self.serialNumber = serialNumber
        self.fidelity = fidelity
        self.connectionState = connectionState
        self.transportType = transportType
        self.featureIdentifiers = featureIdentifiers
    }

    var jsonObject: [String: Any] {
        [
            "identifier": coreDeviceIdentifier,
            "capabilities": featureIdentifiers.map { ["featureIdentifier": $0, "name": $0] },
            "properties": [
                "hardware": [
                    "fidelity": fidelity,
                    "udid": udid,
                    "ecid": ecid,
                    "serialNumber": serialNumber,
                    "marketingName": "iPhone 11",
                    "productType": "iPhone12,1",
                ],
                "software": ["osVersionNumber": ["stringValue": "27.2.1"]],
                "state": ["name": name, "bootState": "booted"],
                "connection": ["state": connectionState, "transportType": transportType],
            ],
        ]
    }
}

/// devicectl JSON documents for tests.
package enum DevicectlFixtures {
    package static func deviceListDocument(_ devices: [DevicectlDeviceFixture]) -> Data {
        document(result: ["devices": devices.map(\.jsonObject)])
    }

    package static func displayListDocument(
        pixelWidth: Int = 828,
        pixelHeight: Int = 1792,
        pointScale: Double = 2,
        currentOrientation: String = "rot0"
    ) -> Data {
        document(result: [
            "displays": [
                [
                    "bounds": [[0, 0], [pixelWidth, pixelHeight]],
                    "pointScale": pointScale,
                    "primary": true,
                    "currentOrientation": currentOrientation,
                ],
            ],
        ])
    }

    /// The shape of `devicectl device capture screenshot --json-output` from devicectl 689.2 on an iPhone 11,
    /// with the paths and the identifier replaced.
    package static let capturedScreenshotDocument = Data(#"""
        {
          "info": {
            "arguments": ["devicectl", "device", "capture", "screenshot", "--device", "0D9C1B3A-7E54-4F2B-8A61-3C2E9F0B7A44", "--destination", "/tmp/screen.png", "--json-output", "/tmp/screenshot.json"],
            "commandType": "devicectl.device.capture.screenshot",
            "environment": {"TERM": "xterm-256color"},
            "jsonVersion": 6,
            "outcome": "success",
            "version": "689.2"
          },
          "result": {
            "destination": "file:///tmp/screen.png",
            "deviceIdentifier": "0D9C1B3A-7E54-4F2B-8A61-3C2E9F0B7A44",
            "height": 1792,
            "imageFormat": "png",
            "width": 828
          }
        }
        """#.utf8)

    /// A document for a command whose result nobody reads, such as `install app` or `process terminate`.
    package static let successDocument = document(result: [:])

    /// `device info apps`: one entry per bundle identifier and bundle URL.
    package static func applicationListDocument(_ applications: [(bundleIdentifier: String, url: String)]) -> Data {
        document(result: [
            "apps": applications.map { application in
                [
                    "bundleIdentifier": application.bundleIdentifier,
                    "name": application.bundleIdentifier.components(separatedBy: ".").last ?? "",
                    "url": application.url,
                    "builtByDeveloper": true,
                ] as [String: Any]
            },
        ])
    }

    /// `device info processes`: one entry per process identifier and executable URL.
    package static func processListDocument(_ processes: [(processIdentifier: Int32, executable: String)]) -> Data {
        document(result: [
            "runningProcesses": processes.map { process in
                ["processIdentifier": process.processIdentifier, "executable": process.executable] as [String: Any]
            },
        ])
    }

    /// `device process launch`, reporting the launched process.
    package static func launchedProcessDocument(processIdentifier: Int32) -> Data {
        document(result: [
            "process": [
                "processIdentifier": processIdentifier,
                "executable": "file:///private/var/containers/Bundle/Application/00000000-0000-0000-0000-000000000000/MyApp.app/MyApp",
            ],
        ])
    }

    /// `device orientation get` or `set`, with the fields devicectl 689.2 reports on an iPhone 11.
    package static func orientationDocument(_ deviceOrientation: String) -> Data {
        document(result: [
            "deviceIdentifier": "0D9C1B3A-7E54-4F2B-8A61-3C2E9F0B7A44",
            "deviceIsOrientationLocked": false,
            "deviceOrientation": deviceOrientation,
            "deviceOrientationNonFlat": "landscapeLeft",
        ])
    }

    private static func document(result: [String: Any]) -> Data {
        let object: [String: Any] = [
            "info": ["outcome": "success", "jsonVersion": 6, "version": "689.2"],
            "result": result,
        ]
        return try! JSONSerialization.data(withJSONObject: object)
    }

    /// The shape of `devicectl list devices --json-output` from devicectl 689.2, trimmed to one physical
    /// device and one simulator, with every identifying value replaced. It keeps the deprecated dictionaries
    /// and unrelated fields so decoding is tested against what devicectl really writes.
    package static let capturedDeviceListDocument = Data(#"""
        {
          "info": {
            "arguments": ["devicectl", "list", "devices", "--quiet", "--json-output", "-"],
            "commandType": "devicectl.list.devices",
            "environment": {"TERM": "xterm-256color"},
            "jsonVersion": 6,
            "outcome": "success",
            "version": "689.2"
          },
          "result": {
            "devices": [
              {
                "_deprecationNotice": {
                  "deprecatedFields": ["hardwareProperties", "deviceProperties", "connectionProperties"],
                  "deprecatedProperties": {"hardware": {"reality": "Use fidelity instead."}},
                  "message": "The 'hardwareProperties', 'deviceProperties', 'connectionProperties' fields are deprecated and will be removed in a future release. Use the 'properties' dictionary instead.",
                  "replacement": "properties"
                },
                "capabilities": [
                  {"featureIdentifier": "com.apple.coredevice.feature.acquireusageassertion", "name": "Acquire Usage Assertion"},
                  {"featureIdentifier": "com.apple.coredevice.feature.remote.hid.button", "name": "HID Button"},
                  {"featureIdentifier": "com.apple.coredevice.feature.remote.hid.digitizer", "name": "HID Digitizer"},
                  {"featureIdentifier": "com.apple.coredevice.feature.remote.hid.keyboard", "name": "HID Keyboard"},
                  {"featureIdentifier": "com.apple.coredevice.feature.remote.hid.scroll", "name": "HID Scroll"}
                ],
                "connectionProperties": {"pairingState": "paired", "transportType": "wired", "tunnelState": "connected"},
                "deviceProperties": {"bootState": "booted", "ddiServicesAvailable": true, "name": "Fixture iPhone", "osVersionNumber": "27.2.1"},
                "hardwareProperties": {"ecid": 1234567890123456, "reality": "physical", "udid": "00008030-0000AAAABBBB001E"},
                "identifier": "0D9C1B3A-7E54-4F2B-8A61-3C2E9F0B7A44",
                "properties": {
                  "connection": {
                    "authenticationType": "manualPairing",
                    "pairingState": "paired",
                    "state": "connected",
                    "transportType": "wired",
                    "tunnelIPAddressString": "fd00::1",
                    "tunnelTransportProtocol": "tcp"
                  },
                  "hardware": {
                    "cpuCount": {"logicalCores": 6, "packages": 1, "physicalCores": 6},
                    "ecid": 1234567890123456,
                    "fidelity": "physical",
                    "marketingName": "iPhone 11",
                    "osPlatform": "iOS",
                    "productFamily": "iPhone",
                    "productType": "iPhone12,1",
                    "reality": "physical",
                    "serialNumber": "FIXTURE0001",
                    "supportedDeviceFamilies": [1],
                    "udid": "00008030-0000AAAABBBB001E"
                  },
                  "software": {
                    "osBuildVersions": {"buildVersion": {"name": "24B156"}},
                    "osVersionNumber": {"components": [27, 2, 1, 0, 0], "originalComponentsCount": 3, "stringValue": "27.2.1"}
                  },
                  "state": {
                    "areDeveloperDiskImageServicesAvailable": true,
                    "bootState": "booted",
                    "developerModeStatus": {"enabled": {"mode": 1}},
                    "name": "Fixture iPhone",
                    "preparednessState": 7
                  }
                },
                "tags": [],
                "visibilityClass": "default"
              },
              {
                "capabilities": [],
                "identifier": "5B0E2F61-1C7D-4A93-B8E2-6D4F0A1C9E37",
                "properties": {
                  "connection": {"pairingState": "paired", "state": "connected", "transportType": "sameMachine"},
                  "hardware": {"fidelity": "simulated", "marketingName": "iPhone Duo", "productType": "iPhone19,4", "udid": "5B0E2F61-1C7D-4A93-B8E2-6D4F0A1C9E37"},
                  "software": {"osVersionNumber": {"stringValue": "27.2"}},
                  "state": {"bootState": "booted", "name": "Fixture iPhone"}
                },
                "tags": [],
                "visibilityClass": "simulators"
              }
            ]
          }
        }
        """#.utf8)

    /// `devicectl device info displays --json-output` from devicectl 689.2 for an iPhone 11.
    package static let capturedDisplayListDocument = Data(#"""
        {
          "info": {"commandType": "devicectl.device.info.displays", "jsonVersion": 6, "outcome": "success", "version": "689.2"},
          "result": {
            "backlightState": "activeOn",
            "displays": [
              {
                "backlightState": "activeOn",
                "bounds": [[0, 0], [828, 1792]],
                "chromeIdentifier": "com.apple.dt.devicekit.chrome.phone6",
                "currentOrientation": "rot0",
                "displayId": 1,
                "name": "LCD",
                "nativeOrientation": "rot0",
                "nativeSize": [828, 1792],
                "physicalSize": [2.539877414703369, 5.496932506561279],
                "pointScale": 2,
                "primary": true,
                "type": {"integrated": {}}
              }
            ],
            "orientation": {"currentDeviceOrientation": "portrait", "currentDeviceOrientationLocked": false}
          }
        }
        """#.utf8)
}
