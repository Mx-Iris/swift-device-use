import Foundation

// The wire format between a client and the background process: each message is one JSON object on one line,
// ended by "\n". JSON never contains a raw newline (strings escape it), so a line is always a whole message.
// The client writes one request; the background process answers with events, the last of them `finished`,
// `rejected` or `status`, and closes the connection.

/// What a client asks of the background process.
enum DaemonRequest: Codable, Sendable, Equatable {
    /// Runs one command line in the background process.
    case run(DaemonRunRequest)
    /// Answers with ``DaemonEvent/status(_:)``.
    case status
    /// Stops whatever is running and exits.
    case stop
}

/// One command line to run as if it were typed in `workingDirectory`.
struct DaemonRunRequest: Codable, Sendable, Equatable {
    /// The arguments after `device-use`, exactly as the client got them.
    var arguments: [String]
    /// The client's working directory, which relative paths are resolved against.
    var workingDirectory: String
    /// The client's standard input, read in full, for a command that reads it; `nil` otherwise.
    var standardInput: Data?
    /// The ``DaemonIdentity/digest`` of the client's executable. A background process refuses a request
    /// from another executable rather than run it with different code.
    var clientDigest: String
}

/// Which of the client's streams an output line goes to.
enum DaemonOutputStream: String, Codable, Sendable {
    case standardOutput
    case standardError
}

/// What the background process sends back, in order.
enum DaemonEvent: Codable, Sendable, Equatable {
    /// The background process took the request and starts running the command: from now on its input may
    /// reach the device. Always the first event of a run that is not rejected.
    case accepted
    /// A line the command wrote, without its newline.
    case output(stream: DaemonOutputStream, line: String)
    /// The command ended with this exit status. Always the last event of a run.
    case finished(exitCode: Int32)
    /// The request was not run, for example because it came from another executable. Nothing was sent to
    /// a device; the client runs the command in its own process.
    case rejected(reason: String)
    /// The answer to ``DaemonRequest/status``.
    case status(DaemonStatus)
}

/// What `device-use daemon status` shows about one background process.
///
/// `daemon status` and `daemon stop --all` ask the processes of other executables too, which may be other
/// versions: a field added later is read with a default when it is missing, so such a process is still
/// listed and stopped.
struct DaemonStatus: Codable, Sendable, Equatable {
    var processIdentifier: Int32
    /// It is exiting and only finishes the commands it is running.
    var stopping: Bool = false
    var version: String
    var executablePath: String
    var startDate: Date
    /// When the last request ended; `nil` before the first one has.
    var lastRequestEndDate: Date?
    /// How many requests are running now.
    var runningRequestCount: Int
    /// The names of the devices the background process holds a session with.
    var devices: [String]

    private enum CodingKeys: String, CodingKey {
        case processIdentifier
        case stopping
        case version
        case executablePath
        case startDate
        case lastRequestEndDate
        case runningRequestCount
        case devices
    }
}

extension DaemonStatus {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        processIdentifier = try container.decode(Int32.self, forKey: .processIdentifier)
        version = try container.decode(String.self, forKey: .version)
        executablePath = try container.decode(String.self, forKey: .executablePath)
        startDate = try container.decode(Date.self, forKey: .startDate)
        lastRequestEndDate = try container.decodeIfPresent(Date.self, forKey: .lastRequestEndDate)
        runningRequestCount = try container.decodeIfPresent(Int.self, forKey: .runningRequestCount) ?? 0
        devices = try container.decodeIfPresent([String].self, forKey: .devices) ?? []
        stopping = try container.decodeIfPresent(Bool.self, forKey: .stopping) ?? false
    }
}

/// Turns messages into lines and back.
enum DaemonLine {
    /// `value` as one line of JSON, newline included.
    static func encode(_ value: some Encodable) throws -> Data {
        var line = try JSONEncoder().encode(value)
        line.append(UInt8(ascii: "\n"))
        return line
    }

    /// The message on `line`, with or without its newline.
    static func decode<Message: Decodable>(_ messageType: Message.Type, from line: Data) throws -> Message {
        var line = line
        if line.last == UInt8(ascii: "\n") {
            line.removeLast()
        }
        return try JSONDecoder().decode(messageType, from: line)
    }
}
