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

    func validate() throws {
        _ = try ScreenshotDestination(validating: path)
    }

    /// Saves the screenshot. In a script this is all a `screenshot` step does: its result has no place for
    /// the orientation, so it reads none.
    func perform(on session: InputSession) async throws -> String {
        try await ScreenshotDestination(path: path).capture(from: session).detail
    }

    /// Saves the screenshot and reports the orientation the interface was in when the command started, and
    /// tells a caller who got a landscape picture of a portrait screen that coordinates read off it are
    /// converted on their own.
    ///
    /// The orientation costs nothing to report; for about a second after the interface turns it may
    /// disagree with the screenshot's shape.
    func report(on session: InputSession) async throws -> InputReport {
        let record = try await ScreenshotDestination(path: path).capture(from: session)
        return InputReport(
            detail: record.detail, note: record.landscapeNote, landscape: record.landscape, orientation: session.screenOrientationAtStart)
    }

    func run() async throws {
        try await performInput(self)
    }
}
