import ArgumentParser
import DeviceInput
import Foundation

struct ScreenshotCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(
        commandName: "screenshot",
        abstract: "Save a full-resolution screenshot of the device as a PNG.",
        discussion: "Its pixels are the coordinates the other commands take by default. It sends no input.")

    @Argument(help: "Where to write the PNG. An existing file is replaced; the folder must exist.")
    var path: String

    @OptionGroup var options: SessionOptions

    private var destination: URL {
        URL(filePath: path)
    }

    func validate() throws {
        let folder = destination.deletingLastPathComponent()
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false), isDirectory: &isFolder),
              isFolder.boolValue
        else {
            throw ValidationError("The folder for \(path) does not exist.")
        }
    }

    func perform(on session: InputSession) async throws -> String {
        let screenshot = try await session.screenshot()
        try screenshot.pngRepresentation.write(to: destination, options: .atomic)
        return "Saved the screenshot (\(screenshot.pixelWidth) × \(screenshot.pixelHeight) pixels) to \(path)"
    }

    func run() async throws {
        try await performInput(self)
    }
}
