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

    func perform(on session: InputSession) async throws -> String {
        try await report(on: session).detail
    }

    /// Saves the screenshot and reports the orientation the interface was in, and tells a caller who got a
    /// landscape picture of a portrait screen that coordinates read off it are converted on their own.
    ///
    /// The orientation is the one the session started in, or in a script, where the interface may have
    /// turned since, read afresh after the screenshot.
    func report(on session: InputSession) async throws -> InputReport {
        let record = try await ScreenshotDestination(path: path).capture(from: session)
        let orientation = InputStepContext.readsScreenOrientationFreshly
            ? try await session.screenOrientation
            : session.screenOrientationAtStart
        return InputReport(detail: record.detail, note: record.landscapeNote, landscape: record.landscape, orientation: orientation)
    }

    func run() async throws {
        try await performInput(self)
    }
}
