import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A screenshot decoded to 8-bit sRGB RGBA, for comparing two screenshots pixel by pixel.
///
/// Screenshots come as 16-bit PNGs. Translucent materials render with noise below one 8-bit level from one
/// frame to the next; decoding to 8 bits per channel, and comparing with a tolerance of a few levels, keeps
/// that noise from counting as a change.
package struct ScreenshotPixels: Sendable {
    package let pixelWidth: Int
    package let pixelHeight: Int
    /// Four bytes per pixel, red, green, blue and alpha, in rows from the top of the screenshot.
    private let rgbaBytes: [UInt8]

    /// - Throws: ``DeviceUseError/Code/devicectlFailed`` when the PNG cannot be decoded.
    package init(decoding screenshot: Screenshot) throws {
        let image = try screenshot.decodedImage()
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                      data: buffer.baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else {
                return false
            }
            // The bitmap's first row is the top of the image, as in the PNG.
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else {
            throw DeviceUseError(.devicectlFailed, "The \(width) × \(height) screenshot could not be converted to 8-bit pixels.")
        }
        self.pixelWidth = width
        self.pixelHeight = height
        self.rgbaBytes = bytes
    }

    /// The pixels inside `region` (the whole screenshot when `nil`) whose red, green or blue channel differs
    /// from `other`'s by more than `channelTolerance` levels of 255.
    ///
    /// `region` is in pixels from the top-left corner; the part of it outside the screenshot is ignored.
    /// Both screenshots must have the same size.
    package func difference(
        from other: ScreenshotPixels,
        within region: CGRect? = nil,
        channelTolerance: UInt8 = 2
    ) -> ScreenDifference {
        precondition(
            pixelWidth == other.pixelWidth && pixelHeight == other.pixelHeight,
            "Only screenshots of the same size can be compared.")
        let bounds = CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
        let area = (region?.integral ?? bounds).intersection(bounds)
        guard !area.isNull, !area.isEmpty else {
            return ScreenDifference(changedPixelCount: 0, changedBounds: nil)
        }
        let firstColumn = Int(area.minX)
        let endColumn = Int(area.maxX)
        let firstRow = Int(area.minY)
        let endRow = Int(area.maxY)
        let bytesPerRow = pixelWidth * 4
        let tolerance = Int(channelTolerance)

        var changedPixelCount = 0
        var leftmostColumn = Int.max
        var topmostRow = Int.max
        var rightmostColumn = Int.min
        var bottommostRow = Int.min
        rgbaBytes.withUnsafeBufferPointer { ownBytes in
            other.rgbaBytes.withUnsafeBufferPointer { otherBytes in
                for row in firstRow..<endRow {
                    var offset = row * bytesPerRow + firstColumn * 4
                    for column in firstColumn..<endColumn {
                        let redChange = abs(Int(ownBytes[offset]) - Int(otherBytes[offset]))
                        let greenChange = abs(Int(ownBytes[offset + 1]) - Int(otherBytes[offset + 1]))
                        let blueChange = abs(Int(ownBytes[offset + 2]) - Int(otherBytes[offset + 2]))
                        if redChange > tolerance || greenChange > tolerance || blueChange > tolerance {
                            changedPixelCount += 1
                            leftmostColumn = min(leftmostColumn, column)
                            rightmostColumn = max(rightmostColumn, column)
                            topmostRow = min(topmostRow, row)
                            bottommostRow = max(bottommostRow, row)
                        }
                        offset += 4
                    }
                }
            }
        }
        guard changedPixelCount > 0 else {
            return ScreenDifference(changedPixelCount: 0, changedBounds: nil)
        }
        return ScreenDifference(
            changedPixelCount: changedPixelCount,
            changedBounds: CGRect(
                x: leftmostColumn,
                y: topmostRow,
                width: rightmostColumn - leftmostColumn + 1,
                height: bottommostRow - topmostRow + 1))
    }
}

/// How two screenshots differ: how many pixels changed and where.
package struct ScreenDifference: Sendable, Equatable {
    package var changedPixelCount: Int
    /// The smallest rectangle of whole pixels, from the top-left corner, that holds every changed pixel;
    /// `nil` when none changed.
    package var changedBounds: CGRect?

    package init(changedPixelCount: Int, changedBounds: CGRect?) {
        self.changedPixelCount = changedPixelCount
        self.changedBounds = changedBounds
    }
}

extension Screenshot {
    /// The pixels inside `region`, a rectangle of whole pixels measured from the top-left corner, as a PNG
    /// of their own. The bit depth and color space are kept, and nothing is scaled.
    ///
    /// The result's pixels are no longer the screen's coordinates: add `region.origin` to a pixel read off
    /// it to get the pixel on this screenshot.
    ///
    /// - Throws: ``DeviceUseError/Code/locationOutOfBounds`` when `region` reaches past the screenshot,
    ///   ``DeviceUseError/Code/devicectlFailed`` when the PNG cannot be decoded or encoded.
    package func cropped(to region: CGRect) throws -> Screenshot {
        try checkContains(region)
        // CGImage crops in the image's own pixels, measured from the top-left corner.
        guard let croppedImage = try decodedImage().cropping(to: region) else {
            throw DeviceUseError(.devicectlFailed, "The screenshot could not be cropped to \(region.regionDescription).")
        }
        let pngData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(pngData, UTType.png.identifier as CFString, 1, nil) else {
            throw DeviceUseError(.devicectlFailed, "A PNG encoder could not be created for the cropped screenshot.")
        }
        CGImageDestinationAddImage(destination, croppedImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw DeviceUseError(.devicectlFailed, "The cropped screenshot could not be encoded as a PNG.")
        }
        return Screenshot(pngRepresentation: pngData as Data, pixelWidth: croppedImage.width, pixelHeight: croppedImage.height)
    }

    /// Throws unless `region`, a non-empty rectangle of whole pixels measured from the top-left corner, lies
    /// on the screenshot.
    ///
    /// - Throws: ``DeviceUseError/Code/locationOutOfBounds`` when `region` reaches past the screenshot.
    package func checkContains(_ region: CGRect) throws {
        // Bounds first: far off the screen, a region's numbers are too large to stay whole through
        // `integral`, and that is the caller's out-of-bounds error, not a broken precondition.
        guard region.minX >= 0, region.minY >= 0,
              region.maxX <= CGFloat(pixelWidth), region.maxY <= CGFloat(pixelHeight)
        else {
            throw DeviceUseError(
                .locationOutOfBounds,
                "The region \(region.regionDescription) reaches past the screenshot (\(pixelWidth) × \(pixelHeight) pixels).")
        }
        precondition(region == region.integral && region.width > 0 && region.height > 0,
                     "A region is a non-empty rectangle of whole pixels.")
    }

    /// The PNG decoded as an image.
    fileprivate func decodedImage() throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(pngRepresentation as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw DeviceUseError(.devicectlFailed, "The screenshot from devicectl cannot be read as a PNG image.")
        }
        return image
    }
}

extension CGRect {
    /// The rectangle as `x,y,width,height` in whole pixels, the way `--region` takes it, such as
    /// `0,992,828,800`.
    package var regionDescription: String {
        // Formatted, not converted to Int: a region far off any screen can hold values Int cannot, and
        // converting them would trap while describing the error.
        [minX, minY, width, height].map { value in String(format: "%.0f", Double(value)) }.joined(separator: ",")
    }
}
