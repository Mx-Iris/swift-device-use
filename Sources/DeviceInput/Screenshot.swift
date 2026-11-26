import Foundation

/// A screenshot of a device's primary screen, as a PNG in full resolution.
///
/// While the interface is in the device's native orientation, the PNG's pixels are the coordinates
/// ``ScreenLocation/pixels(x:y:)`` takes.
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
