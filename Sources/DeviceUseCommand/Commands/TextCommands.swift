import ArgumentParser
import DeviceUse
import Foundation

struct FindTextCommand: AsyncParsableCommand, InputStep {
    static let configuration = CommandConfiguration(
        commandName: "find-text",
        abstract: "List the text on the device's screen and where it is.",
        discussion: """
            Takes a screenshot and recognizes its lines of text with Vision. Without text it lists every \
            line; with text it lists the lines that read it, and fails with textNotFound when none does. \
            Lines equal to the text win over lines that only contain it; whitespace, letter case and \
            character width are ignored. Each line comes with the pixel at its middle and its size on the \
            screenshot, and how sure the recognition is; with --orientation, also the pixel in the native \
            portrait orientation. It sends no input.

            The first recognition after the Mac starts can take about a minute while the system loads the \
            recognition model; later ones take about half a second.
            """)

    @Argument(help: "The text to look for. Omit it to list every line.")
    var text: String?

    @Option(help: ArgumentHelp(
        "Also save the screenshot the text was read from here. An existing file is replaced; the folder must exist.",
        valueName: "path"))
    var screenshot: String?

    @OptionGroup var recognition: TextRecognitionOptions
    @OptionGroup var screenOrientationOption: ScreenOrientationOption
    @OptionGroup var options: SessionOptions

    func validate() throws {
        if let text, text.allSatisfy(\.isWhitespace) {
            throw ValidationError("The text to find is empty; give the text, or omit it to list every line.")
        }
        if let screenshot {
            _ = try ScreenshotDestination(validating: screenshot)
        }
    }

    /// Describes the lines found, each with where it is, for a script's result.
    func perform(on session: InputSession) async throws -> String {
        let reading = try await read(on: session)
        var detail = reading.summary
        if !reading.lines.isEmpty {
            let lineList = reading.lines.map { line in
                "\"\(line.string)\" at \(line.location(orientation: reading.orientation))"
            }
            detail += ": " + lineList.joined(separator: ", ")
        }
        if let screenshotRecord = reading.screenshotRecord {
            detail += ". \(screenshotRecord.detail)"
        }
        return detail
    }

    /// Lists the lines found one per row, before the summary, and in JSON as `texts`.
    func report(on session: InputSession) async throws -> InputReport {
        let reading = try await read(on: session)
        let note = reading.landscape && reading.orientation == .portrait ? ScreenshotRecord.landscapeHint : nil
        return InputReport(
            detail: reading.summary,
            note: note,
            landscape: reading.landscape,
            screenshot: reading.screenshotRecord,
            texts: try reading.lines.map { line in
                try RecognizedTextRecord(line, orientation: reading.orientation, screen: session.screen)
            })
    }

    func run() async throws {
        try await performInput(self)
    }

    /// What one reading of the screen found.
    private struct Reading {
        /// The lines to report: every line, or those that read ``FindTextCommand/text``.
        var lines: [RecognizedText]
        /// Such as "Found 2 lines of text" or "Found 1 line reading "设置"".
        var summary: String
        var orientation: ScreenOrientation
        /// Whether the screenshot came out landscape on a portrait screen.
        var landscape: Bool
        /// The screenshot `--screenshot` saved; `nil` without it.
        var screenshotRecord: ScreenshotRecord?
    }

    /// Takes one screenshot, saves it when `--screenshot` asks, recognizes its text and picks the lines to
    /// report.
    ///
    /// - Throws: ``DeviceUseError/Code/textNotFound`` when ``text`` is given and no line reads it, and
    ///   ``DeviceUseError/Code/locationOutOfBounds`` when `--orientation` disagrees with the screenshot's
    ///   shape. The screenshot is saved either way.
    private func read(on session: InputSession) async throws -> Reading {
        let orientation = try screenOrientationOption.screenOrientation
        let textOnScreen = try await session.readTextOnScreen(languages: recognition.languages)
        let screenshotRecord = try screenshot.map { path in
            try ScreenshotDestination(path: path).save(textOnScreen.screenshot, of: session.screen)
        }
        try Self.checkOrientation(orientation, against: textOnScreen.screenshot)

        let lines = text.map { text in textOnScreen.lines.matching(text) } ?? textOnScreen.lines
        let summary: String
        if let text {
            guard !lines.isEmpty else {
                let screenshotLocation = screenshotRecord.map { record in " The screenshot it read is at \(record.path)." } ?? ""
                throw DeviceUseError(
                    .textNotFound,
                    "No text on the screen of \(session.device.name) reads \"\(text)\".\(screenshotLocation)")
            }
            summary = "Found \(Self.lineCount(lines.count)) reading \"\(text)\""
        } else {
            summary = lines.isEmpty ? "Found no text" : "Found \(Self.lineCount(lines.count)) of text"
        }
        return Reading(
            lines: lines,
            summary: summary,
            orientation: orientation,
            landscape: textOnScreen.screenshot.isLandscape(on: session.screen),
            screenshotRecord: screenshotRecord)
    }

