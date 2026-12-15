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
