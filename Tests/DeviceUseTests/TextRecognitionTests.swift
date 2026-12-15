import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import DeviceUse

/// Recognition runs Vision on images drawn here with Core Text, so no device screenshot is checked in.
///
/// The first recognition in a process can take about a minute while the system loads the recognition model;
/// the time limit leaves room for that.
@Suite("Text recognition", .timeLimit(.minutes(5)))
struct TextRecognitionTests {
    @Test("Chinese, English and mixed lines on a drawn screen are all read")
    func recognizesChineseAndEnglishOnARenderedImage() async throws {
        let screenshot = try RenderedScreen(pixelWidth: 1179, pixelHeight: 2556, labels: [
            RenderedLabel("设置", x: 120, baselineY: 400),
            RenderedLabel("App Store", x: 120, baselineY: 700),
            RenderedLabel("FaceTime通话", x: 120, baselineY: 1000),
            RenderedLabel("提醒事项", x: 120, baselineY: 1300),
        ]).screenshot()

        let lines = try await screenshot.recognizedText()

        let strings = lines.map(\.string)
        #expect(strings.contains("设置"))
        #expect(strings.contains("App Store"))
        #expect(strings.contains("FaceTime通话"))
        #expect(strings.contains("提醒事项"))
        #expect(lines.allSatisfy { (0...1).contains($0.confidence) })
    }

    @Test("a line's frame is in the screenshot's pixels, measured from the top-left corner")
    func frameIsInScreenshotPixelsFromTheTopLeft() async throws {
        let topLeft = RenderedLabel("设置", x: 100, baselineY: 300)
        let bottomRight = RenderedLabel("App Store", x: 700, baselineY: 2300)
        let screen = RenderedScreen(pixelWidth: 1179, pixelHeight: 2556, labels: [topLeft, bottomRight])

        let lines = try await screen.screenshot().recognizedText()

        let settings = try #require(lines.first { $0.string == "设置" })
        let appStore = try #require(lines.first { $0.string == "App Store" })
        expectFrame(settings.frame, isNear: screen.frame(of: topLeft))
        expectFrame(appStore.frame, isNear: screen.frame(of: bottomRight))
    }

    @Test("a screenshot shorter than 1000 pixels on its short side is read at twice its size, frames in its own pixels")
    func smallScreenshotsAreUpscaledAndFramesMappedBack() async throws {
        let label = RenderedLabel("相机", x: 500, baselineY: 1200, fontSize: 30)
        let screen = RenderedScreen(pixelWidth: 828, pixelHeight: 1792, labels: [label])
        let screenshot = try screen.screenshot()

        let recognizedImage = try VisionTextRecognizer.imageForRecognition(from: screenshot)
        #expect(recognizedImage.width == 1656)
        #expect(recognizedImage.height == 3584)

        let largeImage = try VisionTextRecognizer.imageForRecognition(
            from: RenderedScreen(pixelWidth: 1179, pixelHeight: 2556, labels: []).screenshot())
        #expect(largeImage.width == 1179)
        #expect(largeImage.height == 2556)

        let lines = try await screenshot.recognizedText()
        let camera = try #require(lines.first { $0.string == "相机" })
        expectFrame(camera.frame, isNear: screen.frame(of: label))
    }

    @Test("lines come top to bottom, and left to right within a row")
    func linesAreSortedTopToBottomLeftToRight() async throws {
        let screenshot = try RenderedScreen(pixelWidth: 1179, pixelHeight: 2556, labels: [
            RenderedLabel("邮件", x: 800, baselineY: 600),
            RenderedLabel("地图", x: 120, baselineY: 1400),
            RenderedLabel("相机", x: 120, baselineY: 600),
            RenderedLabel("时钟", x: 460, baselineY: 604),
            RenderedLabel("钱包", x: 800, baselineY: 1400),
        ]).screenshot()

        let lines = try await screenshot.recognizedText()

        #expect(lines.map(\.string) == ["相机", "时钟", "邮件", "地图", "钱包"])
    }

    @Test("lines a few pixels apart vertically still count as one row and are ordered left to right")
    func linesOnOneRowAreOrderedLeftToRightDespiteSmallVerticalOffsets() {
        let lines = [
            line("钱包", x: 600, y: 1400),
            line("邮件", x: 600, y: 600),
            line("相机", x: 100, y: 606),
            line("时钟", x: 350, y: 597),
            line("地图", x: 100, y: 1402),
        ]

        #expect(lines.sortedInReadingOrder().map(\.string) == ["相机", "时钟", "邮件", "地图", "钱包"])
    }

    @Test("a line that equals the text wins over lines that only contain it")
    func exactLineBeatsContainingLine() {
        let photos = line("照片", x: 100, y: 100)
        let caption = line("处理完成后，照片将", x: 100, y: 300)
        let album = line("照片图库", x: 100, y: 500)
        let lines = [caption, photos, album]

        #expect(lines.matching("照片") == [photos])
        #expect(lines.matching("照片将") == [caption])
        #expect(lines.matching("照片图") == [album])
        #expect(lines.matching("通讯录").isEmpty)
    }

    @Test("every line containing the text matches when none equals it")
    func everyContainingLineMatchesWithoutAnExactLine() {
        let caption = line("处理完成后，照片将", x: 100, y: 300)
        let album = line("照片图库", x: 100, y: 500)

        #expect([caption, album].matching("照片") == [caption, album])
    }

