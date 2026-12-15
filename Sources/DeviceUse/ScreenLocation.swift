/// A place on the device's screen, in whichever unit the caller has at hand.
///
/// ```swift
/// try await session.tap(at: .pixels(x: 509, y: 818))        // read off a screenshot
/// try await session.tap(at: .points(x: 254.5, y: 409))      // from a layout in points
/// try await session.tap(at: .normalized(x: 0.5, y: 0.5))    // the middle of the screen
/// try await session.tap(at: .pixels(x: 900, y: 400, orientation: .landscapeLeft))  // off a landscape screenshot
/// ```
///
/// All three are measured from the top-left corner of the screen as it is turned in `orientation`, which is
/// the frame of a screenshot taken in that orientation. The default, `.portrait`, is the device's native
/// orientation on iPhone and iPad. Locations in other orientations are converted to native portrait before
/// they are sent.
public struct ScreenLocation: Hashable, Sendable {
    enum Storage: Hashable, Sendable {
        case normalized(x: Double, y: Double)
        case pixels(x: Double, y: Double)
        case points(x: Double, y: Double)
    }

    let storage: Storage
    /// The orientation of the screenshot the location was read off.
    let orientation: ScreenOrientation

    /// A location as fractions of the width and height of a screenshot taken in `orientation`, from 0 to 1.
    public static func normalized(x: Double, y: Double, orientation: ScreenOrientation = .portrait) -> ScreenLocation {
        ScreenLocation(storage: .normalized(x: x, y: y), orientation: orientation)
    }

    /// A location in the pixels of a full-resolution screenshot taken in `orientation`, such as one from
    /// `devicectl device capture screenshot`.
    public static func pixels(x: Double, y: Double, orientation: ScreenOrientation = .portrait) -> ScreenLocation {
        ScreenLocation(storage: .pixels(x: x, y: y), orientation: orientation)
    }

    /// A location in points, the unit UIKit layouts use, measured in the screen as it is turned in
    /// `orientation`.
    public static func points(x: Double, y: Double, orientation: ScreenOrientation = .portrait) -> ScreenLocation {
        ScreenLocation(storage: .points(x: x, y: y), orientation: orientation)
    }
}

extension ScreenGeometry {
    /// The location as fractions of the native portrait screen; throws `.locationOutOfBounds` when it is off
    /// the screen as turned in the location's orientation.
    package func normalizedPoint(for location: ScreenLocation) throws -> NormalizedPoint {
        let frame = pixelFrameSize(in: location.orientation)
        let pointInFrame: NormalizedPoint = switch location.storage {
        case let .normalized(x, y):
            NormalizedPoint(horizontal: x, vertical: y)
        case let .pixels(x, y):
            NormalizedPoint(horizontal: x / Double(frame.width), vertical: y / Double(frame.height))
        case let .points(x, y):
            NormalizedPoint(
                horizontal: x * pointScale / Double(frame.width),
                vertical: y * pointScale / Double(frame.height))
        }
        guard (0...1).contains(pointInFrame.horizontal), (0...1).contains(pointInFrame.vertical) else {
            let turned = location.orientation == .portrait ? "" : " as turned in \(location.orientation)"
            throw DeviceUseError(
                .locationOutOfBounds,
                "\(location.description) is outside the \(frame.width) × \(frame.height) pixel screen\(turned).")
        }
        let horizontal = pointInFrame.horizontal
        let vertical = pointInFrame.vertical
        return switch location.orientation {
        case .portrait:
            pointInFrame
        case .landscapeLeft:
            NormalizedPoint(horizontal: 1 - vertical, vertical: horizontal)
        case .landscapeRight:
            NormalizedPoint(horizontal: vertical, vertical: 1 - horizontal)
        case .portraitUpsideDown:
            NormalizedPoint(horizontal: 1 - horizontal, vertical: 1 - vertical)
        }
    }

    /// Width and height in pixels of the screen as `orientation` presents it, which is the size of a
    /// screenshot taken in that orientation.
    private func pixelFrameSize(in orientation: ScreenOrientation) -> (width: Int, height: Int) {
        orientation.isLandscape ? (pixelHeight, pixelWidth) : (pixelWidth, pixelHeight)
    }
}

extension ScreenLocation: CustomStringConvertible {
    public var description: String {
        let coordinates = switch storage {
        case let .normalized(x, y): "normalized (\(x), \(y))"
        case let .pixels(x, y): "pixel (\(x), \(y))"
        case let .points(x, y): "point (\(x), \(y))"
        }
        return orientation == .portrait ? coordinates : "\(coordinates) in \(orientation)"
    }
}
