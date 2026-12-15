import ArgumentParser
import DeviceUse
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
        try await report(on: session).detail
    }

    /// Saves the screenshot, and tells a caller who got a landscape picture of a portrait screen that
    /// coordinates read off it need `--orientation`.
    func report(on session: InputSession) async throws -> InputReport {
        let screenshot = try await session.screenshot()
        try screenshot.pngRepresentation.write(to: destination, options: .atomic)
        let screenIsPortrait = session.screen.pixelHeight > session.screen.pixelWidth
        let landscape = screenIsPortrait && screenshot.pixelWidth > screenshot.pixelHeight
        return InputReport(
            detail: "Saved the screenshot (\(screenshot.pixelWidth) × \(screenshot.pixelHeight) pixels) to \(path)",
            note: landscape ? Self.landscapeHint : nil,
            landscape: landscape)
    }

    /// The sentence that follows the result when the screenshot is landscape.
    static let landscapeHint =
        "The screenshot is landscape: pass --orientation landscape-left or landscape-right with coordinates read off it."

    func run() async throws {
        try await performInput(self)
    }
}
