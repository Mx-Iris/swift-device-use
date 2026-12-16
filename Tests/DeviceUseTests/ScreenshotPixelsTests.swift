import CoreGraphics
import Testing
import DeviceUse
import TestingSupport

@Suite("Screenshot pixels")
struct ScreenshotPixelsTests {
    @Test("two identical screenshots have no difference")
    func identicalScreenshotsHaveNoDifference() throws {
        let screenshot = Screenshot.drawn(rectangles: [DrawnRectangle(CGRect(x: 20, y: 30, width: 40, height: 50), .red)])

        let difference = try ScreenshotPixels(decoding: screenshot).difference(from: ScreenshotPixels(decoding: screenshot))

        #expect(difference == ScreenDifference(changedPixelCount: 0, changedBounds: nil))
    }

    @Test("noise below one 8-bit level in a 16-bit PNG is no change, as in translucent materials")
    func subLevelNoiseInSixteenBitPNGIsIgnored() throws {
        let frame = CGRect(x: 0, y: 0, width: 200, height: 300)
        let before = Screenshot.drawn(rectangles: [DrawnRectangle(frame, .gray)])
        // 144 of 65535, the largest change measured in Liquid Glass between two frames, is about 0.56 of
        // one 8-bit level.
        let after = Screenshot.drawn(rectangles: [DrawnRectangle(frame, DrawnColor.gray.shifted(by: 144))])
        #expect(before.bitsPerChannel == 16)
        #expect(before.pngRepresentation != after.pngRepresentation)

        let difference = try ScreenshotPixels(decoding: after).difference(from: ScreenshotPixels(decoding: before))

        #expect(difference.changedPixelCount == 0)
    }

    @Test("a change of more than the tolerance counts, however small its area")
    func changeBelowThresholdIsCounted() throws {
        let before = Screenshot.drawn()
        // A blinking text cursor: 4 × 44 pixels on an iPhone 11.
        let after = Screenshot.drawn(rectangles: [DrawnRectangle(CGRect(x: 100, y: 200, width: 4, height: 44), .black)])

        let difference = try ScreenshotPixels(decoding: after).difference(from: ScreenshotPixels(decoding: before))

        #expect(difference.changedPixelCount == 4 * 44)
        #expect(difference.changedBounds == CGRect(x: 100, y: 200, width: 4, height: 44))
    }

    @Test("a change of exactly the tolerance does not count, one level more does")
    func toleranceIsExclusive() throws {
        let frame = CGRect(x: 10, y: 10, width: 10, height: 10)
        let before = Screenshot.drawn(background: .black)
        let twoLevels = Screenshot.drawn(background: .black, rectangles: [DrawnRectangle(frame, DrawnColor.black.shifted(by: 2 * 257))])
        let threeLevels = Screenshot.drawn(background: .black, rectangles: [DrawnRectangle(frame, DrawnColor.black.shifted(by: 3 * 257))])
        let beforePixels = try ScreenshotPixels(decoding: before)

        #expect(try ScreenshotPixels(decoding: twoLevels).difference(from: beforePixels).changedPixelCount == 0)
        #expect(try ScreenshotPixels(decoding: threeLevels).difference(from: beforePixels).changedPixelCount == 100)
    }

    @Test("a region counts only the changes inside it")
    func differenceWithinRegionCountsOnlyThatRegion() throws {
        let before = Screenshot.drawn()
        let after = Screenshot.drawn(rectangles: [
            DrawnRectangle(CGRect(x: 0, y: 0, width: 10, height: 10), .black),
            DrawnRectangle(CGRect(x: 150, y: 350, width: 20, height: 5), .black),
        ])
        let afterPixels = try ScreenshotPixels(decoding: after)
        let beforePixels = try ScreenshotPixels(decoding: before)

        let insideRegion = afterPixels.difference(from: beforePixels, within: CGRect(x: 100, y: 300, width: 100, height: 100))
        let missingRegion = afterPixels.difference(from: beforePixels, within: CGRect(x: 50, y: 50, width: 50, height: 50))

        #expect(insideRegion == ScreenDifference(changedPixelCount: 100, changedBounds: CGRect(x: 150, y: 350, width: 20, height: 5)))
        #expect(missingRegion == ScreenDifference(changedPixelCount: 0, changedBounds: nil))
    }

    @Test("the changed bounds hold every changed pixel, measured from the top-left corner")
    func changedBoundsCoverEveryChangedPixel() throws {
        let before = Screenshot.drawn()
        let after = Screenshot.drawn(rectangles: [
            DrawnRectangle(CGRect(x: 12, y: 7, width: 3, height: 3), .black),
            DrawnRectangle(CGRect(x: 180, y: 390, width: 2, height: 4), .red),
        ])

        let difference = try ScreenshotPixels(decoding: after).difference(from: ScreenshotPixels(decoding: before))

        #expect(difference.changedPixelCount == 9 + 8)
        #expect(difference.changedBounds == CGRect(x: 12, y: 7, width: 170, height: 387))
    }

    @Test("a cropped screenshot has the region's size and its pixels")
    func croppedScreenshotHasRegionSizeAndPixels() throws {
        let marker = DrawnRectangle(CGRect(x: 30, y: 320, width: 5, height: 6), .red)
        let screenshot = Screenshot.drawn(rectangles: [marker])

        let cropped = try screenshot.cropped(to: CGRect(x: 20, y: 300, width: 100, height: 100))

        #expect(cropped.pixelWidth == 100)
        #expect(cropped.pixelHeight == 100)
        #expect(cropped.bitsPerChannel == 16)
        let expected = Screenshot.drawn(width: 100, height: 100, rectangles: [DrawnRectangle(CGRect(x: 10, y: 20, width: 5, height: 6), .red)])
        let difference = try ScreenshotPixels(decoding: cropped).difference(from: ScreenshotPixels(decoding: expected))
        #expect(difference.changedPixelCount == 0)
    }

    @Test("a region that ends exactly at the screenshot's edge is cropped, not the whole screenshot")
    func regionEndingAtTheEdgeIsCropped() throws {
        // sips returns the whole image for this case (992 + 800 = 1792); the crop must not.
        let screenshot = Screenshot.drawn(width: 828, height: 1792)

        let cropped = try screenshot.cropped(to: CGRect(x: 0, y: 992, width: 828, height: 800))

        #expect(cropped.pixelWidth == 828)
        #expect(cropped.pixelHeight == 800)
    }

    @Test("a region reaching past the screenshot fails with locationOutOfBounds", arguments: [
        CGRect(x: 0, y: 301, width: 200, height: 100),
        CGRect(x: 101, y: 0, width: 100, height: 10),
        CGRect(x: -1, y: 0, width: 10, height: 10),
    ])
    func croppingPastTheEdgeThrowsLocationOutOfBounds(region: CGRect) {
        let screenshot = Screenshot.drawn()

        #expect {
            _ = try screenshot.cropped(to: region)
        } throws: { error in
            (error as? DeviceUseError)?.code == .locationOutOfBounds
                && "\(error)".contains("reaches past the screenshot (200 × 400 pixels)")
        }
    }

    @Test("data that is not a PNG fails with devicectlFailed")
    func undecodableScreenshotFails() {
        let screenshot = Screenshot(pngRepresentation: DevicectlClient.pngSignature, pixelWidth: 828, pixelHeight: 1792)

        #expect {
            _ = try ScreenshotPixels(decoding: screenshot)
        } throws: { error in
            (error as? DeviceUseError)?.code == .devicectlFailed
        }
    }
}
