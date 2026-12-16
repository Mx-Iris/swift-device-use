import CoreGraphics
import DeviceUse
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A color with 16-bit sRGB components, as a device screenshot stores them.
package struct DrawnColor: Sendable, Equatable {
    package var red: UInt16
    package var green: UInt16
    package var blue: UInt16

    package init(red: UInt16, green: UInt16, blue: UInt16) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    package static let white = DrawnColor(red: 65535, green: 65535, blue: 65535)
    package static let black = DrawnColor(red: 0, green: 0, blue: 0)
    package static let gray = DrawnColor(red: 32896, green: 32896, blue: 32896)
    package static let red = DrawnColor(red: 65535, green: 0, blue: 0)

    /// This color with every component moved by `amount` of 65535; used to add noise below one 8-bit level
    /// (one 8-bit level is 257 of 65535).
    package func shifted(by amount: Int) -> DrawnColor {
        func shift(_ component: UInt16) -> UInt16 {
            UInt16(clamping: Int(component) + amount)
        }
        return DrawnColor(red: shift(red), green: shift(green), blue: shift(blue))
    }
}

/// A solid rectangle on a drawn screenshot, in pixels from the top-left corner.
package struct DrawnRectangle: Sendable, Equatable {
    package var frame: CGRect
    package var color: DrawnColor

    package init(_ frame: CGRect, _ color: DrawnColor) {
        self.frame = frame
        self.color = color
    }
}

extension Screenshot {
    /// A `width` × `height` screenshot drawn in code: `background` with each of `rectangles` filled on top,
    /// later ones over earlier ones, encoded as a 16-bit sRGB PNG like the device's screenshots.
    ///
    /// Pixels are measured from the top-left corner, as on a screenshot, so a test can say where a change is.
    package static func drawn(
        width: Int = 200,
        height: Int = 400,
        background: DrawnColor = .white,
        rectangles: [DrawnRectangle] = []
    ) -> Screenshot {
        var pixels = [DrawnColor](repeating: background, count: width * height)
        for rectangle in rectangles {
            let area = rectangle.frame.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard !area.isNull else { continue }
            for row in Int(area.minY)..<Int(area.maxY) {
                for column in Int(area.minX)..<Int(area.maxX) {
                    pixels[row * width + column] = rectangle.color
                }
            }
        }

        // Red, green, blue and an opaque alpha, 16 bits each, big-endian, rows from the top.
        var bytes = Data(capacity: width * height * 8)
        for pixel in pixels {
            for component in [pixel.red, pixel.green, pixel.blue, UInt16.max] {
                bytes.append(UInt8(component >> 8))
                bytes.append(UInt8(component & 0xFF))
            }
        }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Big.rawValue)
        guard let provider = CGDataProvider(data: bytes as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 16,
                  bitsPerPixel: 64,
                  bytesPerRow: width * 8,
                  space: colorSpace,
                  bitmapInfo: bitmapInfo,
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent)
        else {
            preconditionFailure("A \(width) × \(height) 16-bit image could not be created.")
        }
        let pngData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(pngData, UTType.png.identifier as CFString, 1, nil) else {
            preconditionFailure("A PNG encoder could not be created.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            preconditionFailure("The drawn screenshot could not be encoded as a PNG.")
        }
        return Screenshot(pngRepresentation: pngData as Data, pixelWidth: width, pixelHeight: height)
    }

    /// The bits per channel the PNG stores, such as 16.
    package var bitsPerChannel: Int? {
        guard let source = CGImageSourceCreateWithData(pngRepresentation as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else {
            return nil
        }
        return properties[kCGImagePropertyDepth] as? Int
    }
}
