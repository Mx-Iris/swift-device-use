import ArgumentParser
import DeviceUse
import Foundation

struct ScreenshotCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(
        commandName: "screenshot",
        abstract: "Save a full-resolution screenshot of the device as a PNG.",
        discussion: """
            Its pixels are the coordinates the other commands take by default. With --region, only that \
            part of the screenshot is saved, at full resolution; add the region's x and y to a pixel read \
            off it to get the pixel on the screen. It sends no input.
            """)

    @Argument(help: "Where to write the PNG. An existing file is replaced; the folder must exist.")
    var path: String

    @Option(
        help: ArgumentHelp(
            "Save only this part of the screenshot: x,y,width,height in its pixels, from the top-left corner, such as 0,992,828,800. A region reaching past the screenshot fails with locationOutOfBounds.",
            valueName: PixelRegionArgument.valueName),
        transform: PixelRegionArgument.parse)
    var region: CGRect?

    @OptionGroup var options: SessionOptions

    func validate() throws {
        _ = try ScreenshotDestination(validating: path)
    }

    /// Saves the screenshot. In a script this is all a `screenshot` step does: its result has no place for
    /// the orientation, so it reads none. For a region, the description says how its pixels map to the
    /// screen.
    func perform(on session: InputSession) async throws -> String {
        try await performAsScriptLine(on: session).detail
    }

    /// Hands over the screenshot it saved, which `run --screenshot-each` copies; a region is only part of the
    /// screen, so it hands over none then.
    func performAsScriptLine(on session: InputSession) async throws -> ScriptLineOutcome {
        let record = try await ScreenshotDestination(path: path).capture(from: session, region: region)
        guard let regionNote = record.regionNote else {
            return ScriptLineOutcome(detail: record.detail, savedScreenshot: record)
        }
        return ScriptLineOutcome(detail: "\(record.detail). \(regionNote.dropLast())")
    }

    /// Saves the screenshot and reports the orientation the interface was in when the command started, and
    /// tells a caller who got a landscape picture of a portrait screen that coordinates read off it are
    /// converted on their own. For a region, it also says how the region's pixels map to the screen.
    ///
    /// The orientation is the one read when the session started, at no cost, unless the caller's session
    /// outlives a turn of the interface (``InputStepContext/readsScreenOrientationFreshly``, as in the
    /// background process). Then it is read again after the screenshot (about 0.3 seconds), and only for
    /// `--json`, the one output that shows it; a reading that fails leaves it out rather than failing a
    /// screenshot already saved. For about a second after the interface turns it may disagree with the
    /// screenshot's shape.
    func report(on session: InputSession) async throws -> InputReport {
        let record = try await ScreenshotDestination(path: path).capture(from: session, region: region)
        let notes = [record.regionNote, record.landscapeNote].compactMap { $0 }
        let orientation: ScreenOrientation?
        if InputStepContext.readsScreenOrientationFreshly {
            orientation = options.json ? try? await session.screenOrientation : nil
        } else {
            orientation = session.screenOrientationAtStart
        }
        return InputReport(
            detail: record.detail,
            note: notes.isEmpty ? nil : notes.joined(separator: " "),
            landscape: record.landscape,
            orientation: orientation,
            region: region.map(PixelRegionRecord.init))
    }

    func run() async throws {
        try await performInput(self)
    }
}
