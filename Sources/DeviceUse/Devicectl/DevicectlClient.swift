import Foundation
import os.log
import FoundationToolbox

/// Runs `devicectl` for everything that has a public, versioned interface: finding devices, reading the
/// screen size, taking screenshots, reading and setting the orientation, writing, saving and restoring the pasteboard, and
/// installing, launching, ending and removing apps, and opening URLs. Only remote HID input goes through the private CoreDevice API.
@Loggable(subsystem: loggingSubsystem)
package struct DevicectlClient: Sendable {
    /// Runs devicectl with `arguments` (without the output options) and optional standard input, and returns
    /// the JSON document it wrote. Throws `DeviceUseError` with code `.devicectlFailed` when devicectl fails.
    package var runJSONCommand: @Sendable (_ arguments: [String], _ standardInput: Data?) async throws -> Data

    package init(runJSONCommand: @escaping @Sendable (_ arguments: [String], _ standardInput: Data?) async throws -> Data) {
        self.runJSONCommand = runJSONCommand
    }

    /// The devicectl inside the CoreDevice framework this package links against. Xcode's `xcrun devicectl`
    /// is a wrapper script that may run `xcodebuild -runFirstLaunch` first when its expected CoreDevice
    /// version differs from the installed one; calling the framework's own copy avoids that and keeps both
    /// at the same version.
    package static let installedExecutableURL = URL(
        filePath: "/Library/Developer/PrivateFrameworks/CoreDevice.framework/Versions/A/Resources/bin/devicectl")

    package static let live = DevicectlClient { arguments, standardInput in
        try await runInstalledDevicectl(arguments: arguments, standardInput: standardInput)
    }

    // MARK: - Commands

    package func listDevices() async throws -> [DevicectlDevice] {
        let list = try await decodedResult(of: DevicectlDeviceList.self, arguments: ["list", "devices"])
        return list.devices
    }

    /// The size and scale of the device's primary display.
    package func primaryDisplayGeometry(ofDevice coreDeviceIdentifier: String) async throws -> ScreenGeometry {
        let list = try await decodedResult(
            of: DevicectlDisplayList.self,
            arguments: ["device", "info", "displays", "--device", coreDeviceIdentifier])
        guard let display = list.displays.first(where: { $0.primary == true }) ?? list.displays.first,
              let geometry = ScreenGeometry(display)
        else {
            throw DeviceUseError(.devicectlFailed, "devicectl reported no readable display for device \(coreDeviceIdentifier).")
        }
        return geometry
    }

    /// Captures the device's primary display as a PNG at `destination` and returns its size in pixels.
    package func captureScreenshot(ofDevice coreDeviceIdentifier: String, to destination: URL) async throws -> DevicectlScreenshot {
        try await decodedResult(
            of: DevicectlScreenshot.self,
            arguments: [
                "device", "capture", "screenshot", "--device", coreDeviceIdentifier,
                "--destination", destination.path(percentEncoded: false),
            ])
    }

    /// The device's orientation as devicectl names it: the simulated one once it has been set.
    package func deviceOrientation(ofDevice coreDeviceIdentifier: String) async throws -> String {
        let orientation = try await decodedResult(
            of: DevicectlOrientation.self,
            arguments: ["device", "orientation", "get", "--device", coreDeviceIdentifier])
        guard let name = orientation.deviceOrientation else {
            throw DeviceUseError(.devicectlFailed, "devicectl reported no orientation for device \(coreDeviceIdentifier).")
        }
        return name
    }

    /// Makes the device report the orientation devicectl calls `name`.
    package func setDeviceOrientation(_ name: String, ofDevice coreDeviceIdentifier: String) async throws {
        try await runCheckingOutcome(["device", "orientation", "set", "--device", coreDeviceIdentifier, name])
    }

    /// Replaces the device's general pasteboard with `text`, written as UTF-8 plain text.
    package func copyToPasteboard(_ text: String, ofDevice coreDeviceIdentifier: String) async throws {
        try await runCheckingOutcome(["device", "pasteboard", "copy", "--device", coreDeviceIdentifier], standardInput: Data(text.utf8))
    }

    /// Writes the device's general pasteboard, every item with every type and all of their data, to the Mac
    /// pasteboard `hostPasteboardName`, and returns how many items devicectl says it wrote: `0` when the
    /// device pasteboard was empty, which leaves the Mac pasteboard untouched, and `nil` when devicectl does
    /// not say.
    @discardableResult
    package func transferPasteboardToHost(named hostPasteboardName: String, ofDevice coreDeviceIdentifier: String) async throws -> Int? {
        let transfer = try await outcomeCheckedResult(
            of: DevicectlPasteboardTransfer.self,
            arguments: [
                "device", "pasteboard", "transfer", "from", "--device", coreDeviceIdentifier,
                "--data-policy", "all-resolved", "--host-pasteboard", hostPasteboardName,
            ])
        return transfer?.itemCount
    }

    /// Leaves the device's general pasteboard as close to empty as devicectl can: one plain-text item with
    /// no characters. devicectl cannot remove every item, and `transfer to` from an empty Mac pasteboard
    /// only prints “Host pasteboard is empty.” and changes nothing.
    package func emptyPasteboard(ofDevice coreDeviceIdentifier: String) async throws {
        try await copyToPasteboard("", ofDevice: coreDeviceIdentifier)
    }

    /// Replaces the device's general pasteboard with every item and type of the Mac pasteboard
    /// `hostPasteboardName`.
    package func transferPasteboardFromHost(named hostPasteboardName: String, ofDevice coreDeviceIdentifier: String) async throws {
        try await runCheckingOutcome([
            "device", "pasteboard", "transfer", "to", "--device", coreDeviceIdentifier,
            "--data-policy", "all-resolved", "--host-pasteboard", hostPasteboardName,
        ])
    }

    /// Installs the app bundle at `applicationURL`, replacing an installed copy of the same app.
    package func installApplication(at applicationURL: URL, ofDevice coreDeviceIdentifier: String) async throws {
        try await runCheckingOutcome([
            "device", "install", "app", "--device", coreDeviceIdentifier, applicationURL.path(percentEncoded: false),
        ])
    }

    /// Launches an installed app in the foreground and returns its process identifier.
    package func launchApplication(
        bundleIdentifier: String,
        arguments launchArguments: [String],
        environment: [String: String],
        terminatingExisting: Bool,
        ofDevice coreDeviceIdentifier: String
    ) async throws -> Int32 {
        var arguments = ["device", "process", "launch", "--device", coreDeviceIdentifier]
        if terminatingExisting {
            arguments.append("--terminate-existing")
        }
        if !environment.isEmpty {
            let environmentJSON = try JSONSerialization.data(withJSONObject: environment, options: [.sortedKeys])
            arguments += ["--environment-variables", String(decoding: environmentJSON, as: UTF8.self)]
        }
        arguments.append(bundleIdentifier)
        if !launchArguments.isEmpty {
            arguments += ["--"] + launchArguments
        }
        let launched = try await decodedResult(of: DevicectlLaunchedProcess.self, arguments: arguments)
        guard let processIdentifier = launched.process?.processIdentifier else {
            throw DeviceUseError(.devicectlFailed, "devicectl launched \(bundleIdentifier) but reported no process identifier.")
        }
        return processIdentifier
    }

    /// The installed apps with exactly this bundle identifier, system apps included; empty when none is.
    package func applications(withBundleIdentifier bundleIdentifier: String, ofDevice coreDeviceIdentifier: String) async throws -> [DevicectlApplicationList.Application] {
        try await decodedResult(
            of: DevicectlApplicationList.self,
            arguments: [
                "device", "info", "apps", "--device", coreDeviceIdentifier,
                "--include-all-apps", "--bundle-id", bundleIdentifier,
            ]
        ).apps
    }

    /// Removes an installed app, and its data, from the device.
    package func uninstallApplication(bundleIdentifier: String, ofDevice coreDeviceIdentifier: String) async throws {
        try await runCheckingOutcome(["device", "uninstall", "app", "--device", coreDeviceIdentifier, bundleIdentifier])
    }

    /// Opens `url` with the app the device has registered for its scheme, bringing that app to the foreground.
    package func openURL(_ url: URL, ofDevice coreDeviceIdentifier: String) async throws {
        try await runCheckingOutcome(["device", "process", "openURL", "--device", coreDeviceIdentifier, url.absoluteString])
    }

    /// Every process running on the device.
    package func runningProcesses(ofDevice coreDeviceIdentifier: String) async throws -> [DevicectlProcessList.Process] {
        try await decodedResult(
            of: DevicectlProcessList.self,
            arguments: ["device", "info", "processes", "--device", coreDeviceIdentifier]
        ).runningProcesses
    }

    /// The process identifier of the process whose executable file is named `executableName`, such as
    /// `dtuhidd`, the remote HID service; `nil` when none is running.
    package func processIdentifier(ofExecutableNamed executableName: String, ofDevice coreDeviceIdentifier: String) async throws -> Int32? {
        try await runningProcesses(ofDevice: coreDeviceIdentifier).first { process in
            process.executable.flatMap(URL.init(string:))?.lastPathComponent == executableName
        }?.processIdentifier
    }

    /// Sends SIGTERM to one process.
    package func terminateProcess(_ processIdentifier: Int32, ofDevice coreDeviceIdentifier: String) async throws {
        try await runCheckingOutcome([
            "device", "process", "terminate", "--device", coreDeviceIdentifier, "--pid", String(processIdentifier),
        ])
    }

    /// Runs a command whose result this package does not read, and fails when devicectl reports an outcome
    /// other than success.
    private func runCheckingOutcome(_ arguments: [String], standardInput: Data? = nil) async throws {
        _ = try await outcomeCheckedResult(of: IgnoredResult.self, arguments: arguments, standardInput: standardInput)
    }

    /// Runs devicectl, fails when it reports an outcome other than success, and returns its result when the
    /// result reads as `Result`; `nil` when it does not, since these commands are judged by their outcome.
    private func outcomeCheckedResult<Result: Decodable>(
        of resultType: Result.Type,
        arguments: [String],
        standardInput: Data? = nil
    ) async throws -> Result? {
        let output = try await runJSONCommand(arguments, standardInput)
        let document = try? JSONDecoder().decode(DevicectlDocument<Result>.self, from: output)
        if let outcome = document?.info?.outcome, outcome != "success" {
            throw DeviceUseError(.devicectlFailed, "devicectl \(arguments.joined(separator: " ")) finished with outcome \(outcome).")
        }
        return document?.result
    }

    private struct IgnoredResult: Decodable {
        init(from decoder: any Decoder) throws {}
    }

    private func decodedResult<Result: Decodable>(of resultType: Result.Type, arguments: [String]) async throws -> Result {
        let output = try await runJSONCommand(arguments, nil)
        let document: DevicectlDocument<Result>
        do {
            document = try JSONDecoder().decode(DevicectlDocument<Result>.self, from: output)
        } catch {
            throw DeviceUseError(.devicectlFailed, "Could not read the output of devicectl \(arguments.joined(separator: " ")): \(error)")
        }
        guard let result = document.result else {
            throw DeviceUseError(
                .devicectlFailed,
                "devicectl \(arguments.joined(separator: " ")) finished with outcome \(document.info?.outcome ?? "unknown") and no result.")
        }
        return result
    }

    // MARK: - Running devicectl

    /// `arguments` with devicectl's output options added. They go before a `--`, because devicectl passes
    /// everything after it to the process it launches.
    package static func arguments(_ arguments: [String], writingJSONTo outputPath: String) -> [String] {
        let outputOptions = ["--quiet", "--json-output", outputPath]
        guard let terminatorIndex = arguments.firstIndex(of: "--") else {
            return arguments + outputOptions
        }
        var argumentsWithOutput = arguments
        argumentsWithOutput.insert(contentsOf: outputOptions, at: terminatorIndex)
        return argumentsWithOutput
    }

    /// The words of a devicectl command before its first option, such as "device process openURL": what the
    /// debug log may show in the clear. URLs, paths, bundle identifiers and environments come after options.
    package static func publicCommandName(of arguments: [String]) -> String {
        arguments.prefix { argument in !argument.hasPrefix("-") }.joined(separator: " ")
    }

    private static func runInstalledDevicectl(arguments: [String], standardInput: Data?) async throws -> Data {
        let fileManager = FileManager.default
        guard fileManager.isExecutableFile(atPath: installedExecutableURL.path(percentEncoded: false)) else {
            throw DeviceUseError(
                .devicectlFailed,
                "devicectl is not installed at \(installedExecutableURL.path(percentEncoded: false)). Install Xcode 27 and run it once.")
        }

        // The JSON goes to a file rather than a pipe: a device list is larger than a pipe buffer, and
        // devicectl would block on a full pipe that is only read after it exits.
        let outputURL = fileManager.temporaryDirectory.appending(path: "device-use-\(UUID().uuidString).json")
        let errorURL = fileManager.temporaryDirectory.appending(path: "device-use-\(UUID().uuidString).log")
        defer {
            try? fileManager.removeItem(at: outputURL)
            try? fileManager.removeItem(at: errorURL)
        }
        fileManager.createFile(atPath: errorURL.path(percentEncoded: false), contents: nil)

        let process = Process()
        process.executableURL = installedExecutableURL
        process.arguments = Self.arguments(arguments, writingJSONTo: outputURL.path(percentEncoded: false))
        process.standardOutput = FileHandle.nullDevice
        process.standardError = try FileHandle(forWritingTo: errorURL)
        let inputPipe = standardInput.map { _ in Pipe() }
        process.standardInput = inputPipe ?? FileHandle.nullDevice

        let startTime = ContinuousClock.now
        let terminationStatus: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { finishedProcess in
                continuation.resume(returning: finishedProcess.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: DeviceUseError(.devicectlFailed, "Could not start devicectl: \(error)"))
                return
            }
            if let inputPipe, let standardInput {
                inputPipe.fileHandleForWriting.write(standardInput)
                try? inputPipe.fileHandleForWriting.close()
            }
        }
        let elapsed = ContinuousClock.now - startTime
        // Only the command name is public: the rest can hold a URL with a token, an app's environment or a path.
        #log(.debug, "devicectl \(publicCommandName(of: arguments), privacy: .public) \(arguments.joined(separator: " "), privacy: .private) exited \(terminationStatus) after \(elapsed.description, privacy: .public)")

        guard terminationStatus == 0 else {
            let errorText = (try? String(contentsOf: errorURL, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw DeviceUseError(
                .devicectlFailed,
                "devicectl \(arguments.joined(separator: " ")) exited with status \(terminationStatus)\(errorText.isEmpty ? "." : ": \(errorText)")")
        }
        do {
            return try Data(contentsOf: outputURL)
        } catch {
            throw DeviceUseError(.devicectlFailed, "devicectl \(arguments.joined(separator: " ")) wrote no JSON output: \(error)")
        }
    }
}
