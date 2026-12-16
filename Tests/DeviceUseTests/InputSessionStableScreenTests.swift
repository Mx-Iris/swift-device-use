import CoreGraphics
import Testing
import DeviceUse
import TestingSupport

@Suite("Waiting for a still screen")
struct InputSessionStableScreenTests {
    /// A 200 × 400 screenshot, 80,000 pixels: up to 24 changed pixels (0.03%) count as no change.
    private static let blank = Screenshot.drawn()

    /// `blank` with a black bar `width` pixels wide at the top.
    private static func bar(width: Int, top: Int = 10) -> Screenshot {
        Screenshot.drawn(rectangles: [DrawnRectangle(CGRect(x: 10, y: top, width: width, height: 1), .black)])
    }

    /// A screenshot with a 20 × 20 block at `left`, `top`: 400 pixels, well above the threshold.
    private static func block(left: Int, top: Int, color: DrawnColor = .black) -> Screenshot {
        Screenshot.drawn(rectangles: [DrawnRectangle(CGRect(x: left, y: top, width: 20, height: 20), color)])
    }

    /// A session whose screenshots come from `screenshots` in turn, the last repeating, timed by `clock`.
    private func session(capturing screenshots: [Screenshot], clock: ImmediateClock) -> (InputSession, RecordingDevicectl) {
        let devicectl = RecordingDevicectl.capturingScreenshots(screenshots)
        let session = InputSession.recording(transport: RecordingInputTransport(clock: clock), clock: clock, devicectl: devicectl.client)
        return (session, devicectl)
    }

    private func screenshotCount(_ devicectl: RecordingDevicectl) -> Int {
        devicectl.commandCount(startingWith: ["device", "capture", "screenshot"])
    }

    @Test("a screen that does not change returns once it has held still for the duration")
    func stillScreenReturnsAfterStableDuration() async throws {
        let clock = ImmediateClock()
        let (session, devicectl) = session(capturing: [Self.blank], clock: clock)

        let screenshot = try await session.waitForStableScreen(for: .seconds(1), timeout: .seconds(10))

        #expect(screenshot.pngRepresentation == Self.blank.pngRepresentation)
        // Screenshots come at most every quarter of a second: the first, then four more over one second.
        #expect(clock.elapsed == .seconds(1))
        #expect(screenshotCount(devicectl) == 5)
    }

    @Test("a screen that changes, then holds still, returns a full still period after the last change, with the last screenshot")
    func changingThenStillScreenWaitsForTheStillPeriod() async throws {
        let clock = ImmediateClock()
        let settled = Self.block(left: 100, top: 300)
        let (session, _) = session(capturing: [Self.blank, Self.block(left: 0, top: 0), settled], clock: clock)

        let screenshot = try await session.waitForStableScreen(for: .seconds(1), timeout: .seconds(10))

        #expect(screenshot.pngRepresentation == settled.pngRepresentation)
        // Changes at 0.25 and 0.5 seconds; still from 0.5 to 1.5.
        #expect(clock.elapsed == .milliseconds(1500))
    }

    @Test("a change the size of a blinking cursor does not restart the still period")
    func cursorSizedChangeDoesNotResetTheStillPeriod() async throws {
        let clock = ImmediateClock()
        // 2 × 4 pixels, about 0.01% of the screenshot, as a text cursor is of an iPhone screen.
        let cursorShown = Screenshot.drawn(rectangles: [DrawnRectangle(CGRect(x: 50, y: 50, width: 2, height: 4), .black)])
        let (session, _) = session(capturing: [Self.blank, cursorShown, Self.blank, cursorShown, Self.blank], clock: clock)

        _ = try await session.waitForStableScreen(for: .seconds(1), timeout: .seconds(10))

        #expect(clock.elapsed == .seconds(1))
    }

    @Test("24 changed pixels of 80,000 are no change; 25 are")
    func thresholdIsThreeTenThousandthsOfTheScreenshot() async throws {
        let belowClock = ImmediateClock()
        let (belowSession, _) = session(capturing: [Self.blank, Self.bar(width: 24)], clock: belowClock)
        _ = try await belowSession.waitForStableScreen(for: .seconds(1), timeout: .seconds(10))

        let aboveClock = ImmediateClock()
        let (aboveSession, _) = session(capturing: [Self.blank, Self.bar(width: 25)], clock: aboveClock)
        _ = try await aboveSession.waitForStableScreen(for: .seconds(1), timeout: .seconds(10))

        #expect(belowClock.elapsed == .seconds(1))
        #expect(aboveClock.elapsed == .milliseconds(1250))
    }

    @Test("a slow fade, each step too small to count, adds up against the first screenshot of the still period")
    func slowFadeAccumulatesAgainstTheFirstStillScreenshot() async throws {
        let clock = ImmediateClock()
        // Each screenshot grows the bar by 10 pixels: 10, then 20 against the first, then 30, which counts.
        let (session, _) = session(capturing: [Self.blank, Self.bar(width: 10), Self.bar(width: 20), Self.bar(width: 30)], clock: clock)

        _ = try await session.waitForStableScreen(for: .seconds(1), timeout: .seconds(10))

        // The change counts at 0.75 seconds, so the screen holds still from 0.75 to 1.75.
        #expect(clock.elapsed == .milliseconds(1750))
    }

