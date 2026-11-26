import Foundation
import os.log
import FoundationToolbox

/// Runs `devicectl` for everything that has a public, versioned interface: finding devices, reading the
/// screen size, taking screenshots and writing the pasteboard. Only remote HID input goes through the
/// private CoreDevice API.
@Loggable(subsystem: loggingSubsystem)
package struct DevicectlClient: Sendable {
    /// Runs devicectl with `arguments` (without the output options) and optional standard input, and returns
    /// the JSON document it wrote. Throws `DeviceInputError` with code `.devicectlFailed` when devicectl fails.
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
            throw DeviceInputError(.devicectlFailed, "devicectl reported no readable display for device \(coreDeviceIdentifier).")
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

    /// Replaces the device's general pasteboard with `text`, written as UTF-8 plain text.
    package func copyToPasteboard(_ text: String, ofDevice coreDeviceIdentifier: String) async throws {
        let arguments = ["device", "pasteboard", "copy", "--device", coreDeviceIdentifier]
        let output = try await runJSONCommand(arguments, Data(text.utf8))
        let document = try? JSONDecoder().decode(DevicectlDocument<IgnoredResult>.self, from: output)
        if let outcome = document?.info?.outcome, outcome != "success" {
            throw DeviceInputError(.devicectlFailed, "devicectl \(arguments.joined(separator: " ")) finished with outcome \(outcome).")
        }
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
            throw DeviceInputError(.devicectlFailed, "Could not read the output of devicectl \(arguments.joined(separator: " ")): \(error)")
        }
        guard let result = document.result else {
            throw DeviceInputError(
                .devicectlFailed,
                "devicectl \(arguments.joined(separator: " ")) finished with outcome \(document.info?.outcome ?? "unknown") and no result.")
        }
        return result
    }

    // MARK: - Running devicectl

    private static func runInstalledDevicectl(arguments: [String], standardInput: Data?) async throws -> Data {
        let fileManager = FileManager.default
        guard fileManager.isExecutableFile(atPath: installedExecutableURL.path(percentEncoded: false)) else {
            throw DeviceInputError(
                .devicectlFailed,
                "devicectl is not installed at \(installedExecutableURL.path(percentEncoded: false)). Install Xcode 27 and run it once.")
        }

        // The JSON goes to a file rather than a pipe: a device list is larger than a pipe buffer, and
        // devicectl would block on a full pipe that is only read after it exits.
        let outputURL = fileManager.temporaryDirectory.appending(path: "device-input-\(UUID().uuidString).json")
        let errorURL = fileManager.temporaryDirectory.appending(path: "device-input-\(UUID().uuidString).log")
        defer {
            try? fileManager.removeItem(at: outputURL)
            try? fileManager.removeItem(at: errorURL)
        }
        fileManager.createFile(atPath: errorURL.path(percentEncoded: false), contents: nil)

        let process = Process()
        process.executableURL = installedExecutableURL
        process.arguments = arguments + ["--quiet", "--json-output", outputURL.path(percentEncoded: false)]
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
                continuation.resume(throwing: DeviceInputError(.devicectlFailed, "Could not start devicectl: \(error)"))
                return
            }
            if let inputPipe, let standardInput {
                inputPipe.fileHandleForWriting.write(standardInput)
                try? inputPipe.fileHandleForWriting.close()
            }
        }
        let elapsed = ContinuousClock.now - startTime
        #log(.debug, "devicectl \(arguments.joined(separator: " "), privacy: .public) exited \(terminationStatus) after \(elapsed.description, privacy: .public)")

        guard terminationStatus == 0 else {
            let errorText = (try? String(contentsOf: errorURL, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw DeviceInputError(
                .devicectlFailed,
                "devicectl \(arguments.joined(separator: " ")) exited with status \(terminationStatus)\(errorText.isEmpty ? "." : ": \(errorText)")")
        }
        do {
            return try Data(contentsOf: outputURL)
        } catch {
            throw DeviceInputError(.devicectlFailed, "devicectl \(arguments.joined(separator: " ")) wrote no JSON output: \(error)")
        }
    }
}
