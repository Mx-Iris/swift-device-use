import CryptoKit
import Darwin
import Foundation

/// A failure of the background process's own machinery: its folder, socket or files. Never shown as a
/// command's error; a client that meets one runs the command in its own process instead.
struct DaemonError: Error, CustomStringConvertible, Equatable {
    var description: String

    init(_ description: String) {
        self.description = description
    }

    /// The error for a failed system call, with `errno`'s text.
    static func systemCall(_ action: String, errorNumber: Int32 = errno) -> DaemonError {
        DaemonError("\(action) failed: \(String(cString: strerror(errorNumber)))")
    }
}

/// Who a background process is: the version of device-use and the executable file it runs.
///
/// A different executable (an agent's own build next to the user's installed one), or the same file
/// rebuilt, has a different identity and so a background process of its own; neither replaces the other.
struct DaemonIdentity: Hashable, Sendable {
    let version: String
    let executablePath: String
    let modificationDate: Date
    /// The first 16 hexadecimal digits of the SHA-256 of `<version>|<executable path>|<modification time>`,
    /// which names the background process's files.
    let digest: String

    init(version: String, executablePath: String, modificationDate: Date) {
        self.version = version
        self.executablePath = executablePath
        self.modificationDate = modificationDate
        let summary = "\(version)|\(executablePath)|\(modificationDate.timeIntervalSince1970)"
        digest = SHA256.hash(data: Data(summary.utf8)).prefix(8).map { byte in String(format: "%02x", byte) }.joined()
    }

    /// The identity of the executable this process runs, with symbolic links resolved, so the link in
    /// `~/.local/bin` and the build it points to are one identity.
    static func current(version: String) throws -> DaemonIdentity {
        guard let executableURL = Bundle.main.executableURL?.resolvingSymlinksInPath() else {
            throw DaemonError("The path of the running executable is unknown.")
        }
        let executablePath = executableURL.path(percentEncoded: false)
        let attributes = try FileManager.default.attributesOfItem(atPath: executablePath)
        let modificationDate = attributes[.modificationDate] as? Date ?? .distantPast
        return DaemonIdentity(version: version, executablePath: executablePath, modificationDate: modificationDate)
    }
}

/// Where a background process keeps its files: `<folder>/<digest>.sock`, `.pid`, `.lock` and `.log`.
struct DaemonFiles: Sendable {
    let folder: URL
    let identity: DaemonIdentity

    var socketURL: URL { folder.appending(path: "\(identity.digest).sock") }
    var processIdentifierURL: URL { folder.appending(path: "\(identity.digest).pid") }
    var lockURL: URL { folder.appending(path: "\(identity.digest).lock") }
    var logURL: URL { folder.appending(path: "\(identity.digest).log") }

    /// Where a process that is finishing its commands before exiting answers `status` and `stop`, once its
    /// main socket is gone for a successor: `<digest>.<pid>.draining.sock`.
    func drainingSocketURL(processIdentifier: Int32) -> URL {
        folder.appending(path: "\(identity.digest).\(processIdentifier).draining.sock")
    }

    /// `/tmp/device-use-<uid>`. Not under `$TMPDIR`: its length would push a socket path past the 104 bytes
    /// a Unix socket address holds.
    static var defaultFolderPath: String {
        "/tmp/device-use-\(getuid())"
    }

    /// The folder at `path`, created with mode 0700 when it is missing. A folder that is a symbolic link or
    /// belongs to another user than `owner` is refused, since anyone could have put it there; a folder that
    /// others may read or write is narrowed to 0700.
    static func preparedFolder(atPath path: String = defaultFolderPath, owner: uid_t = getuid()) throws -> URL {
        var status = stat()
        if lstat(path, &status) != 0 {
            guard errno == ENOENT else {
                throw DaemonError.systemCall("Inspecting \(path)")
            }
            guard mkdir(path, 0o700) == 0 || errno == EEXIST else {
                throw DaemonError.systemCall("Creating \(path)")
            }
            guard lstat(path, &status) == 0 else {
                throw DaemonError.systemCall("Inspecting \(path)")
            }
        }
        guard status.st_mode & S_IFMT == S_IFDIR else {
            throw DaemonError("\(path) is not a folder (it may be a symbolic link); remove it so device-use can create its own.")
        }
        guard status.st_uid == owner else {
            throw DaemonError("\(path) belongs to user \(status.st_uid), not \(owner); remove it so device-use can create its own.")
        }
        if status.st_mode & 0o777 != 0o700 {
            guard chmod(path, 0o700) == 0 else {
                throw DaemonError.systemCall("Restricting \(path) to its owner")
            }
        }
        return URL(filePath: path, directoryHint: .isDirectory)
    }
}
