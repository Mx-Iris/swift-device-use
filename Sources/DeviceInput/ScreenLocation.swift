/// A place on the device's screen, in whichever unit the caller has at hand.
///
/// ```swift
/// try await session.tap(at: .pixels(x: 509, y: 818))        // read off a screenshot
/// try await session.tap(at: .points(x: 254.5, y: 409))      // from a layout in points
/// try await session.tap(at: .normalized(x: 0.5, y: 0.5))    // the middle of the screen
/// ```
///
/// All three are measured from the top-left corner of the device's native orientation, which is portrait for
/// iPhone and iPad, whatever the current interface orientation.
public struct ScreenLocation: Hashable, Sendable {
    enum Storage: Hashable, Sendable {
        case normalized(x: Double, y: Double)
        case pixels(x: Double, y: Double)
        case points(x: Double, y: Double)
    }

    let storage: Storage

    /// A location as fractions of the screen's width and height, from 0 to 1.
    public static func normalized(x: Double, y: Double) -> ScreenLocation {
        ScreenLocation(storage: .normalized(x: x, y: y))
    }

    /// A location in the pixels of a full-resolution screenshot, such as one from
    /// `devicectl device capture screenshot`.
    public static func pixels(x: Double, y: Double) -> ScreenLocation {
        ScreenLocation(storage: .pixels(x: x, y: y))
    }

    /// A location in points, the unit UIKit layouts use.
    public static func points(x: Double, y: Double) -> ScreenLocation {
        ScreenLocation(storage: .points(x: x, y: y))
    }
}

extension ScreenGeometry {
    /// The location as fractions of the screen size; throws `.locationOutOfBounds` when it is off the screen.
    package func normalizedPoint(for location: ScreenLocation) throws -> NormalizedPoint {
        let point: NormalizedPoint = switch location.storage {
        case let .normalized(x, y):
            NormalizedPoint(horizontal: x, vertical: y)
        case let .pixels(x, y):
            NormalizedPoint(horizontal: x / Double(pixelWidth), vertical: y / Double(pixelHeight))
        case let .points(x, y):
            NormalizedPoint(
                horizontal: x * pointScale / Double(pixelWidth),
                vertical: y * pointScale / Double(pixelHeight))
        }
        guard (0...1).contains(point.horizontal), (0...1).contains(point.vertical) else {
            throw DeviceInputError(
                .locationOutOfBounds,
                "\(location.description) is outside the \(pixelWidth) × \(pixelHeight) pixel screen.")
        }
        return point
    }
}

extension ScreenLocation: CustomStringConvertible {
    public var description: String {
        switch storage {
        case let .normalized(x, y): "normalized (\(x), \(y))"
        case let .pixels(x, y): "pixel (\(x), \(y))"
        case let .points(x, y): "point (\(x), \(y))"
        }
    }
}
