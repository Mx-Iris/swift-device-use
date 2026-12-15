import Foundation

/// A folder for one test's files, removed when the test lets go of it.
final class TemporaryFolder {
    let url = FileManager.default.temporaryDirectory.appending(path: "device-use-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    /// The path of a file named `name` inside the folder.
    func path(of name: String) -> String {
        url.appending(path: name).path(percentEncoded: false)
    }

    var pngPath: String {
        path(of: "screen.png")
    }
}
