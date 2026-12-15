import Foundation
import Testing
import DeviceUse
import TestingSupport

@Suite("Installing, launching, ending and removing apps, and opening URLs")
struct InputSessionApplicationTests {
    private let deviceIdentifier = DeviceDescription.fixture().coreDeviceIdentifier.uuidString
    private let bundleURL = "file:///private/var/containers/Bundle/Application/52E17A7A-B12D-4F40-84E5-047C723ADFD0/My%20App.app/"

    private func session(with devicectl: RecordingDevicectl) -> InputSession {
        let clock = ImmediateClock()
        return InputSession.recording(transport: RecordingInputTransport(clock: clock), clock: clock, devicectl: devicectl.client)
    }

    /// A temporary `.app` folder whose Info.plist names `bundleIdentifier`, removed when the test ends.
    private func temporaryApplicationBundle(bundleIdentifier: String?) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "device-use-\(UUID().uuidString)")
        let bundle = folder.appending(path: "MyApp.app")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        if let bundleIdentifier {
            let propertyList = try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": bundleIdentifier], format: .xml, options: 0)
            try propertyList.write(to: bundle.appending(path: "Info.plist"))
        }
        return bundle
    }

    @Test("installing a path that is not an app bundle fails before contacting the device", arguments: [false, true])
    func installRejectsAPathThatIsNotAnAppBundle(hasBundleFolder: Bool) async throws {
        let devicectl = RecordingDevicectl { _ in DevicectlFixtures.successDocument }
        let path = hasBundleFolder
            ? try temporaryApplicationBundle(bundleIdentifier: nil)
            : FileManager.default.temporaryDirectory.appending(path: "device-use-missing-\(UUID().uuidString)/MyApp.app")
        defer { try? FileManager.default.removeItem(at: path.deletingLastPathComponent()) }

        await #expect {
            try await session(with: devicectl).installApplication(at: path)
        } throws: { DeviceUseError.Code.applicationNotFound ~= $0 }
        #expect(devicectl.commands.isEmpty)
    }

    @Test("installing passes the bundle to devicectl and returns the bundle identifier from its Info.plist")
    func installReturnsTheBundleIdentifierFromTheInfoPropertyList() async throws {
        let bundle = try temporaryApplicationBundle(bundleIdentifier: "com.example.MyApp")
        defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
        let devicectl = RecordingDevicectl { _ in DevicectlFixtures.successDocument }

        let bundleIdentifier = try await session(with: devicectl).installApplication(at: bundle)

        #expect(bundleIdentifier == "com.example.MyApp")
        #expect(devicectl.commands == [
            ["device", "install", "app", "--device", deviceIdentifier, bundle.path(percentEncoded: false)],
        ])
    }

    @Test("launching passes the app's arguments after -- and its environment as JSON")
    func launchPassesArgumentsAfterTheTerminatorAndEnvironmentAsJSON() async throws {
        let devicectl = RecordingDevicectl { _ in DevicectlFixtures.launchedProcessDocument(processIdentifier: 1234) }

        try await session(with: devicectl).launchApplication(
            bundleIdentifier: "com.example.MyApp",
            arguments: ["--reset-state", "-AppleLanguages", "(en)"],
            environment: ["DEBUG_MODE": "1", "API_HOST": "staging"],
            terminatingExisting: true)

        #expect(devicectl.commands == [[
            "device", "process", "launch", "--device", deviceIdentifier, "--terminate-existing",
            "--environment-variables", #"{"API_HOST":"staging","DEBUG_MODE":"1"}"#,
            "com.example.MyApp", "--", "--reset-state", "-AppleLanguages", "(en)",
        ]])
    }

    @Test("launching returns the process identifier devicectl reports, with no options when none are given")
    func launchReturnsTheProcessIdentifier() async throws {
        let devicectl = RecordingDevicectl { _ in DevicectlFixtures.launchedProcessDocument(processIdentifier: 1234) }

        let processIdentifier = try await session(with: devicectl).launchApplication(bundleIdentifier: "com.example.MyApp")

        #expect(processIdentifier == 1234)
        #expect(devicectl.commands == [["device", "process", "launch", "--device", deviceIdentifier, "com.example.MyApp"]])
    }

    @Test("a launch that fails for an app that is not installed reports applicationNotFound")
    func launchOfAMissingAppThrowsApplicationNotFound() async throws {
        let devicectl = RecordingDevicectl { arguments in
            if arguments.starts(with: ["device", "process", "launch"]) {
                throw DeviceUseError(.devicectlFailed, "devicectl exited with status 1: The application could not be found.")
            }
            return DevicectlFixtures.applicationListDocument([])
        }

        await #expect {
            try await session(with: devicectl).launchApplication(bundleIdentifier: "com.example.Missing")
        } throws: { DeviceUseError.Code.applicationNotFound ~= $0 }
    }

    @Test("a launch that fails for an installed app keeps devicectl's error")
    func launchFailureOfAnInstalledAppKeepsTheDevicectlError() async throws {
        let devicectl = RecordingDevicectl { [bundleURL] arguments in
            if arguments.starts(with: ["device", "process", "launch"]) {
                throw DeviceUseError(.devicectlFailed, "devicectl exited with status 1: The device is locked.")
            }
            return DevicectlFixtures.applicationListDocument([("com.example.MyApp", bundleURL)])
        }

        await #expect {
            try await session(with: devicectl).launchApplication(bundleIdentifier: "com.example.MyApp")
        } throws: { error in
            DeviceUseError.Code.devicectlFailed ~= error && String(describing: error).contains("locked")
        }
    }

    @Test("ending an app finds its processes by the bundle's location and sends each SIGTERM")
    func terminateFindsTheProcessByTheAppBundleURL() async throws {
        let devicectl = RecordingDevicectl { [bundleURL] arguments in
            switch Array(arguments.prefix(3)) {
            case ["device", "info", "apps"]:
                return DevicectlFixtures.applicationListDocument([("com.example.MyApp", bundleURL)])
            case ["device", "info", "processes"]:
                return DevicectlFixtures.processListDocument([
                    (37, "file:///System/Library/CoreServices/SpringBoard.app/SpringBoard"),
                    (4321, bundleURL + "My%20App"),
                    (4322, "file:///var/containers/Bundle/Application/52E17A7A-B12D-4F40-84E5-047C723ADFD0/My%20App.app/PlugIns/Widget.appex/Widget"),
                    (999, "file:///private/var/containers/Bundle/Application/52E17A7A-B12D-4F40-84E5-047C723ADFD0/My%20App.application/Other"),
                ])
            default:
                return DevicectlFixtures.successDocument
            }
        }

        let wasRunning = try await session(with: devicectl).terminateApplication(bundleIdentifier: "com.example.MyApp")

        #expect(wasRunning)
        #expect(devicectl.commands == [
            ["device", "info", "apps", "--device", deviceIdentifier, "--include-all-apps", "--bundle-id", "com.example.MyApp"],
            ["device", "info", "processes", "--device", deviceIdentifier],
            ["device", "process", "terminate", "--device", deviceIdentifier, "--pid", "4321"],
            ["device", "process", "terminate", "--device", deviceIdentifier, "--pid", "4322"],
        ])
    }

    @Test("ending an app that is not running reports false and ends nothing")
    func terminateReportsNotRunningWithoutFailing() async throws {
        let devicectl = RecordingDevicectl { [bundleURL] arguments in
            arguments.starts(with: ["device", "info", "apps"])
                ? DevicectlFixtures.applicationListDocument([("com.example.MyApp", bundleURL)])
                : DevicectlFixtures.processListDocument([(37, "file:///System/Library/CoreServices/SpringBoard.app/SpringBoard")])
        }

        let wasRunning = try await session(with: devicectl).terminateApplication(bundleIdentifier: "com.example.MyApp")

        #expect(!wasRunning)
        #expect(!devicectl.commands.contains { $0.starts(with: ["device", "process", "terminate"]) })
    }

    @Test("ending an app that is not installed reports applicationNotFound")
    func terminateUnknownBundleIdentifierThrowsApplicationNotFound() async throws {
        let devicectl = RecordingDevicectl { _ in DevicectlFixtures.applicationListDocument([]) }

        await #expect {
            try await session(with: devicectl).terminateApplication(bundleIdentifier: "com.example.Missing")
        } throws: { DeviceUseError.Code.applicationNotFound ~= $0 }
        #expect(devicectl.commands.count == 1)
    }

    // MARK: - Opening URLs

    @Test("opening a URL passes it to devicectl's openURL as written")
    func openPassesTheURLToDevicectl() async throws {
        let devicectl = RecordingDevicectl { _ in DevicectlFixtures.successDocument }

        try await session(with: devicectl).open(try #require(URL(string: "myapp://orders/42?highlight=true")))

        #expect(devicectl.commands == [
            ["device", "process", "openURL", "--device", deviceIdentifier, "myapp://orders/42?highlight=true"],
        ])
    }

    @Test("opening a URL that devicectl refuses reports devicectlFailed with devicectl's own words")
    func openReportsDevicectlFailure() async throws {
        let refusing = RecordingDevicectl { _ in
            throw DeviceUseError(.devicectlFailed, "devicectl exited with status 1: No application is registered to handle nosuchscheme.")
        }
        let failedOutcome = RecordingDevicectl { _ in Data(#"{"info": {"outcome": "failed"}}"#.utf8) }
        let url = try #require(URL(string: "nosuchscheme://x"))

        await #expect {
            try await session(with: refusing).open(url)
        } throws: { error in
            DeviceUseError.Code.devicectlFailed ~= error && String(describing: error).contains("No application is registered")
        }
        await #expect {
            try await session(with: failedOutcome).open(url)
        } throws: { DeviceUseError.Code.devicectlFailed ~= $0 }
    }

    // MARK: - Removing apps

    @Test("removing an installed app checks that it is installed, then uninstalls it by bundle identifier")
    func uninstallRemovesAnInstalledApp() async throws {
        let devicectl = RecordingDevicectl { [bundleURL] arguments in
            arguments.starts(with: ["device", "info", "apps"])
                ? DevicectlFixtures.applicationListDocument([("com.example.MyApp", bundleURL)])
                : DevicectlFixtures.successDocument
        }

        try await session(with: devicectl).uninstallApplication(bundleIdentifier: "com.example.MyApp")

        #expect(devicectl.commands == [
            ["device", "info", "apps", "--device", deviceIdentifier, "--include-all-apps", "--bundle-id", "com.example.MyApp"],
            ["device", "uninstall", "app", "--device", deviceIdentifier, "com.example.MyApp"],
        ])
    }

    @Test("removing an app that is not installed reports applicationNotFound and removes nothing")
    func uninstallOfAMissingAppThrowsApplicationNotFound() async throws {
        let devicectl = RecordingDevicectl { _ in DevicectlFixtures.applicationListDocument([]) }

        await #expect {
            try await session(with: devicectl).uninstallApplication(bundleIdentifier: "com.example.Missing")
        } throws: { DeviceUseError.Code.applicationNotFound ~= $0 }
        #expect(devicectl.commands.count == 1)
        #expect(!devicectl.commands.contains { $0.starts(with: ["device", "uninstall"]) })
    }

    @Test("removing an installed app that devicectl refuses to remove reports devicectlFailed")
    func uninstallReportsDevicectlFailure() async throws {
        let devicectl = RecordingDevicectl { [bundleURL] arguments in
            if arguments.starts(with: ["device", "uninstall"]) {
                throw DeviceUseError(.devicectlFailed, "devicectl exited with status 1: The app cannot be removed.")
            }
            return DevicectlFixtures.applicationListDocument([("com.apple.Preferences", bundleURL)])
        }

        await #expect {
            try await session(with: devicectl).uninstallApplication(bundleIdentifier: "com.apple.Preferences")
        } throws: { error in
            DeviceUseError.Code.devicectlFailed ~= error && String(describing: error).contains("cannot be removed")
        }
    }
}
