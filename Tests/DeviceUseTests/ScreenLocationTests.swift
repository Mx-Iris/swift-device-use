import Testing
import DeviceUse
import TestingSupport

@Suite("Screen locations")
struct ScreenLocationTests {
    @Test(
        "pixels, points and fractions name the same place on an iPhone 11 screen",
        arguments: [
            ScreenLocation.pixels(x: 207, y: 1344),
            ScreenLocation.points(x: 103.5, y: 672),
            ScreenLocation.normalized(x: 0.25, y: 0.75),
        ]
    )
    func convertsToNormalizedCoordinates(location: ScreenLocation) throws {
        let point = try ScreenGeometry.iPhone11.normalizedPoint(for: location)
        #expect(point == NormalizedPoint(horizontal: 0.25, vertical: 0.75))
    }

    @Test(
        "a location off the screen is rejected",
        arguments: [
            ScreenLocation.pixels(x: 829, y: 10),
            ScreenLocation.points(x: 10, y: 897),
            ScreenLocation.normalized(x: -0.01, y: 0.5),
        ]
    )
    func rejectsLocationsOutsideTheScreen(location: ScreenLocation) {
        #expect {
            try ScreenGeometry.iPhone11.normalizedPoint(for: location)
        } throws: { DeviceUseError.Code.locationOutOfBounds ~= $0 }
    }

    @Test("the screen's far corner is still on the screen")
    func acceptsTheFarCorner() throws {
        let point = try ScreenGeometry.iPhone11.normalizedPoint(for: .pixels(x: 828, y: 1792))
        #expect(point == NormalizedPoint(horizontal: 1, vertical: 1))
    }
}

/// Coordinates read off a screenshot taken in another orientation, converted to the native portrait frame.
///
/// The iPhone 11 screen is 828 × 1792 pixels in portrait, so a landscape screenshot is 1792 × 828 and a pixel
/// (X, Y) on it lands on the portrait pixel given by the conversion table in the usage guide.
@Suite("Screen locations in other orientations")
struct ScreenLocationOrientationTests {
    private let screen = ScreenGeometry.iPhone11
    private let portraitWidth = 828.0
    private let portraitHeight = 1792.0

    @Test("a portrait location is used as it is", arguments: [
        ScreenLocation.pixels(x: 207, y: 1344, orientation: .portrait),
        ScreenLocation.pixels(x: 207, y: 1344),
    ])
    func portraitLocationIsUnchanged(location: ScreenLocation) throws {
        let point = try screen.normalizedPoint(for: location)
        #expect(point == NormalizedPoint(horizontal: 0.25, vertical: 0.75))
    }

