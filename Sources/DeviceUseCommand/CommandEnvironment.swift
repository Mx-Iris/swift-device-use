import ArgumentParser
import DeviceUse
import Foundation
import Synchronization

/// What a command takes from its surroundings: the folder relative paths start from, its standard input, and
/// where it reports a failure besides its output.
///
/// A command run in its own process uses the process's own. The background process runs commands for
/// several clients at once in one process, so it sets these per request instead; every relative path and
/// every read of standard input in the command line goes through here.
enum CommandEnvironment {
    /// The folder relative paths are resolved against; `nil` uses the process's working directory.
    @TaskLocal static var workingDirectory: URL? = nil

    /// The standard input a request brought along, read in full by the client; `nil` reads the process's
    /// own.
    @TaskLocal static var standardInput: Data? = nil

    /// Collects the errors a command failed with, for the background process, which has to tell a lost
    /// connection from an ordinary failure after the command has already written the failure out.
    @TaskLocal static var failureRecorder: CommandFailureRecorder? = nil

    /// The file URL for `path`, relative to ``workingDirectory`` when it is not absolute.
    static func resolvedURL(forPath path: String, directoryHint: URL.DirectoryHint = .inferFromPath) -> URL {
        guard let workingDirectory, !path.hasPrefix("/") else {
            return URL(filePath: path, directoryHint: directoryHint)
        }
        return URL(filePath: path, directoryHint: directoryHint, relativeTo: workingDirectory)
    }

    /// The standard input as UTF-8 text: the request's when there is one, otherwise the process's, read to
    /// its end.
    static func standardInputText() throws -> String {
        let data = standardInput ?? FileHandle.standardInput.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else {
            throw ValidationError("Standard input is not valid UTF-8.")
        }
        return text
    }

    /// Notes that the command failed with `error`, for ``failureRecorder``.
    static func recordFailure(_ error: any Error) {
        failureRecorder?.record(error)
    }
}

/// The error codes of the failures a command reported, in order.
final class CommandFailureRecorder: Sendable {
    private let recordedCodes = Mutex<[DeviceUseError.Code]>([])

    var codes: [DeviceUseError.Code] {
        recordedCodes.withLock { $0 }
    }

    func record(_ error: any Error) {
        guard let code = (error as? DeviceUseError)?.code else {
            return
        }
        recordedCodes.withLock { $0.append(code) }
    }
}
