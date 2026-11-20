import Testing
import DeviceInput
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
        } throws: { DeviceInputError.Code.locationOutOfBounds ~= $0 }
    }

    @Test("the screen's far corner is still on the screen")
    func acceptsTheFarCorner() throws {
        let point = try ScreenGeometry.iPhone11.normalizedPoint(for: .pixels(x: 828, y: 1792))
        #expect(point == NormalizedPoint(horizontal: 1, vertical: 1))
    }
}
