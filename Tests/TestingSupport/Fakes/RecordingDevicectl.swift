import DeviceUse
import Foundation
import Synchronization

/// A devicectl that answers every command with a canned JSON document and records the commands it got,
/// without devicectl's output options.
package final class RecordingDevicectl: Sendable {
    /// Returns the JSON document for one command, or throws as a failing devicectl would.
    package typealias Responder = @Sendable (_ arguments: [String]) throws -> Data

    private let responder: Responder
    private let recordedCommands = Mutex<[[String]]>([])

    package init(responder: @escaping Responder) {
        self.responder = responder
    }

    /// The client to give an `InputSession`.
    package var client: DevicectlClient {
        DevicectlClient { [self] arguments, _ in
            recordedCommands.withLock { $0.append(arguments) }
            return try responder(arguments)
        }
    }

    /// The commands run so far, oldest first; each is its arguments after `devicectl`.
    package var commands: [[String]] {
        recordedCommands.withLock { $0 }
    }
}

extension RecordingDevicectl {
    /// A devicectl on an interface that may be turning: the n-th `device capture screenshot` writes a PNG
    /// signature and reports `screenshotSizes[n]`, and the n-th `device info displays` reports an iPhone 11
    /// display turned `currentOrientations[n]`, such as `rot270`. Each list's last value repeats once it
    /// runs out. Every other command fails the test.
    package static func turningInterface(
        screenshotSizes: [(width: Int, height: Int)],
        currentOrientations: [String]
    ) -> RecordingDevicectl {
        precondition(!screenshotSizes.isEmpty && !currentOrientations.isEmpty, "A turning interface needs a screenshot size and an orientation.")
        let remainingScreenshotSizes = Mutex(screenshotSizes)
        let remainingOrientations = Mutex(currentOrientations)
        return RecordingDevicectl { arguments in
            if arguments.starts(with: DevicectlClient.displaysCommand) {
                let currentOrientation = remainingOrientations.withLock { values in values.count > 1 ? values.removeFirst() : values[0] }
                return DevicectlFixtures.displayListDocument(currentOrientation: currentOrientation)
            }
            guard arguments.starts(with: ["device", "capture", "screenshot"]),
                  let destinationIndex = arguments.firstIndex(of: "--destination"),
                  arguments.indices.contains(destinationIndex + 1)
            else {
                throw DeviceUseError(.devicectlFailed, "The test did not expect devicectl \(arguments.joined(separator: " ")).")
            }
            let size = remainingScreenshotSizes.withLock { values in values.count > 1 ? values.removeFirst() : values[0] }
            try DevicectlClient.pngSignature.write(to: URL(filePath: arguments[destinationIndex + 1]))
            let result: [String: Any] = ["width": size.width, "height": size.height, "imageFormat": "png"]
            return try JSONSerialization.data(withJSONObject: ["info": ["outcome": "success"], "result": result])
        }
    }

    /// A devicectl whose n-th `device capture screenshot` writes `screenshots[n]`'s PNG and reports its size;
    /// the last one repeats once the list runs out. `device info displays` reports a portrait iPhone 11
    /// display. Every other command fails the test.
    package static func capturingScreenshots(_ screenshots: [Screenshot]) -> RecordingDevicectl {
        precondition(!screenshots.isEmpty, "A screenshot sequence needs a screenshot.")
        let remainingScreenshots = Mutex(screenshots)
        return RecordingDevicectl { arguments in
            if arguments.starts(with: DevicectlClient.displaysCommand) {
                return DevicectlFixtures.displayListDocument(currentOrientation: "rot0")
            }
            guard arguments.starts(with: ["device", "capture", "screenshot"]),
                  let destinationIndex = arguments.firstIndex(of: "--destination"),
                  arguments.indices.contains(destinationIndex + 1)
            else {
                throw DeviceUseError(.devicectlFailed, "The test did not expect devicectl \(arguments.joined(separator: " ")).")
            }
            let screenshot = remainingScreenshots.withLock { values in values.count > 1 ? values.removeFirst() : values[0] }
            try screenshot.pngRepresentation.write(to: URL(filePath: arguments[destinationIndex + 1]))
            let result: [String: Any] = ["width": screenshot.pixelWidth, "height": screenshot.pixelHeight, "imageFormat": "png"]
            return try JSONSerialization.data(withJSONObject: ["info": ["outcome": "success"], "result": result])
        }
    }

    /// How many of the commands so far start with `prefix`, such as ``DevicectlClient/displaysCommand``.
    package func commandCount(startingWith prefix: [String]) -> Int {
        commands.filter { arguments in arguments.starts(with: prefix) }.count
    }
}
