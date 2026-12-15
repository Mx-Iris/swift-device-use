import Foundation

/// A screenshot of a device's primary screen, as a PNG in full resolution.
///
/// The PNG's pixels are the coordinates ``ScreenLocation/pixels(x:y:orientation:)`` takes. The PNG is upright
/// as the user sees it, so while the interface is in landscape it is landscape too (``pixelWidth`` is larger
/// than ``pixelHeight`` on an iPhone): pass the orientation the device was in as `orientation`, and the
/// location is converted to the native portrait orientation.
public struct Screenshot: Sendable {
    /// The PNG file's contents.
    public var pngRepresentation: Data
    public var pixelWidth: Int
    public var pixelHeight: Int

    public init(pngRepresentation: Data, pixelWidth: Int, pixelHeight: Int) {
        self.pngRepresentation = pngRepresentation
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

extension Screenshot {
    /// Recognizes the lines of text on the screenshot, top to bottom and left to right.
    ///
    /// The first recognition after the Mac starts can take about a minute while the system loads the
    /// recognition model; later ones take about half a second.
    ///
    /// - Throws: ``DeviceUseError/Code/textRecognitionFailed`` when the screenshot cannot be read as an
    ///   image or Vision fails.
    public func recognizedText(
        languages: [Locale.Language] = TextRecognitionLanguages.standard
    ) async throws -> [RecognizedText] {
        try await VisionTextRecognizer().recognizeText(in: self, languages: languages)
    }
}