    /// "1 line" or "2 lines".
    private static func lineCount(_ count: Int) -> String {
        count == 1 ? "1 line" : "\(count) lines"
    }

    /// Throws `.locationOutOfBounds` when `--orientation` names a turned orientation whose shape is not the
    /// screenshot's, such as landscape-left for a portrait screenshot; the portrait pixels converted with it
    /// would be wrong. Portrait, the default, is never refused: a landscape screenshot read without
    /// `--orientation` is listed in its own pixels, with the hint to pass it.
    private static func checkOrientation(_ orientation: ScreenOrientation, against screenshot: Screenshot) throws {
        guard orientation != .portrait else { return }
        let orientationIsLandscape = orientation == .landscapeLeft || orientation == .landscapeRight
        let screenshotIsLandscape = screenshot.pixelWidth > screenshot.pixelHeight
        guard orientationIsLandscape != screenshotIsLandscape else { return }
        let screenshotShape = screenshotIsLandscape ? "landscape" : "portrait"
        let orientationShape = orientationIsLandscape ? "landscape" : "portrait"
        throw DeviceUseError(
            .locationOutOfBounds,
            "The screenshot is \(screenshotShape) (\(screenshot.pixelWidth) × \(screenshot.pixelHeight) pixels), but --orientation \(orientation) is a \(orientationShape) orientation; pass the orientation the device is in.")
    }
}

/// One line of text `find-text` reports, in results and JSON. Its numbers are kept to hundredths: Vision's
/// fractions of the image and the round trip through fractions of the screen leave noise in the digits
/// beyond.
struct RecognizedTextRecord: Encodable, Equatable {
    var text: String
    /// How sure the recognizer is, from 0 to 1.
    var confidence: Double
    /// The middle of the line, in the screenshot's pixels from its top-left corner.
    var centerX: Double
    var centerY: Double
    /// The line's size in the screenshot's pixels.
    var width: Double
    var height: Double
    /// The middle of the line in the pixels of the native portrait screen, converted with `--orientation`;
    /// `nil` (leaving the keys out) when the screenshot is portrait.
    var portraitCenterX: Double?
    var portraitCenterY: Double?

    /// The record of `line`, read off a screenshot of `screen` taken in `orientation`.
    init(_ line: RecognizedText, orientation: ScreenOrientation, screen: ScreenGeometry) throws {
        text = line.string
        confidence = Self.hundredths(line.confidence)
        centerX = Self.hundredths(line.frame.midX)
        centerY = Self.hundredths(line.frame.midY)
        width = Self.hundredths(line.frame.width)
        height = Self.hundredths(line.frame.height)
        if orientation != .portrait {
            let portraitPoint = try screen.normalizedPoint(for: line.location(orientation: orientation))
            portraitCenterX = Self.hundredths(portraitPoint.horizontal * Double(screen.pixelWidth))
            portraitCenterY = Self.hundredths(portraitPoint.vertical * Double(screen.pixelHeight))
        }
    }

    /// The row `find-text` prints for the line, such as
    /// `"设置"  pixel (126, 1117)  52 × 28  confidence 1.00`.
    var humanReadable: String {
        var columns = [
            "\"\(text)\"",
            "pixel (\(Self.wholePixels(centerX)), \(Self.wholePixels(centerY)))",
            "\(Self.wholePixels(width)) × \(Self.wholePixels(height))",
            "confidence \(String(format: "%.2f", confidence))",
        ]
        if let portraitCenterX, let portraitCenterY {
            columns.append("portrait pixel (\(Self.wholePixels(portraitCenterX)), \(Self.wholePixels(portraitCenterY)))")
        }
        return columns.joined(separator: "  ")
    }

    private static func wholePixels(_ value: Double) -> Int {
        Int(value.rounded())
    }

    /// `value` rounded to hundredths.
    private static func hundredths(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }
}
