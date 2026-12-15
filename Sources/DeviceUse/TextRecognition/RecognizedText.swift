import CoreGraphics
import Foundation

/// One line of text recognized on a screenshot.
///
/// ```swift
/// let lines = try await screenshot.recognizedText()
/// if let settings = lines.matching("Settings").first {
///     try await session.tap(at: settings.location())
/// }
/// ```
public struct RecognizedText: Hashable, Sendable {
    /// The text as recognized.
    public var string: String
    /// How sure the recognizer is, from 0 to 1.
    public var confidence: Double
    /// Where the line is on the screenshot, in its pixels, from the top-left corner.
    public var frame: CGRect

    public init(string: String, confidence: Double, frame: CGRect) {
        self.string = string
        self.confidence = confidence
        self.frame = frame
    }

    /// The middle of the line as an input location, for a screenshot taken in `orientation`.
    ///
    /// The frame is measured on the screenshot as the user sees it, so a line read off a landscape screenshot
    /// needs the orientation the device was in; see ``ScreenLocation/pixels(x:y:orientation:)``.
    public func location(orientation: ScreenOrientation = .portrait) -> ScreenLocation {
        // Sub-pixel precision does not matter to a touch, and whole pixels read cleanly in every output.
        .pixels(x: frame.midX.rounded(), y: frame.midY.rounded(), orientation: orientation)
    }

    public static func == (left: RecognizedText, right: RecognizedText) -> Bool {
        left.string == right.string && left.confidence == right.confidence && left.frame == right.frame
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(string)
        hasher.combine(confidence)
        hasher.combine(frame.origin.x)
        hasher.combine(frame.origin.y)
        hasher.combine(frame.size.width)
        hasher.combine(frame.size.height)
    }
}

extension RecognizedText: CustomStringConvertible {
    public var description: String {
        "\"\(string)\" at \(location())"
    }
}

/// A screenshot and the lines of text recognized on it, top to bottom and left to right.
package struct TextOnScreen: Sendable {
    /// The screenshot the lines were read from; their frames are in its pixels.
    package var screenshot: Screenshot
    package var lines: [RecognizedText]

    package init(screenshot: Screenshot, lines: [RecognizedText]) {
        self.screenshot = screenshot
        self.lines = lines
    }
}

/// A reading of the screen and the orientation the interface was in when its screenshot was taken, so the
/// lines' frames can be converted to the native portrait orientation.
package struct OrientedTextOnScreen: Sendable {
    package var textOnScreen: TextOnScreen
    /// How the interface was turned; the screenshot's shape agrees with it.
    package var orientation: ScreenOrientation

    package init(textOnScreen: TextOnScreen, orientation: ScreenOrientation) {
        self.textOnScreen = textOnScreen
        self.orientation = orientation
    }
}

/// The languages text recognition tries, in order.
public enum TextRecognitionLanguages {
    /// Simplified Chinese, Traditional Chinese, Japanese, Korean, then English.
    ///
    /// Chinese comes first: with English first, Vision misses Chinese lines or reads them as Latin gibberish;
    /// with Chinese first it still reads Latin text and mixed lines such as “FaceTime通话”.
    public static let standard: [Locale.Language] = [
        Locale.Language(identifier: "zh-Hans"),
        Locale.Language(identifier: "zh-Hant"),
        Locale.Language(identifier: "ja-JP"),
        Locale.Language(identifier: "ko-KR"),
        Locale.Language(identifier: "en-US"),
    ]
}