    @Test("landscape-left pixel (X, Y) lands on portrait pixel (W − Y, X)")
    func landscapeLeftPixelMapsToWidthMinusYAndX() throws {
        let point = try screen.normalizedPoint(for: .pixels(x: 448, y: 207, orientation: .landscapeLeft))
        #expect(point == NormalizedPoint(
            horizontal: (portraitWidth - 207) / portraitWidth,
            vertical: 448 / portraitHeight))
    }

    @Test("landscape-right pixel (X, Y) lands on portrait pixel (Y, H − X)")
    func landscapeRightPixelMapsToYAndHeightMinusX() throws {
        let point = try screen.normalizedPoint(for: .pixels(x: 448, y: 207, orientation: .landscapeRight))
        #expect(point == NormalizedPoint(
            horizontal: 207 / portraitWidth,
            vertical: (portraitHeight - 448) / portraitHeight))
    }

    @Test("upside-down pixel (X, Y) lands on portrait pixel (W − X, H − Y)")
    func upsideDownPixelMapsToWidthMinusXAndHeightMinusY() throws {
        let point = try screen.normalizedPoint(for: .pixels(x: 207, y: 448, orientation: .portraitUpsideDown))
        #expect(point == NormalizedPoint(
            horizontal: (portraitWidth - 207) / portraitWidth,
            vertical: (portraitHeight - 448) / portraitHeight))
    }

    @Test("landscape bounds are checked in the 1792 × 828 landscape frame")
    func landscapeBoundsAreCheckedInTheLandscapeFrame() throws {
        // Wider than the portrait screen, but inside the landscape one.
        let farCorner = try screen.normalizedPoint(for: .pixels(x: 1792, y: 828, orientation: .landscapeLeft))
        #expect(farCorner == NormalizedPoint(horizontal: 0, vertical: 1))

        // Inside the portrait screen, but below the landscape one.
        let error = #expect(throws: DeviceUseError.self) {
            try screen.normalizedPoint(for: .pixels(x: 100, y: 1000, orientation: .landscapeLeft))
        }
        #expect(error?.code == .locationOutOfBounds)
        #expect(error?.description.contains("1792 × 828") == true)
        #expect(error?.description.contains("landscape-left") == true)
    }

    @Test(
        "pixels, points and fractions follow the same conversion in every orientation",
        arguments: ScreenOrientation.allCases
    )
    func pointsAndNormalizedFollowTheSameRows(orientation: ScreenOrientation) throws {
        let isLandscape = orientation == .landscapeLeft || orientation == .landscapeRight
        let frameWidth = isLandscape ? portraitHeight : portraitWidth
        let frameHeight = isLandscape ? portraitWidth : portraitHeight
        let fromPixels = try screen.normalizedPoint(
            for: .pixels(x: frameWidth * 0.25, y: frameHeight * 0.5, orientation: orientation))
        let fromPoints = try screen.normalizedPoint(
            for: .points(x: frameWidth * 0.25 / 2, y: frameHeight * 0.5 / 2, orientation: orientation))
        let fromFractions = try screen.normalizedPoint(
            for: .normalized(x: 0.25, y: 0.5, orientation: orientation))
        #expect(fromPoints == fromPixels)
        #expect(fromFractions == fromPixels)

        // A point off the frame is rejected in every unit.
        for offTheFrame in [
            ScreenLocation.pixels(x: frameWidth + 1, y: 0, orientation: orientation),
            ScreenLocation.points(x: 0, y: frameHeight / 2 + 1, orientation: orientation),
            ScreenLocation.normalized(x: 0.5, y: 1.01, orientation: orientation),
        ] {
            #expect {
                try screen.normalizedPoint(for: offTheFrame)
            } throws: { DeviceUseError.Code.locationOutOfBounds ~= $0 }
        }
    }

    @Test("a display turned by a quarter turn names the matching screen orientation", arguments: [
        (0, ScreenOrientation.portrait),
        (90, .landscapeRight),
        (180, .portraitUpsideDown),
        (270, .landscapeLeft),
    ])
    func quarterTurnsMapToScreenOrientations(degrees: Int, expected: ScreenOrientation) {
        #expect(ScreenOrientation(rotationFromNativeOrientation: degrees) == expected)
        let turnedScreen = ScreenGeometry(pixelWidth: 828, pixelHeight: 1792, pointScale: 2, rotationFromNativeOrientation: degrees)
        #expect(turnedScreen.screenOrientation == expected)
    }

    @Test("an angle that is not a quarter turn names no screen orientation", arguments: [-90, 45, 360, 450])
    func otherAnglesHaveNoScreenOrientation(degrees: Int) {
        #expect(ScreenOrientation(rotationFromNativeOrientation: degrees) == nil)
        let turnedScreen = ScreenGeometry(pixelWidth: 828, pixelHeight: 1792, pointScale: 2, rotationFromNativeOrientation: degrees)
        #expect(turnedScreen.screenOrientation == nil)
    }

    @Test("only the four upright orientations say which way the screen is turned")
    func faceUpAndFaceDownHaveNoScreenOrientation() {
        #expect(ScreenOrientation(DeviceOrientation.faceUp) == nil)
        #expect(ScreenOrientation(DeviceOrientation.faceDown) == nil)
        #expect(ScreenOrientation(DeviceOrientation.portrait) == .portrait)
        #expect(ScreenOrientation(DeviceOrientation.portraitUpsideDown) == .portraitUpsideDown)
        #expect(ScreenOrientation(DeviceOrientation.landscapeLeft) == .landscapeLeft)
        #expect(ScreenOrientation(DeviceOrientation.landscapeRight) == .landscapeRight)
    }

    @Test("a location names its orientation unless it is portrait")
    func descriptionNamesTheOrientation() {
        #expect(ScreenLocation.pixels(x: 900, y: 400, orientation: .landscapeLeft).description
            == "pixel (900.0, 400.0) in landscape-left")
        #expect(ScreenLocation.pixels(x: 900, y: 400).description == "pixel (900.0, 400.0)")
    }
}