    @Test("a screen that keeps changing fails with screenNotStable at the timeout and says where it changed")
    func keepsChangingThrowsScreenNotStableWithTheLastChange() async throws {
        let clock = ImmediateClock()
        let blinking = Self.block(left: 60, top: 200)
        let (session, _) = session(capturing: Array(repeating: [Self.blank, blinking], count: 20).flatMap { $0 }, clock: clock)

        await #expect {
            _ = try await session.waitForStableScreen(for: .seconds(1), timeout: .seconds(2))
        } throws: { error in
            (error as? DeviceUseError)?.code == .screenNotStable
                && "\(error)" == "The screen of Test iPhone kept changing for 2.0 seconds; the last change was inside pixels 60,200,20,20 (x, y, width, height). Watch only the region that matters, or wait longer."
        }
        #expect(clock.elapsed == .seconds(2))
    }

    @Test("with a region, changes outside it do not count")
    func regionIgnoresChangesOutsideIt() async throws {
        let clock = ImmediateClock()
        let blinking = Self.block(left: 0, top: 0)
        let (session, _) = session(capturing: Array(repeating: [Self.blank, blinking], count: 20).flatMap { $0 }, clock: clock)

        _ = try await session.waitForStableScreen(for: .seconds(1), timeout: .seconds(10), in: CGRect(x: 0, y: 200, width: 200, height: 200))

        #expect(clock.elapsed == .seconds(1))
    }

    @Test("a region reaching past the screenshot fails with locationOutOfBounds")
    func regionPastTheScreenshotThrowsLocationOutOfBounds() async throws {
        let clock = ImmediateClock()
        let (session, devicectl) = session(capturing: [Self.blank], clock: clock)

        await #expect {
            _ = try await session.waitForStableScreen(in: CGRect(x: 0, y: 300, width: 200, height: 101))
        } throws: { error in
            (error as? DeviceUseError)?.code == .locationOutOfBounds
        }
        #expect(screenshotCount(devicectl) == 1)
    }

    @Test("a region far beyond any screen fails with locationOutOfBounds instead of crashing")
    func hugeRegionThrowsLocationOutOfBounds() async throws {
        let clock = ImmediateClock()
        let (session, _) = session(capturing: [Self.blank], clock: clock)

        await #expect {
            _ = try await session.waitForStableScreen(in: CGRect(x: 9_223_372_036_854_775_807.0, y: 0, width: 1, height: 1))
        } throws: { error in
            (error as? DeviceUseError)?.code == .locationOutOfBounds
                && "\(error)".contains("reaches past the screenshot (200 × 400 pixels)")
        }
    }

    @Test("a screenshot of another size, as after the interface turns, restarts the still period")
    func sizeChangeRestartsTheStillPeriod() async throws {
        let clock = ImmediateClock()
        let landscape = Screenshot.drawn(width: 400, height: 200)
        let (session, _) = session(capturing: [Self.blank, landscape], clock: clock)

        let screenshot = try await session.waitForStableScreen(for: .seconds(1), timeout: .seconds(10))

        #expect(screenshot.pixelWidth == 400)
        #expect(clock.elapsed == .milliseconds(1250))
    }

    /// A session whose screenshots come from `screenshots` in turn and each take 0.55 seconds on `clock`, as
    /// on an iPhone 11.
    private func slowSession(capturing screenshots: [Screenshot], clock: ImmediateClock) -> InputSession {
        let recording = RecordingDevicectl.capturingScreenshots(screenshots)
        let devicectl = DevicectlClient { arguments, standardInput in
            if arguments.starts(with: ["device", "capture", "screenshot"]) {
                clock.advance(by: .milliseconds(550))
            }
            return try await recording.client.runJSONCommand(arguments, standardInput)
        }
        return InputSession.recording(transport: RecordingInputTransport(clock: clock), clock: clock, devicectl: devicectl)
    }

    @Test("when each screenshot takes 0.55 seconds, as on a device, a still screen meets a timeout equal to the still duration")
    func slowScreenshotsStillMeetATimeoutEqualToTheStillDuration() async throws {
        let clock = ImmediateClock()
        let session = slowSession(capturing: [Self.blank], clock: clock)

        _ = try await session.waitForStableScreen(for: .seconds(1), timeout: .seconds(1))

        // Still from the start of the first screenshot (0) to the start of the third (1.1 seconds), which
        // started before the timeout ran out and is done at 1.65 seconds.
        #expect(clock.elapsed == .milliseconds(1650))
    }

    @Test("when each screenshot takes 0.55 seconds, two screenshots 0.55 seconds apart are not yet a second of stillness")
    func slowScreenshotsNeedAFullStillDurationBetweenTheirStarts() async throws {
        let clock = ImmediateClock()
        let nextChunk = Self.block(left: 100, top: 300)
        // The screen pauses between two chunks of an answer: unchanged for the first two screenshots.
        let session = slowSession(capturing: [Self.blank, Self.blank, nextChunk], clock: clock)

        let screenshot = try await session.waitForStableScreen(for: .seconds(1), timeout: .seconds(10))

        #expect(screenshot.pngRepresentation == nextChunk.pngRepresentation)
    }

    @Test("the screen is read even when the timeout equals the still duration")
    func timeoutEqualToStillDurationCanSucceed() async throws {
        let clock = ImmediateClock()
        let (session, _) = session(capturing: [Self.blank], clock: clock)

        _ = try await session.waitForStableScreen(for: .seconds(1), timeout: .seconds(1))

        #expect(clock.elapsed == .seconds(1))
    }
}
