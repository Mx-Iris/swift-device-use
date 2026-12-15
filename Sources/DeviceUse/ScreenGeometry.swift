/// The size of a device's primary screen.
public struct ScreenGeometry: Hashable, Sendable {
    /// Width in pixels in the device's native orientation; portrait for iPhone and iPad.
    public var pixelWidth: Int
    /// Height in pixels in the device's native orientation.
    public var pixelHeight: Int
    /// Pixels per point, such as 2 or 3.
    public var pointScale: Double
    /// How far the interface orientation was rotated from the native one when the geometry was read, in
    /// degrees (0, 90, 180 or 270), as CoreDevice reports it. It follows the interface, so it changes when
    /// the interface turns. Screen locations carry the orientation they were read in and are not adjusted by
    /// this value.
    public var rotationFromNativeOrientation: Int

    public init(pixelWidth: Int, pixelHeight: Int, pointScale: Double, rotationFromNativeOrientation: Int = 0) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.pointScale = pointScale
        self.rotationFromNativeOrientation = rotationFromNativeOrientation
    }

    /// How the interface was turned when the geometry was read; `nil` for an angle the display did not report
    /// as a quarter turn.
    public var screenOrientation: ScreenOrientation? {
        ScreenOrientation(rotationFromNativeOrientation: rotationFromNativeOrientation)
    }
}

extension ScreenGeometry {
    /// Reads a display from `devicectl device info displays`; `nil` when its bounds are malformed.
    package init?(_ display: DevicectlDisplayList.Display) {
        guard display.bounds.count == 2, display.bounds[1].count == 2,
              display.bounds[1][0] > 0, display.bounds[1][1] > 0
        else {
            return nil
        }
        let rotation = display.currentOrientation
            .flatMap { $0.hasPrefix("rot") ? Int($0.dropFirst(3)) : nil } ?? 0
        self.init(
            pixelWidth: Int(display.bounds[1][0]),
            pixelHeight: Int(display.bounds[1][1]),
            pointScale: display.pointScale ?? 1,
            rotationFromNativeOrientation: rotation)
    }
}