    @Test(
        "matching ignores whitespace, letter case and character width",
        arguments: ["App Store", "appstore", "APP  STORE", "ＡｐｐＳｔｏｒｅ", " app\tstore "]
    )
    func matchingIgnoresWhitespaceCaseAndWidth(text: String) {
        let appStore = line("App Store", x: 500, y: 1100)
        let lines = [line("FaceTime通话", x: 100, y: 1100), appStore]

        #expect(lines.matching(text) == [appStore])
    }

    @Test("whitespace, case and width are ignored on the recognized side too")
    func matchingNormalizesTheRecognizedLine() {
        let fullWidth = line("ＦａｃｅＴｉｍｅ 通话", x: 100, y: 1100)

        #expect([fullWidth].matching("facetime通话") == [fullWidth])
    }

    @Test("text that is empty or only whitespace matches nothing")
    func blankTextMatchesNothing() {
        let lines = [line("设置", x: 100, y: 100)]

        #expect(lines.matching("").isEmpty)
        #expect(lines.matching("  ").isEmpty)
    }

    @Test("a line's location is its middle, in the orientation the screenshot was taken in")
    func locationAppliesTheScreenshotOrientation() {
        let text = RecognizedText(string: "设置", confidence: 1, frame: CGRect(x: 100, y: 1100, width: 52, height: 28))

        #expect(text.location() == .pixels(x: 126, y: 1114))
        #expect(text.location(orientation: .portrait) == .pixels(x: 126, y: 1114, orientation: .portrait))
        #expect(text.location(orientation: .landscapeLeft) == .pixels(x: 126, y: 1114, orientation: .landscapeLeft))
        #expect(text.location(orientation: .landscapeRight) == .pixels(x: 126, y: 1114, orientation: .landscapeRight))
    }

    @Test("the location of a line is its middle rounded to whole pixels, so outputs read cleanly")
    func locationIsRoundedToWholePixels() {
        let text = RecognizedText(
            string: "设置", confidence: 0.5, frame: CGRect(x: 100.1749, y: 1102.7769, width: 51.5, height: 27.5538))
        #expect(text.location() == .pixels(x: 126, y: 1117))
        #expect(text.location().description == "pixel (126.0, 1117.0)")
        #expect(text.description == #""设置" at pixel (126.0, 1117.0)"#)
    }

    @Test("data that is not an image fails with textRecognitionFailed")
    func unreadableImageThrowsTextRecognitionFailed() async {
        let screenshot = Screenshot(pngRepresentation: Data("not a PNG".utf8), pixelWidth: 828, pixelHeight: 1792)

        await #expect {
            try await screenshot.recognizedText()
        } throws: { DeviceUseError.Code.textRecognitionFailed ~= $0 }
    }

    @Test("the standard languages put Chinese first and end with English")
    func standardLanguagesPutChineseFirst() {
        let languages = TextRecognitionLanguages.standard
        #expect(languages.map { $0.languageCode?.identifier } == ["zh", "zh", "ja", "ko", "en"])
        #expect(languages.prefix(2).map { $0.script?.identifier } == ["Hans", "Hant"])
    }

    // MARK: - Helpers

    private func line(_ string: String, x: Double, y: Double) -> RecognizedText {
        RecognizedText(string: string, confidence: 1, frame: CGRect(x: x, y: y, width: 120, height: 30))
    }

    /// Vision's box hugs the glyphs a little differently from Core Text's bounds; allow for it.
    private func expectFrame(
        _ recognized: CGRect,
        isNear drawn: CGRect,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let tolerance = max(drawn.height, 20)
        #expect(abs(recognized.midX - drawn.midX) < tolerance, "x: \(recognized) vs \(drawn)", sourceLocation: sourceLocation)
        #expect(abs(recognized.midY - drawn.midY) < tolerance, "y: \(recognized) vs \(drawn)", sourceLocation: sourceLocation)
        #expect(abs(recognized.width - drawn.width) < drawn.width * 0.5, "width: \(recognized) vs \(drawn)", sourceLocation: sourceLocation)
    }
}

/// A line of text to draw, placed by its left edge and baseline in pixels from the top-left corner.
private struct RenderedLabel {
    var string: String
    var x: Double
    var baselineY: Double
    var fontSize: Double

    init(_ string: String, x: Double, baselineY: Double, fontSize: Double = 48) {
        self.string = string
        self.x = x
        self.baselineY = baselineY
        self.fontSize = fontSize
    }

    func line() -> CTLine {
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, fontSize, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    }
}

/// A white screen with black labels on it, encoded as a PNG screenshot.
private struct RenderedScreen {
    var pixelWidth: Int
    var pixelHeight: Int
    var labels: [RenderedLabel]

    /// Where a label's glyphs are, in pixels from the top-left corner.
    func frame(of label: RenderedLabel) -> CGRect {
        let glyphBounds = CTLineGetBoundsWithOptions(label.line(), .useGlyphPathBounds)
        return CGRect(
            x: label.x + glyphBounds.minX,
            y: label.baselineY - glyphBounds.maxY,
            width: glyphBounds.width,
            height: glyphBounds.height)
    }

    func screenshot() throws -> Screenshot {
        let context = try #require(CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        for label in labels {
            // Core Graphics measures from the bottom-left corner.
            context.textPosition = CGPoint(x: label.x, y: Double(pixelHeight) - label.baselineY)
            CTLineDraw(label.line(), context)
        }
        let image = try #require(context.makeImage())
        let pngData = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(pngData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return Screenshot(pngRepresentation: pngData as Data, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
    }
}
