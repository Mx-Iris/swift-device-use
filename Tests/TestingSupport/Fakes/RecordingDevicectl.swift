import DeviceInput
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
